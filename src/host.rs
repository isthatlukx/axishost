//! Samotny hosting: FXServer, databaze, konzole, chyby, resources, soubory, pristup.
use anyhow::{anyhow, bail, Context, Result};
use chrono::Local;
use regex::Regex;
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::path::{Component, Path, PathBuf};
use std::process::Stdio;
use std::sync::{Arc, LazyLock, Mutex, Weak};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

pub const DB_PORT: u16 = 3317;
const PORT: u16 = crate::tunnel::GAME_PORT;

pub fn command(exe: &Path) -> tokio::process::Command {
    #[allow(unused_mut)]
    let mut c = tokio::process::Command::new(exe);
    #[cfg(windows)]
    c.creation_flags(0x0800_0000); // bez cerneho okna
    c
}
fn now() -> String { Local::now().format("%H:%M:%S").to_string() }
pub fn random_hex(n: usize) -> String {
    let mut b = vec![0u8; n];
    getrandom::fill(&mut b).expect("random");
    b.iter().map(|x| format!("{x:02x}")).collect()
}
macro_rules! re { ($s:literal) => {{ static R: LazyLock<Regex> = LazyLock::new(|| Regex::new($s).unwrap()); &*R }}; }

pub struct Err_ { script: String, msg: String, level: &'static str, src: &'static str, count: u32, time: String, detail: Vec<String> }
#[derive(Clone, Default)]
pub struct Res { pub name: String, pub cat: String, pub path: PathBuf, ver: String, author: String, desc: String, deps: Vec<String>, refs: Vec<String>, provides: Vec<String>, miss: Vec<String>, warn: Vec<String> }
pub struct Request { pub peer: String, pub name: String, pub code: String, pub state: &'static str, pub at: Instant }
pub struct Join { pub id: String, pub name: String, pub at: Instant }

#[derive(Default)]
pub struct St {
    pid: Option<u32>, stdin: Option<tokio::sync::mpsc::UnboundedSender<String>>, started: Option<Instant>, stop_at: Option<Instant>, restart: bool,
    pub running: Vec<String>, players: Vec<Value>, cpu: f64, ram: u64, db_ram: u64, pc_total: f64, pc_used: f64,
    log: VecDeque<(u64, String)>, seq: u64,
    errs: Vec<(String, Err_)>, err_last: Option<usize>, err_ver: u64,
    f8: Vec<String>, f8_ver: u64, game: GameLog, hitches: Vec<Instant>,
    auto: bool, known: Option<HashSet<String>>, pending: HashMap<String, String>, stamps: HashMap<PathBuf, u128>, dirty: HashSet<PathBuf>,
    pub requests: Vec<Request>, pub joins: Vec<Join>, crashes: Vec<Instant>, denied: HashSet<String>, armed: Option<Instant>, pub public: String,
}
#[derive(Default)]
struct GameLog { file: PathBuf, pos: u64, base: u64, local: bool }

pub struct Host { pub dir: PathBuf, pub st: Mutex<St>, key: String, me: Weak<Host>, db: tokio::sync::Mutex<Option<tokio::process::Child>>, files: Mutex<()> }

impl Host {
    pub fn new(dir: PathBuf) -> Arc<Host> {
        let auto = dir.join("panel-auto.txt").exists();
        Arc::new_cyclic(|me| Host { dir, st: Mutex::new(St { auto, ..Default::default() }), key: random_hex(16), me: me.clone(), db: Default::default(), files: Default::default() })
    }
    fn arc(&self) -> Arc<Host> { self.me.upgrade().unwrap() }
    fn data(&self) -> PathBuf { self.dir.join("server-data") }
    pub fn resources(&self) -> PathBuf { self.data().join("resources") }
    pub fn src(&self) -> PathBuf { self.resources().join("[axis]") }
    fn cfg(&self) -> PathBuf { self.data().join("server.cfg") }
    pub fn is_running(&self) -> bool { self.st.lock().unwrap().pid.is_some() }

    // ---- databaze ----
    fn db_bin(&self, name: &str) -> PathBuf {
        match std::env::var("AXIS_DBBIN") { Ok(d) => Path::new(&d).join(name), _ => self.dir.join("mariadb/bin").join(format!("{name}.exe")) }
    }
    pub async fn ensure_db(&self) -> Result<()> {
        let mut db = self.db.lock().await;
        if port_open(DB_PORT).await { return Ok(()) }
        let mut c = command(&self.db_bin("mariadbd"));
        c.arg("--no-defaults").arg(format!("--datadir={}", self.dir.join("db-data").display())).arg(format!("--port={DB_PORT}"))
            .args(["--bind-address=127.0.0.1", "--character-set-server=utf8mb4", "--innodb-buffer-pool-size=256M", "--max-allowed-packet=64M"])
            .stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
        #[cfg(unix)]
        c.args(["--user=root", "--socket=/tmp/axis-test.sock"]);
        let child = c.spawn().context("Databáze nejde spustit")?;
        crate::win::guard(&child);
        *db = Some(child);
        for _ in 0..120 { if port_open(DB_PORT).await { break } tokio::time::sleep(Duration::from_millis(250)).await; }
        if !port_open(DB_PORT).await { bail!("Databáze nenaběhla") }
        self.sql_raw("CREATE DATABASE IF NOT EXISTS axis CHARACTER SET utf8mb4", "", false).await?;
        Ok(())
    }
    /// zaloha databaze pri kazdem startu, poslednich 10 zustava
    pub async fn backup(&self) -> Result<String> {
        self.ensure_db().await?;
        let d = self.dir.join("backups");
        std::fs::create_dir_all(&d)?;
        let name = format!("databaze-{}.sql", Local::now().format("%Y-%m-%d_%H-%M-%S"));
        let tmp = d.join("tmp.part");
        let o = command(&self.db_bin("mariadb-dump")).args(["--no-defaults", "-h127.0.0.1", &format!("-P{DB_PORT}"), "-uroot", "--single-transaction", "--routines", "--default-character-set=utf8mb4"])
            .arg(format!("--result-file={}", tmp.display())).arg("axis").stdin(Stdio::null()).kill_on_drop(true).output();
        let o = tokio::time::timeout(Duration::from_secs(120), o).await.map_err(|_| anyhow!("trvá moc dlouho"))??;
        if !o.status.success() { bail!("{}", String::from_utf8_lossy(&o.stderr).trim()) }
        std::fs::rename(&tmp, d.join(&name))?;
        let mut old: Vec<_> = std::fs::read_dir(&d)?.flatten().map(|e| e.path()).filter(|p| name_of(p).starts_with("databaze-")).collect();
        old.sort();
        for p in old.iter().rev().skip(10) { let _ = std::fs::remove_file(p); }
        Ok(format!("Záloha hotová ({name})"))
    }
    /// Nahraje cely .sql soubor (export z HeidiSQL, phpMyAdminu, mysqldumpu). Pred tim udela zalohu.
    pub async fn import(&self, file: &Path) -> Result<String> {
        self.backup().await?;
        // exporty si casto prepinaji databazi (USE `es_extended`), tady vse patri do te nasi
        let clean = file.with_extension("clean");
        let (src, dst) = (file.to_path_buf(), clean.clone());
        tokio::task::spawn_blocking(move || -> Result<()> {
            use std::io::{BufRead, Write};
            let mut r = std::io::BufReader::with_capacity(1 << 20, std::fs::File::open(src)?);
            let mut w = std::io::BufWriter::with_capacity(1 << 20, std::fs::File::create(dst)?);
            let (mut b, mut first) = (vec![], true);
            w.write_all(b"SET FOREIGN_KEY_CHECKS=0;\n")?;
            while r.read_until(b'\n', &mut b)? > 0 {
                let line: &[u8] = if first { b.strip_prefix(b"\xef\xbb\xbf").unwrap_or(&b) } else { &b };
                first = false;
                let head = String::from_utf8_lossy(&line[..line.len().min(120)]).trim_start().to_uppercase();
                let skip = head.starts_with("USE ") || head.starts_with("USE`") || head.starts_with("CREATE DATABASE") || head.starts_with("DROP DATABASE") || head.starts_with("CREATE SCHEMA") || (head.starts_with("/*!") && head.contains(" DATABASE"));
                if !skip { w.write_all(line)?; }
                b.clear();
            }
            w.write_all(b"\n;SET FOREIGN_KEY_CHECKS=1;\n")?;
            w.flush()?;
            Ok(())
        }).await??;
        let run = async {
            let o = command(&self.db_bin("mariadb")).args(["--no-defaults", "-h127.0.0.1", &format!("-P{DB_PORT}"), "-uroot", "--force", "--max-allowed-packet=64M", "--default-character-set=utf8mb4", "axis"])
                .stdin(std::fs::File::open(&clean)?).stdout(Stdio::null()).stderr(Stdio::piped()).kill_on_drop(true).output();
            Ok::<_, anyhow::Error>(tokio::time::timeout(Duration::from_secs(1800), o).await.map_err(|_| anyhow!("Trvá to moc dlouho"))??)
        }.await;
        let _ = std::fs::remove_file(&clean);
        let err = String::from_utf8_lossy(&run?.stderr).into_owned();
        // prazdny posledni prikaz neni chyba
        let bad: Vec<&str> = err.lines().filter(|l| l.contains("ERROR") && !l.contains("ERROR 1065")).collect();
        Ok(if bad.is_empty() { "Databáze nahraná".into() } else { format!("Nahráno, ale {} příkazů neprošlo. První: {}", bad.len(), bad[0].trim()) })
    }
    pub async fn export(&self) -> Result<PathBuf> {
        self.backup().await?;
        std::fs::read_dir(self.dir.join("backups"))?.flatten().map(|e| e.path()).filter(|p| name_of(p).starts_with("databaze-")).max().ok_or_else(|| anyhow!("Záloha se nepovedla"))
    }
    pub async fn row(&self, b: &Value) -> Result<String> {
        let t = sql_name(s(&b["table"]))?;
        let pairs = |v: &Value| v.as_object().into_iter().flatten().map(|(k, v)| Ok((sql_name(k)?, sql_value(v)))).collect::<Result<Vec<_>>>();
        match s(&b["action"]) {
            "add" => {
                let p = pairs(&b["values"])?;
                self.sql(&format!("INSERT INTO {t} ({}) VALUES ({})", p.iter().map(|x| x.0.as_str()).collect::<Vec<_>>().join(", "), p.iter().map(|x| x.1.as_str()).collect::<Vec<_>>().join(", "))).await?;
                Ok("Řádek přidaný".into())
            }
            "delete" => {
                let p = pairs(&b["key"])?;
                if p.is_empty() { bail!("Tabulka nemá primární klíč, použij SQL") }
                self.sql(&format!("DELETE FROM {t} WHERE {} LIMIT 1", p.iter().map(|x| format!("{} = {}", x.0, x.1)).collect::<Vec<_>>().join(" AND "))).await?;
                Ok("Řádek smazaný".into())
            }
            "drop" => { self.backup().await?; self.sql(&format!("SET FOREIGN_KEY_CHECKS=0; DROP TABLE {t}")).await?; Ok("Tabulka smazaná, záloha je uložená".into()) }
            _ => bail!("Neznámá akce"),
        }
    }
    async fn sql_raw(&self, sql: &str, db: &str, force: bool) -> Result<String> {
        let mut c = command(&self.db_bin("mariadb"));
        c.args(["--no-defaults", "-h127.0.0.1", &format!("-P{DB_PORT}"), "-uroot", "-B", "--column-names", "--default-character-set=utf8mb4"]);
        if force { c.arg("--force"); } else { c.arg("--select-limit=500"); }
        if !db.is_empty() { c.arg(db); }
        let mut p = c.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).kill_on_drop(true).spawn().context("Databáze není nainstalovaná")?;
        let mut i = p.stdin.take().unwrap();
        let text = format!("{sql};\n");
        let w = tokio::spawn(async move { let _ = i.write_all(text.as_bytes()).await; });
        let o = tokio::time::timeout(Duration::from_secs(if force { 60 } else { 15 }), p.wait_with_output()).await.map_err(|_| anyhow!("Databáze neodpovídá"))??;
        let _ = w.await;
        if !o.status.success() && !force { bail!("{}", String::from_utf8_lossy(&o.stderr).trim()) }
        Ok(String::from_utf8_lossy(&o.stdout).into_owned())
    }
    pub async fn sql(&self, sql: &str) -> Result<Value> {
        self.ensure_db().await?;
        let out = self.sql_raw(sql, "axis", false).await?;
        let un = |c: &str| {
            let (mut r, mut it) = (String::new(), c.chars());
            while let Some(ch) = it.next() { if ch != '\\' { r.push(ch); continue } match it.next() { Some('t') => r.push('\t'), Some('n') => r.push('\n'), Some('0') => {} Some(x) => r.push(x), None => {} } }
            r
        };
        let mut l = out.lines().filter(|l| !l.is_empty());
        let cols: Vec<String> = l.next().map(|h| h.split('\t').map(String::from).collect()).unwrap_or_default();
        let rows: Vec<Vec<String>> = l.map(|r| r.split('\t').map(un).collect()).collect();
        Ok(json!({ "cols": cols, "rows": rows }))
    }
    pub async fn tables(&self) -> Result<Value> {
        self.ensure_db().await?;
        let r = self.sql("SHOW TABLES").await?;
        Ok(json!({ "tables": r["rows"].as_array().unwrap().iter().map(|x| x[0].clone()).collect::<Vec<_>>() }))
    }
    pub async fn table(&self, t: &str, page: u64) -> Result<Value> {
        let n = sql_name(t)?;
        let mut r = self.sql(&format!("SELECT * FROM {n} LIMIT 100 OFFSET {}", page * 100)).await?;
        let k = self.sql(&format!("SHOW KEYS FROM {n} WHERE Key_name = 'PRIMARY'")).await?;
        let at = k["cols"].as_array().unwrap().iter().position(|c| c == "Column_name");
        r["keys"] = json!(at.map(|at| k["rows"].as_array().unwrap().iter().map(|x| x[at].clone()).collect::<Vec<_>>()).unwrap_or_default());
        Ok(r)
    }
    pub async fn set_cell(&self, b: &Value) -> Result<()> {
        let mut w = vec![];
        for (k, v) in b["key"].as_object().into_iter().flatten() { w.push(format!("{} = {}", sql_name(k)?, sql_value(v))); }
        if w.is_empty() { bail!("Tabulka nemá primární klíč, použij SQL") }
        self.sql(&format!("UPDATE {} SET {} = {} WHERE {} LIMIT 1", sql_name(s(&b["table"]))?, sql_name(s(&b["col"]))?, sql_value(&b["value"]), w.join(" AND "))).await?;
        Ok(())
    }

    // ---- konzole a chyby ----
    fn log(&self, raw: &str) {
        let line = re!(r"\x1b\[[0-9;]*m|\^[0-9]").replace_all(raw.trim_end(), "").into_owned();
        if self.join_line(&line) { return }
        let mut st = self.st.lock().unwrap();
        st.seq += 1;
        let i = st.seq;
        st.log.push_back((i, line.clone()));
        if st.log.len() > 1500 { st.log.pop_front(); }
        add_error(&mut st, &line, "server");
        if line.contains("hitch warning") { st.hitches.push(Instant::now()); }
        drop(st);
        use std::io::Write;
        if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(self.dir.join("logs/console.log")) { let _ = writeln!(f, "{line}"); }
        // spatny klic: zahodit a nechat zadat znovu (vypadek site klic nemaze)
        if re!(r"(?i)Could not authenticate server license key.*(does not exist|invalid|revoked|expired|not valid)").is_match(&line) {
            let _ = std::fs::remove_file(self.data().join("license.cfg"));
            self.stop(false);
        }
    }
    pub fn send(&self, cmd: &str) -> String {
        let cmd = cmd.replace(['\r', '\n'], " ").trim().to_string();
        let tx = self.st.lock().unwrap().stdin.clone();
        match tx { Some(tx) if tx.send(cmd.clone()).is_ok() => { self.log(&format!("> {cmd}")); format!("Odesláno: {cmd}") } _ => "Server neběží".into() }
    }
    /// tiche prikazy (pristup), at neplni konzoli
    fn quiet(&self, cmd: String) { if let Some(tx) = &self.st.lock().unwrap().stdin { let _ = tx.send(cmd); } }

    // ---- start / stop ----
    pub async fn start(&self) -> Result<String> {
        if self.is_running() { return Ok("Server už běží".into()) }
        if port_open(PORT).await { bail!("Na portu {PORT} už něco běží (jiný FiveM server?)") }
        if !crate::setup::installed(&self.dir) { bail!("Nejdřív stáhni server") }
        if !crate::setup::has_key(&self.dir) { bail!("Chybí licenční klíč") }
        self.ensure_db().await?;
        let _ = std::fs::create_dir_all(self.dir.join("logs"));
        let _ = std::fs::rename(self.dir.join("logs/console.log"), self.dir.join("logs/console.old.log"));
        {
            let mut st = self.st.lock().unwrap();
            st.errs.clear(); st.err_last = None; st.err_ver += 1; st.f8.clear(); st.f8_ver += 1; st.hitches.clear();
            st.known = None; st.pending.clear(); st.stamps.clear(); st.dirty.clear();
            st.game = game_start();
        }
        if let Err(e) = self.backup().await { self.log(&format!("panel: zaloha databaze selhala: {e}")); }
        if let Err(e) = self.import_sql().await { self.log(&format!("panel: SQL import selhal: {e}")); }
        self.write_axis_cfg()?;
        self.write_access_cfg()?;
        let exe = std::env::var("AXIS_FXSERVER").map(PathBuf::from).unwrap_or_else(|_| self.dir.join("server/FXServer.exe"));
        let mut c = command(&exe);
        c.args(["+set", "onesync", "on", "+exec", "server.cfg"]).current_dir(self.data()).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
        let mut p = c.spawn().context("FXServer nejde spustit")?;
        crate::win::guard(&p);
        let (mut i, o, e) = (p.stdin.take().unwrap(), p.stdout.take().unwrap(), p.stderr.take().unwrap());
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<String>();
        tokio::spawn(async move { while let Some(l) = rx.recv().await { if i.write_all(format!("{l}\n").as_bytes()).await.is_err() { break } let _ = i.flush().await; } });
        { let mut st = self.st.lock().unwrap(); st.pid = p.id(); st.stdin = Some(tx); st.started = Some(Instant::now()); st.stop_at = None; }
        self.log("--- panel: server startuje ---");
        let me = self.arc();
        let (a, b) = (tokio::spawn(read_lines(me.clone(), o)), tokio::spawn(read_lines(me.clone(), e)));
        tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = p.wait() => break,
                    _ = tokio::time::sleep(Duration::from_millis(500)) => {
                        let late = me.st.lock().unwrap().stop_at.is_some_and(|t| Instant::now() > t);
                        if late { let _ = p.start_kill(); }
                    }
                }
            }
            let mut crashed = false;
            let _ = tokio::time::timeout(Duration::from_secs(3), async { let _ = a.await; let _ = b.await; }).await;
            let again = { let mut st = me.st.lock().unwrap();
                // spadl sam od sebe: znovu nahodit, ale nejvys 3x za 10 minut
                if st.stop_at.is_none() && st.started.is_some_and(|t| t.elapsed() > Duration::from_secs(20)) {
                    st.crashes.retain(|t| t.elapsed() < Duration::from_secs(600));
                    if st.crashes.len() < 3 { st.crashes.push(Instant::now()); st.restart = true; crashed = true; }
                }
                st.pid = None; st.stdin = None; st.started = None; st.stop_at = None; st.running.clear(); st.players.clear(); st.cpu = 0.0; st.ram = 0; std::mem::take(&mut st.restart) };
            me.log(if crashed { "--- panel: server spadl, zapinam ho znovu ---" } else { "--- panel: server vypnuty ---" });
            if again { restart_soon(me).await; }
        });
        Ok("Startuju server".into())
    }
    pub fn stop(&self, again: bool) -> String {
        if !self.is_running() { return "Server neběží".into() }
        { let mut st = self.st.lock().unwrap(); st.restart = again; st.stop_at = Some(Instant::now() + Duration::from_secs(15)); }
        self.send("quit");
        if again { "Restartuju server".into() } else { "Vypínám server".into() }
    }
    /// konec programu: server i databazi slusne vypnout
    pub async fn shutdown(&self) {
        self.stop(false);
        for _ in 0..180 { if !self.is_running() { break } tokio::time::sleep(Duration::from_millis(100)).await; }
        if let Some(mut c) = self.db.lock().await.take() {
            let _ = command(&self.db_bin("mariadb-admin")).args(["--no-defaults", "-h127.0.0.1", &format!("-P{DB_PORT}"), "-uroot", "shutdown"]).stdout(Stdio::null()).stderr(Stdio::null()).status().await;
            if tokio::time::timeout(Duration::from_secs(10), c.wait()).await.is_err() { let _ = c.kill().await; }
        }
    }

    pub fn state(&self, since: u64, local: bool) -> Value {
        let acc = self.access();
        let mode = acc["mode"].clone();
        let mut st = self.st.lock().unwrap();
        st.hitches.retain(|t| t.elapsed() < Duration::from_secs(300));
        st.requests.retain(|r| r.at.elapsed() < Duration::from_secs(300));
        st.joins.retain(|r| r.at.elapsed() < Duration::from_secs(100));
        let state = if st.pid.is_none() { "off" } else if st.stop_at.is_some() { "stopping" } else if st.running.is_empty() { "starting" } else { "on" };
        let mut v = json!({
            "state": state, "cpu": st.cpu, "ram": st.ram, "dbRam": st.db_ram, "uptime": st.started.map(|t| t.elapsed().as_secs()).unwrap_or(0),
            "players": st.players.len(), "plist": st.players, "hitches": st.hitches.len(), "pcTotal": st.pc_total, "pcUsed": st.pc_used,
            "f8Ver": st.f8_ver, "errVer": st.err_ver, "errCount": st.errs.iter().filter(|e| e.1.level == "err").count(), "running": st.running, "auto": st.auto,
            "log": st.log.iter().filter(|l| l.0 > since).map(|l| json!({ "i": l.0, "t": l.1 })).collect::<Vec<_>>(), "seq": st.seq, "public": st.public, "mode": mode, "title": acc["title"], "needKey": local && !crate::setup::has_key(&self.dir),
            "joins": st.joins.iter().map(|j| json!({ "id": j.id, "name": j.name })).collect::<Vec<_>>(),
        });
        if local { v["requests"] = json!(st.requests.iter().filter(|r| r.state == "wait").map(|r| json!({ "match": r.code, "name": r.name })).collect::<Vec<_>>()); }
        v
    }
    pub fn errors(&self) -> Value {
        json!({ "list": self.st.lock().unwrap().errs.iter().map(|(_, e)| json!({ "script": e.script, "msg": e.msg, "level": e.level, "src": e.src, "count": e.count, "time": e.time, "detail": e.detail })).collect::<Vec<_>>() })
    }
    pub fn clear_errors(&self) { let mut s = self.st.lock().unwrap(); s.errs.clear(); s.err_last = None; s.err_ver += 1; }
    pub fn f8(&self) -> Value { json!({ "list": self.st.lock().unwrap().f8 }) }
    pub fn clear_f8(&self) { let mut s = self.st.lock().unwrap(); s.f8.clear(); s.f8_ver += 1; }
    pub fn set_auto(&self, on: bool) { self.st.lock().unwrap().auto = on; let f = self.dir.join("panel-auto.txt"); if on { let _ = std::fs::write(f, "1"); } else { let _ = std::fs::remove_file(f); } }

    // ---- resources ----
    pub fn list(&self) -> Vec<Res> {
        let mut out = vec![];
        fn scan(dir: &Path, cat: &str, out: &mut Vec<Res>, depth: u8) {
            if dir.join("fxmanifest.lua").exists() { out.push(manifest(dir, cat)); return }
            if depth > 12 { return }
            let mut d: Vec<_> = std::fs::read_dir(dir).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.is_dir()).collect();
            d.sort();
            for p in d {
                let n = name_of(&p);
                if n.starts_with('_') { continue }
                let c = if n.starts_with('[') { format!("{cat}/{n}").trim_start_matches('/').to_string() } else { cat.to_string() };
                scan(&p, &c, out, depth + 1);
            }
        }
        scan(&self.resources(), "", &mut out, 0);
        let have: HashSet<String> = out.iter().flat_map(|r| std::iter::once(r.name.clone()).chain(r.provides.clone())).collect();
        for r in &mut out {
            r.miss = r.deps.iter().filter(|d| !have.contains(*d)).cloned().collect();
            r.warn = r.refs.iter().filter(|d| !have.contains(*d) && !r.miss.contains(d)).cloned().collect();
        }
        out
    }
    pub fn list_json(&self) -> Value { json!({ "list": self.list().iter().map(|r| json!({ "name": r.name, "cat": r.cat, "ver": r.ver, "author": r.author, "desc": r.desc, "miss": r.miss, "warn": r.warn })).collect::<Vec<_>>() }) }
    pub fn path_of(&self, name: &str) -> Option<PathBuf> { self.list().into_iter().find(|r| r.name == name).map(|r| r.path) }
    fn write_axis_cfg(&self) -> Result<()> {
        let l: Vec<String> = load_order(&self.list()).into_iter().map(|n| format!("ensure {n}")).collect();
        std::fs::write(self.data().join("axis.cfg"), l.join("\n") + "\n")?;
        Ok(())
    }
    /// nove .sql ve skriptech se naimportuji samy, jen jednou a nikdy ne ty, co mazou data
    async fn import_sql(&self) -> Result<()> {
        let state = self.dir.join("sql-done.txt");
        let mut done: HashSet<String> = std::fs::read_to_string(&state).unwrap_or_default().lines().map(String::from).collect();
        for r in self.list().iter().filter(|r| r.cat.starts_with("[axis]")) {
            let mut files = vec![]; walk(&r.path, &mut files);
            for f in files.iter().filter(|f| f.extension().is_some_and(|e| e.eq_ignore_ascii_case("sql"))) {
                let id = f.display().to_string();
                if f.strip_prefix(&r.path).is_ok_and(|p| p.components().any(|c| c.as_os_str().to_string_lossy().starts_with('_'))) || !done.insert(id.clone()) { continue }
                let sql = String::from_utf8_lossy(&std::fs::read(f)?).into_owned();
                let test = re!(r"(?i)ON (DELETE|UPDATE) \w+").replace_all(&sql, "").into_owned();
                if re!(r"(?i)\b(DROP|TRUNCATE|DELETE)\b").is_match(&test) { self.log(&format!("panel: POZOR {} maze data, neimportuju ho automaticky", name_of(f))); }
                else { self.sql_raw(&sql, "axis", true).await?; self.log(&format!("panel: naimportovano SQL {}", name_of(f))); }
                std::fs::write(&state, done.iter().cloned().collect::<Vec<_>>().join("\n"))?;
            }
        }
        Ok(())
    }
    /// hlidani slozek: nove skripty zapne, smazane vypne, po ulozeni volitelne restartuje
    async fn watch(&self) {
        let all: Vec<Res> = self.list().into_iter().filter(|r| r.cat.starts_with("[axis]")).collect();
        let names: HashSet<String> = all.iter().map(|r| r.name.clone()).collect();
        let (mut fresh, mut gone, mut changed) = (vec![], vec![], vec![]);
        {
            let mut st = self.st.lock().unwrap();
            let mut known = st.known.take().unwrap_or_else(|| names.clone());
            for r in all.iter().filter(|r| !known.contains(&r.name)) {
                // pockat, az se dokopiruje
                let mut f = vec![]; walk(&r.path, &mut f);
                let sig = format!("{}/{}/{}", stamp(&f), f.len(), f.iter().filter_map(|p| p.metadata().ok()).map(|m| m.len()).sum::<u64>());
                if st.pending.get(&r.name) != Some(&sig) { st.pending.insert(r.name.clone(), sig); continue }
                st.pending.remove(&r.name); fresh.push(r.name.clone());
            }
            known.extend(fresh.iter().cloned());
            known.retain(|n| { let ok = names.contains(n); if !ok { gone.push(n.clone()); } ok });
            st.known = Some(known);
            if !st.auto { st.stamps.clear(); st.dirty.clear(); }
            else {
                for r in all.iter().filter(|r| st_running(&st.running, &r.name)).cloned().collect::<Vec<_>>() {
                    let mut f = vec![]; walk(&r.path, &mut f);
                    f.retain(|p| p.extension().is_some_and(|e| ["lua", "js", "html", "css"].iter().any(|x| e.eq_ignore_ascii_case(x))) && !p.to_string_lossy().contains("node_modules"));
                    let t = stamp(&f);
                    match st.stamps.insert(r.path.clone(), t) { None => {} Some(o) if o != t => { st.dirty.insert(r.path.clone()); } _ => if st.dirty.remove(&r.path) { changed.push(r.name.clone()); } }
                }
            }
        }
        if !fresh.is_empty() { if let Err(e) = self.import_sql().await { self.log(&format!("panel: SQL import selhal: {e}")); } }
        for n in &fresh { self.log(&format!("panel: novy script {n}, zapinam")); self.send("refresh"); self.send(&format!("ensure {n}")); }
        for n in &gone { self.log(&format!("panel: script {n} zmizel, vypinam")); self.send(&format!("stop {n}")); self.send("refresh"); }
        for n in &changed { self.log(&format!("panel: zmena v {n}, restartuju")); self.send("refresh"); self.send(&format!("restart {n}")); }
        if !fresh.is_empty() || !gone.is_empty() { let _ = self.write_axis_cfg(); }
    }

    /// bezi porad: stav serveru, vykon PC, chyby ze hry, hlidani slozek
    pub fn run(self: &Arc<Self>) {
        let me = self.clone();
        tokio::spawn(async move {
            let http = reqwest::Client::builder().timeout(Duration::from_secs(2)).no_proxy().build().unwrap();
            let Ok(mut sys) = sysinfo::System::new() else { return };
            let cores = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(1) as f64;
            let mut n = 0u64;
            loop {
                tokio::time::sleep(Duration::from_secs(2)).await;
                n += 1;
                let (pid, up) = { let s = me.st.lock().unwrap(); (s.pid, s.started.map(|t| t.elapsed().as_secs()).unwrap_or(0)) };
                let db = me.db.lock().await.as_ref().and_then(|c| c.id());
                let pids: Vec<sysinfo::Pid> = pid.iter().chain(db.iter()).map(|p| sysinfo::Pid::from_u32(*p)).collect();
                sys.refresh_processes(sysinfo::ProcessesToUpdate::Some(&pids), true);
                if n % 5 == 1 { sys.refresh_memory(); }
                {
                    let mut s = me.st.lock().unwrap();
                    let gb = |b: u64| (b as f64 / 1073741824.0 * 10.0).round() / 10.0;
                    s.pc_total = gb(sys.total_memory()); s.pc_used = gb(sys.used_memory());
                    s.db_ram = db.and_then(|p| sys.process(sysinfo::Pid::from_u32(p))).map(|p| p.memory() / 1048576).unwrap_or(0);
                    if let Some(p) = pid.and_then(|p| sys.process(sysinfo::Pid::from_u32(p))) { s.cpu = (p.cpu_usage() as f64 / cores * 10.0).round() / 10.0; s.ram = p.memory() / 1048576; }
                }
                if pid.is_some() {
                    let get = |u: &str| { let r = http.get(format!("http://127.0.0.1:{PORT}/{u}")); async move { r.send().await.ok()?.json::<Value>().await.ok() } };
                    let (i, p) = tokio::join!(get("info.json"), get("players.json"));
                    let mut s = me.st.lock().unwrap();
                    if s.pid == pid {
                        if let Some(r) = i.as_ref().and_then(|i| i["resources"].as_array()) { s.running = r.iter().filter_map(|x| x.as_str().map(String::from)).collect(); }
                        if let Some(Value::Array(p)) = p { s.players = p.iter().map(|x| json!({ "id": x["id"], "name": x["name"], "ping": x["ping"] })).collect(); }
                    }
                }
                let ready = { let s = me.st.lock().unwrap(); !s.running.is_empty() && s.stop_at.is_none() };
                if ready && up > 25 { me.watch().await; }
                { let mut s = me.st.lock().unwrap(); let _ = read_game(&mut s); }
            }
        });
        tokio::spawn(crate::public::run(self.clone()));
    }

    // ---- soubory (jen uvnitr [axis]) ----
    pub fn safe(&self, rel: &str) -> Result<PathBuf> {
        let mut p = self.src();
        for c in Path::new(&rel.replace('\\', "/")).components() {
            match c {
                Component::Normal(n) => {
                    let n = n.to_string_lossy();
                    if n.contains([':', '*', '?', '"', '<', '>', '|', '\0']) || n.ends_with(['.', ' ']) { bail!("Špatný název: {n}") }
                    p.push(&*n);
                }
                Component::CurDir | Component::RootDir => {}
                _ => bail!("Mimo složku se skripty"),
            }
        }
        Ok(p)
    }
    pub fn dir_list(&self, rel: &str) -> Result<Value> {
        let base = self.src();
        let dir = self.safe(rel)?;
        let mut l = vec![];
        for e in std::fs::read_dir(&dir).map_err(|_| anyhow!("Složka neexistuje"))?.flatten() {
            let Ok(m) = std::fs::metadata(e.path()) else { continue };
            let t = m.modified().unwrap_or(UNIX_EPOCH);
            l.push(json!({ "name": e.file_name().to_string_lossy(), "dir": m.is_dir(), "size": if m.is_dir() { 0 } else { m.len() }, "time": chrono::DateTime::<Local>::from(t).format("%-d.%-m.%Y %H:%M").to_string(), "stamp": t.duration_since(UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0) }));
        }
        let mut r = dir.as_path();
        let mut res = String::new();
        while r != base { if r.join("fxmanifest.lua").exists() { res = name_of(r); break } match r.parent() { Some(p) => r = p, None => break } }
        Ok(json!({ "list": l, "res": res }))
    }
    pub fn save_file(&self, rel: &str, text: &str) -> Result<()> {
        let p = self.safe(rel)?;
        if p == self.src() || p.is_dir() { bail!("Špatný název souboru") }
        if let Some(d) = p.parent() { std::fs::create_dir_all(d)?; }
        std::fs::write(p, text)?; Ok(())
    }
    pub fn upload_tmp(&self) -> Result<PathBuf> { let d = self.dir.join("upload-tmp"); std::fs::create_dir_all(&d)?; Ok(d.join(random_hex(8))) }
    pub fn fs_action(&self, b: &Value) -> Result<String> {
        let _g = self.files.lock().unwrap();
        if let (Some(l), "delete") = (b["ps"].as_array(), s(&b["action"])) {
            let bin = self.dir.join("trash").join(format!("{}-{}", Local::now().format("%Y%m%d-%H%M%S"), random_hex(3)));
            std::fs::create_dir_all(&bin)?;
            for x in l { let p = self.safe(s(x))?; if p == self.src() { bail!("Vyber soubor nebo složku") } std::fs::rename(&p, bin.join(name_of(&p))).with_context(|| name_of(&p))?; }
            return Ok(if l.len() == 1 { "Smazáno".into() } else { format!("Smazáno: {}", l.len()) });
        }
        let p = self.safe(s(&b["p"]))?;
        if p == self.src() { bail!("Vyber soubor nebo složku") }
        Ok(match s(&b["action"]) {
            "mkdir" => { std::fs::create_dir_all(&p)?; "Složka vytvořena".into() }
            "rename" => { let to = self.safe(s(&b["to"]))?; if to.exists() { bail!("Cíl už existuje") } std::fs::rename(&p, &to)?; "Přejmenováno".into() }
            "delete" => {
                // nic se nemaze natrvalo, jde to do kose
                let bin = self.dir.join("trash").join(format!("{}-{}", Local::now().format("%Y%m%d-%H%M%S"), random_hex(3)));
                std::fs::create_dir_all(&bin)?;
                std::fs::rename(&p, bin.join(name_of(&p)))?;
                "Přesunuto do koše".into()
            }
            _ => bail!("Neznámá akce"),
        })
    }
    pub fn read_cfg(&self) -> Result<String> { Ok(std::fs::read_to_string(self.cfg())?) }
    pub fn save_cfg(&self, t: &str) -> Result<String> {
        if t.trim().is_empty() { bail!("Prázdný soubor neuložím") }
        std::fs::copy(self.cfg(), self.data().join("server.cfg.bak"))?;
        std::fs::write(self.cfg(), t)?;
        Ok("Uloženo (záloha je server.cfg.bak). Projeví se po restartu serveru.".into())
    }

    // ---- kdo smi na server ----
    pub fn access(&self) -> Value {
        let mut v: Value = std::fs::read(self.dir.join("access.json")).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or(json!({}));
        if !["open", "whitelist", "dev"].contains(&s(&v["mode"])) { v["mode"] = json!("dev"); }
        if s(&v["title"]).is_empty() { v["title"] = json!("FiveM Server"); }
        if !v["note"].is_string() { v["note"] = json!(""); }
        if !v["people"].is_array() { v["people"] = json!([]); }
        v
    }
    pub fn save_access(&self, b: &Value) -> Result<String> {
        let old = self.access();
        let clean = |v: &Value, n: usize| s(v).replace(['"', '\r', '\n', ';', '\\', '^'], "").trim().chars().take(n).collect::<String>();
        let mode = s(&b["mode"]);
        if !["open", "whitelist", "dev"].contains(&mode) { bail!("Neznámý režim") }
        let mut title = clean(&b["title"], 28);
        if title.is_empty() { title = "FiveM Server".into(); }
        let (mut people, mut seen, mut bad) = (vec![], HashSet::new(), vec![]);
        for p in b["people"].as_array().into_iter().flatten() {
            let Some(id) = ident(s(&p["id"])) else { bad.push(s(&p["id"]).to_string()); continue };
            if !seen.insert(id.clone()) { continue }
            people.push(json!({ "id": id, "name": clean(&p["name"], 24), "role": if p["role"] == "admin" { "admin" } else { "allow" } }));
        }
        let new = json!({ "title": title, "mode": mode, "note": clean(&b["note"], 90), "people": people });
        std::fs::write(self.dir.join("access.json"), serde_json::to_string_pretty(&new)?)?;
        self.write_access_cfg()?;
        let adm = |v: &Value| v["people"].as_array().unwrap().iter().filter(|p| p["role"] == "admin").map(|p| s(&p["id"]).to_string()).collect::<HashSet<_>>();
        let (a, z) = (adm(&old), adm(&new));
        for l in access_lines(&new) { if !l.starts_with("add_principal") { self.quiet(l); } }
        for id in a.difference(&z) { self.quiet(format!("remove_principal identifier.{id} group.admin")); }
        for id in z.difference(&a) { self.quiet(format!("add_principal identifier.{id} group.admin")); }
        Ok(if bad.is_empty() { "Uloženo".into() } else { format!("Chyba: tohle ID neznám: {}", bad.join(", ")) })
    }
    fn write_access_cfg(&self) -> Result<()> {
        let mut l = access_lines(&self.access());
        l.push(format!("set axis_panel_key \"{}\"", self.key));
        // hrac nesmi podvrhnout cizi adresu hlavickou
        l.push("set sv_proxyIPRanges \"255.255.255.255/32\"".into());
        std::fs::write(self.data().join("access.cfg"), l.join("\n") + "\n")?;
        Ok(())
    }
    /// Radek z queue: hrac chce do hry a neni na seznamu. true = do konzole nepatri.
    fn join_line(&self, line: &str) -> bool {
        let Some(c) = re!(r"^\[\s*script:axis_queue\]\s*AXISJOIN (\S+) (\S+) (\S+) (.*)$").captures(line) else { return false };
        if c[1] != self.key { return true }
        let ids: Vec<String> = c[3].split(',').filter_map(ident).collect();
        let Some(id) = ["discord:", "fivem:", "license:", "license2:", "steam:"].iter().find_map(|k| ids.iter().find(|i| i.starts_with(k))).cloned() else { return true };
        let name: String = c[4].trim().chars().filter(|c| !c.is_control()).take(24).collect();
        let owner = {
            let mut st = self.st.lock().unwrap();
            if st.denied.contains(&id) { return true }
            // hostitel prave klikl na Hrat a pripojil se z tohohle PC
            if c[2].split(':').next() == Some("127.0.0.1") && st.armed.take_if(|t| t.elapsed() < Duration::from_secs(600)).is_some() { true }
            else {
                match st.joins.iter_mut().find(|j| j.id == id) { Some(j) => j.at = Instant::now(), None => if st.joins.len() < 10 { st.joins.push(Join { id: id.clone(), name: name.clone(), at: Instant::now() }); } }
                false
            }
        };
        if owner { let _ = self.add_person(&id, &name, "admin"); }
        true
    }
    pub fn arm(&self) {
        let any = self.access()["people"].as_array().unwrap().iter().any(|p| p["role"] == "admin");
        if !any { self.st.lock().unwrap().armed = Some(Instant::now()); }
    }
    fn add_person(&self, id: &str, name: &str, role: &str) -> Result<String> {
        let mut a = self.access();
        let l = a["people"].as_array_mut().unwrap();
        l.retain(|p| p["id"] != id);
        l.push(json!({ "id": id, "name": name, "role": role }));
        self.save_access(&a)
    }
    pub fn answer_join(&self, id: &str, role: &str) -> Result<String> {
        let j = { let mut st = self.st.lock().unwrap(); let i = st.joins.iter().position(|j| j.id == id).ok_or_else(|| anyhow!("Hráč už nečeká"))?; let j = st.joins.remove(i); if role == "no" { st.denied.insert(j.id.clone()); } j };
        if role == "no" { return Ok("Odmítnuto".into()) }
        self.add_person(&j.id, &j.name, role)?;
        Ok(format!("{} může hrát", j.name))
    }

    // ---- kdo smi do panelu (podle klice jeho Axis Hostu, nejde podvrhnout) ----
    pub fn devices(&self) -> Vec<Value> { std::fs::read(self.dir.join("devices.json")).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default() }
    pub fn save_devices(&self, d: &[Value]) -> Result<()> { std::fs::write(self.dir.join("devices.json"), serde_json::to_string_pretty(d)?)?; Ok(()) }
    pub fn allowed(&self, peer: &str) -> bool { self.devices().iter().any(|d| d["peer"] == peer) }
}

async fn read_lines<R: tokio::io::AsyncRead + Unpin>(me: Arc<Host>, r: R) {
    let mut r = BufReader::new(r);
    let mut b = vec![];
    while let Ok(n) = r.read_until(b'\n', &mut b).await { if n == 0 { break } me.log(&String::from_utf8_lossy(&b)); b.clear(); }
}
fn restart_soon(me: Arc<Host>) -> std::pin::Pin<Box<dyn std::future::Future<Output = ()> + Send>> {
    Box::pin(async move {
        for _ in 0..20 { if !port_open(PORT).await { break } tokio::time::sleep(Duration::from_millis(250)).await; }
        if let Err(e) = me.start().await { me.log(&format!("panel: restart selhal: {e:#}")); }
    })
}
pub fn s(v: &Value) -> &str { v.as_str().unwrap_or("") }
fn name_of(p: &Path) -> String { p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default() }
fn st_running(l: &[String], n: &str) -> bool { l.iter().any(|x| x == n) }
async fn port_open(p: u16) -> bool { matches!(tokio::time::timeout(Duration::from_millis(1500), tokio::net::TcpStream::connect(("127.0.0.1", p))).await, Ok(Ok(_))) }
fn walk(d: &Path, out: &mut Vec<PathBuf>) { for e in std::fs::read_dir(d).into_iter().flatten().flatten() { let p = e.path(); if e.file_type().is_ok_and(|t| t.is_dir()) { walk(&p, out) } else { out.push(p) } } }
fn stamp(f: &[PathBuf]) -> u128 { f.iter().filter_map(|p| p.metadata().ok()?.modified().ok()).map(|t: SystemTime| t.duration_since(UNIX_EPOCH).map(|d| d.as_millis()).unwrap_or(0)).max().unwrap_or(0) }
fn sql_name(n: &str) -> Result<String> { if n.is_empty() || !n.chars().all(|c| c.is_alphanumeric() || c == '_' || c == '$') { bail!("Špatný název") } Ok(format!("`{n}`")) }
fn sql_value(v: &Value) -> String {
    let t = match v { Value::Null => return "NULL".into(), Value::String(x) => x.clone(), x => x.to_string() };
    format!("CONVERT(X'{}' USING utf8mb4)", t.bytes().map(|b| format!("{b:02X}")).collect::<String>())
}
pub fn ident(v: &str) -> Option<String> {
    let v = v.trim().to_lowercase();
    if re!(r"^\d{15,21}$").is_match(&v) { return Some(format!("discord:{v}")) }
    re!(r"^(discord:\d{15,21}|fivem:\d{1,12}|license2?:[0-9a-f]{40}|steam:[0-9a-f]{15,17})$").is_match(&v).then_some(v)
}
fn access_lines(a: &Value) -> Vec<String> {
    let by = |r: &str| a["people"].as_array().unwrap().iter().filter(|p| p["role"] == r).map(|p| s(&p["id"]).to_string()).collect::<Vec<_>>();
    let mut l = vec![
        format!("set axis_name \"{}\"", s(&a["title"])), format!("sets sv_projectName \"{}\"", s(&a["title"])), format!("set axis_mode \"{}\"", s(&a["mode"])),
        format!("set axis_note \"{}\"", s(&a["note"])), format!("set axis_allow \"{}\"", by("allow").join(",")),
    ];
    l.extend(by("admin").iter().map(|i| format!("add_principal identifier.{i} group.admin")));
    l
}

fn manifest(dir: &Path, cat: &str) -> Res {
    let raw = String::from_utf8_lossy(&std::fs::read(dir.join("fxmanifest.lua")).unwrap_or_default()).into_owned();
    let x = re!(r"(?s)--\[\[.*?\]\]").replace_all(&raw, "");
    let x = re!(r"(?m)--.*$").replace_all(&x, "").into_owned();
    let one = |r: &Regex| r.captures(&x).map(|c| c.get(1).or(c.get(2)).unwrap().as_str().to_string()).unwrap_or_default();
    let many = |r: &Regex, t: &str| r.captures_iter(t).map(|c| c[1].to_string()).collect::<Vec<_>>();
    let mut deps = vec![];
    for b in re!(r"(?s)\bdependencies\s*\{(.*?)\}").captures_iter(&x) { deps.extend(many(re!(r#"['"]([^'"]+)['"]"#), &b[1])); }
    deps.extend(many(re!(r#"\bdependency\s*\(?\s*['"]([^'"]+)['"]"#), &x));
    deps.retain(|d| !d.starts_with('/'));
    let mut refs = many(re!(r#"['"]@([\w\-\.]+)/"#), &x);
    for l in [&mut deps, &mut refs] { let mut seen = HashSet::new(); l.retain(|d| seen.insert(d.clone())); }
    Res {
        name: name_of(dir), cat: cat.into(), path: dir.into(),
        ver: one(re!(r#"(?m)^\s*version\s*\(?\s*(?:'([^']*)'|"([^"]*)")"#)), author: one(re!(r#"(?m)^\s*author\s*\(?\s*(?:'([^']*)'|"([^"]*)")"#)), desc: one(re!(r#"(?m)^\s*description\s*\(?\s*(?:'([^']*)'|"([^"]*)")"#)),
        provides: many(re!(r#"(?m)^\s*provide\s*\(?\s*['"]([^'"]+)['"]"#), &x), deps, refs, ..Default::default()
    }
}
/// zavislosti vzdy pred tim, kdo je potrebuje
fn load_order(all: &[Res]) -> Vec<String> {
    let mine: BTreeMap<&str, &Res> = all.iter().filter(|r| r.cat.starts_with("[axis]")).map(|r| (r.name.as_str(), r)).collect();
    let mut by: HashMap<&str, &Res> = mine.iter().map(|(k, v)| (*k, *v)).collect();
    for r in mine.values() { for p in &r.provides { by.entry(p).or_insert(r); } }
    fn visit<'a>(r: &'a Res, by: &HashMap<&str, &'a Res>, seen: &mut HashSet<&'a str>, out: &mut Vec<String>) {
        if !seen.insert(&r.name) { return }
        for d in r.deps.iter().chain(&r.refs) { if let Some(x) = by.get(d.as_str()) { visit(x, by, seen, out); } }
        out.push(r.name.clone());
    }
    let (mut seen, mut out) = (HashSet::new(), vec![]);
    let first = ["oxmysql", "ox_lib", "es_extended", "axis_fonts", "axis_notify", "ox_target", "ox_inventory"];
    let core = ["axis_appearance", "axis_multicharacter", "axis_core"];
    for n in first { if let Some(r) = by.get(n) { visit(r, &by, &mut seen, &mut out); } }
    for r in mine.values().filter(|r| r.cat.contains("[mlo]")) { visit(r, &by, &mut seen, &mut out); }
    for n in core { if let Some(r) = by.get(n) { visit(r, &by, &mut seen, &mut out); } }
    for r in mine.values() { visit(r, &by, &mut seen, &mut out); }
    out
}

fn add_error(st: &mut St, line: &str, src: &'static str) {
    let mut msg = line.to_string();
    let mut tag = String::new();
    if src == "hra" { msg = re!(r"^\[\s*\d+\]\s*\[[^\]]*\]\s*(?:\S+\s+)??\S*/\s").replace(&msg, "").into_owned(); }
    if let Some(c) = re!(r"^\[\s*([^\]]+?)\s*\]\s?(.*)$").captures(&msg.clone()) { tag = c[1].into(); msg = c[2].into(); }
    let msg = msg.trim_end().to_string();
    // radky s cestou k chybe patri k predchozi chybe
    if let Some(i) = st.err_last {
        if re!(r"^\s*(>|at )?.*\(@[\w\-]+/").is_match(&msg) { let d = &mut st.errs[i].1.detail; let t = msg.trim().to_string(); if d.len() < 8 && !d.contains(&t) { d.push(t); st.err_ver += 1; } return }
    }
    if re!(r"Server list query returned an error|OnConnectionError|^> |^panel").is_match(&msg) { st.err_last = None; return }
    let level = if re!(r"(?i)SCRIPT ERROR|Error loading script|Error running|Error parsing|Couldn.t start resource|Could not find dependency|was unable to execute|^\s*(\[ERROR\]|ERROR\b|Error:)|attempt to (index|call|compare|perform)|license key.*(invalid|fail|not)|(invalid|could not).*license key|Failed to load script").is_match(&msg) { "err" }
        else if re!(r"(?i)could not find file|^Warning:").is_match(&msg) { "warn" } else { st.err_last = None; return };
    let g = |r: &Regex, t: &str| r.captures(t).map(|c| c[1].to_string());
    let script = g(re!(r"SCRIPT ERROR: @([\w\-]+)/"), &msg).or_else(|| g(re!(r"Could not find dependency \S+ for resource ([\w\-]+)"), &msg)).or_else(|| g(re!(r"Couldn.t start resource ([\w\-]+)"), &msg))
        .or_else(|| g(re!(r"^(?:script|resources):(.+)$"), &tag)).or_else(|| g(re!(r"@([\w\-]+)/"), &msg)).unwrap_or_else(|| "ostatni".into());
    let key = format!("{src}|{script}|{}", re!(r"\d{4,}").replace_all(&msg, "N"));
    let i = match st.errs.iter().position(|e| e.0 == key) {
        Some(i) => { let e = &mut st.errs[i].1; e.count += 1; e.time = now(); i }
        None => { if st.errs.len() >= 200 { return } st.errs.push((key, Err_ { script, msg, level, src, count: 1, time: now(), detail: vec![] })); st.errs.len() - 1 }
    };
    st.err_last = Some(i); st.err_ver += 1;
}

// ---- chyby ze hry (F8), jen z pripojeni na tenhle server ----
fn game_dir() -> PathBuf { std::env::var("AXIS_FXLOGS").map(PathBuf::from).unwrap_or_else(|_| Path::new(&std::env::var("LOCALAPPDATA").unwrap_or_default()).join("FiveM/FiveM.app/logs")) }
fn game_file() -> Option<PathBuf> { std::fs::read_dir(game_dir()).ok()?.flatten().map(|e| e.path()).filter(|p| { let n = name_of(p); n.starts_with("CitizenFX_log_") && n.ends_with(".log") }).max() }
fn game_start() -> GameLog {
    let Some(f) = game_file() else { return GameLog::default() };
    let n = std::fs::File::open(&f).and_then(|x| x.metadata()).map(|m| m.len()).unwrap_or(0);
    GameLog { file: f, pos: n, base: n, local: false }
}
fn read_game(st: &mut St) -> Option<()> {
    use std::io::{Read, Seek, SeekFrom};
    let f = game_file()?;
    if f != st.game.file { st.game = GameLog { file: f.clone(), ..Default::default() }; }
    let mut h = std::fs::File::open(&f).ok()?;
    h.seek(SeekFrom::Start(st.game.pos)).ok()?;
    let mut b = vec![]; h.take(2 << 20).read_to_end(&mut b).ok()?;
    let end = b.iter().rposition(|c| *c == b'\n')? + 1;
    st.game.pos += end as u64;
    let text = String::from_utf8_lossy(&b[..end]).into_owned();
    if !st.game.local {
        if re!(r"127\.0\.0\.1|localhost:30120").is_match(&text) { st.game.local = true; st.game.pos = st.game.base; }
        return None;
    }
    for l in text.lines() {
        if l.contains("unknown font") || !re!(r"(?i)MainThrd/.*(\^1|\^3|SCRIPT ERROR|\berror\b|warning|failed|could ?not|exception|\(@[\w\-]+/)|DumpServer\].*(An error at|GTA5_b\d+\.exe|crash hash)").is_match(l) { continue }
        let c = re!(r"^\[\s*\d+\]\s*\[[^\]]*\].*?/\s").replace(l, "").into_owned();
        st.f8.push(re!(r"\^[0-9]").replace_all(&c, "").trim_end().to_string()); st.f8_ver += 1;
    }
    let n = st.f8.len(); if n > 500 { st.f8.drain(..n - 500); }
    st.err_last = None;
    let mut follow = 0;
    for l in text.lines() {
        let c = re!(r"\^[0-9]").replace_all(l, "").trim_end().to_string();
        if re!(r"SCRIPT ERROR|Error loading script|Failed to load script|Error running|Error parsing").is_match(&c) { add_error(st, &c, "hra"); follow = 8; }
        else if follow > 0 && re!(r"\(@[\w\-]+/").is_match(&c) { add_error(st, &c, "hra"); follow -= 1; }
        else { follow = 0; }
    }
    Some(())
}
