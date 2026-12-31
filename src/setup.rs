//! Prvni spusteni hostitele: stahne server a databazi z oficialnich zdroju a pripravi je.
use crate::{host, App};
use anyhow::{anyhow, bail, Context, Result};
use futures_util::StreamExt;
use include_dir::{include_dir, Dir};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use tokio::io::AsyncWriteExt;

static TEMPLATE: Dir = include_dir!("$CARGO_MANIFEST_DIR/template");

#[derive(Default, Clone)]
pub struct Status { pub running: bool, pub done: bool, pub step: String, pub pct: u32, pub error: String }
impl Status {
    pub fn json(&self) -> Value { json!({ "running": self.running, "done": self.done, "step": self.step, "pct": self.pct, "error": self.error }) }
}

pub fn valid_key(k: &str) -> bool {
    // cely klic: cfxk_<dlouha cast>_<kratka cast>; nedopsany se nesmi vzit
    let Some((a, b)) = k.strip_prefix("cfxk_").and_then(|r| r.rsplit_once('_')) else { return false };
    let ok = |s: &str| s.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-');
    (12..90).contains(&a.len()) && (4..20).contains(&b.len()) && ok(a) && ok(b)
}
pub fn save_key(dir: &Path, key: &str) -> Result<()> {
    let k = key.trim();
    if !valid_key(k) { bail!("Tohle není celý licenční klíč. Začíná cfxk_ a zkopíruj ho celý.") }
    std::fs::create_dir_all(dir.join("server-data"))?;
    // mimo server.cfg, at ho v panelu nevidi nikdo dalsi
    std::fs::write(dir.join("server-data/license.cfg"), format!("sv_licenseKey \"{k}\"\n"))?;
    // kdo si klic napsal primo do server.cfg, toho by prebil: nechat jen odkaz na license.cfg
    let cfg = dir.join("server-data/server.cfg");
    if let Ok(t) = std::fs::read_to_string(&cfg) {
        let own = |l: &str| { let l = l.trim(); let l = l.strip_prefix("set ").unwrap_or(l).trim(); l.to_lowercase().starts_with("sv_licensekey") };
        let mut l: Vec<&str> = t.lines().filter(|l| !own(l)).collect();
        if !l.iter().any(|l| l.trim() == "exec license.cfg") { l.insert(0, "exec license.cfg"); }
        let new = l.join("\n") + "\n";
        if new != t.replace('\r', "") { std::fs::write(&cfg, new)?; }
    }
    Ok(())
}
pub fn has_key(dir: &Path) -> bool { dir.join("server-data/license.cfg").exists() }
pub fn installed(dir: &Path) -> bool { dir.join("installed.txt").exists() }

fn step(app: &App, name: &str, pct: u32) { let mut s = app.setup.lock().unwrap(); s.step = name.into(); s.pct = pct; }

pub fn start(app: Arc<App>) {
    { let mut s = app.setup.lock().unwrap(); if s.running || s.done { return } *s = Status { running: true, step: "Začínám".into(), ..Default::default() }; }
    tokio::spawn(async move {
        let r = run(&app).await;
        let mut s = app.setup.lock().unwrap();
        s.running = false;
        match r { Ok(()) => { s.done = true; s.pct = 100; s.step = "Hotovo".into(); } Err(e) => { let t = format!("{e:#}"); s.error = if t.contains("error sending request") || t.contains("dns error") { "Nejde se připojit k internetu. Zkontroluj připojení, VPN nebo antivirus a zkus to znovu.".into() } else { t } } }
    });
}

async fn download(app: &App, url: &str, to: &Path, from: u32, till: u32) -> Result<()> {
    let r = reqwest::get(url).await?.error_for_status()?;
    let all = r.content_length().unwrap_or(0);
    let tmp = to.with_extension("part");
    let mut f = tokio::fs::File::create(&tmp).await?;
    let (mut s, mut got) = (r.bytes_stream(), 0u64);
    while let Some(b) = s.next().await {
        let b = b.context("Stahování se přerušilo")?;
        f.write_all(&b).await?;
        got += b.len() as u64;
        if all > 0 { app.setup.lock().unwrap().pct = from + ((till - from) as u64 * got.min(all) / all) as u32; }
    }
    f.flush().await?; drop(f);
    if all > 0 && got != all { bail!("Stahování se přerušilo") }
    tokio::fs::rename(&tmp, to).await?;
    Ok(())
}
/// Rozbali zip. strip = zahodi prvni slozku v archivu.
async fn unzip(zip: PathBuf, to: PathBuf, strip: bool) -> Result<()> {
    tokio::task::spawn_blocking(move || -> Result<()> {
        let mut z = zip::ZipArchive::new(std::fs::File::open(&zip)?)?;
        for i in 0..z.len() {
            let mut e = z.by_index(i)?;
            let Some(p) = e.enclosed_name() else { continue };
            let p: PathBuf = if strip { p.components().skip(1).collect() } else { p };
            if p.as_os_str().is_empty() { continue }
            let out = to.join(p);
            if e.is_dir() { std::fs::create_dir_all(&out)?; continue }
            if let Some(d) = out.parent() { std::fs::create_dir_all(d)?; }
            std::io::copy(&mut e, &mut std::fs::File::create(&out)?)?;
        }
        Ok(())
    }).await?
}
fn put_template(name: &str, into: &Path, always: bool) -> Result<()> {
    if into.join(name).exists() && !always { return Ok(()) }
    fn put(d: &Dir, into: &Path) -> Result<()> {
        for f in d.files() { let p = into.join(f.path()); std::fs::create_dir_all(p.parent().unwrap())?; std::fs::write(p, f.contents())?; }
        for s in d.dirs() { put(s, into)?; }
        Ok(())
    }
    put(TEMPLATE.get_dir(name).ok_or_else(|| anyhow!("chybí {name}"))?, into)
}

async fn fetch(app: &App, name: &str, url: &str, ready: &Path, dir: &Path, strip: bool, from: u32, till: u32) -> Result<()> {
    if ready.exists() { return Ok(()) }
    step(app, name, from);
    let zip = app.dir.join("downloads").join(format!("{}.zip", from));
    download(app, url, &zip, from, till).await.with_context(|| name.to_string())?;
    step(app, &format!("{name}: rozbaluju"), till);
    // rozbalit vedle a teprve hotove presunout, at po preruseni nezustane pulka
    let tmp = app.dir.join("downloads").join(format!("x{from}"));
    let _ = std::fs::remove_dir_all(&tmp);
    unzip(zip.clone(), tmp.clone(), strip).await.with_context(|| name.to_string())?;
    std::fs::create_dir_all(dir.parent().unwrap())?;
    if dir.exists() { std::fs::remove_dir_all(dir)?; }
    std::fs::rename(&tmp, dir)?;
    let _ = std::fs::remove_file(&zip);
    Ok(())
}

async fn run(app: &Arc<App>) -> Result<()> {
    let d = app.dir.clone();
    let res = d.join("server-data/resources");
    let axis = res.join("[axis]");
    for p in ["downloads", "logs"] { std::fs::create_dir_all(d.join(p))?; }
    std::fs::create_dir_all(&axis)?;

    if !d.join("server/FXServer.exe").exists() {
        step(app, "Hledám nejnovější FiveM server", 1);
        let v: Value = reqwest::get("https://changelogs-live.fivem.net/api/changelog/versions/win32/server").await?.error_for_status()?.json().await?;
        let url = v["recommended_download"].as_str().ok_or_else(|| anyhow!("FiveM teď nenabízí server ke stažení"))?;
        fetch(app, "FiveM server", url, &d.join("server/FXServer.exe"), &d.join("server"), false, 2, 50).await?;
    }
    if !d.join("mariadb/bin/mariadbd.exe").exists() {
        step(app, "Hledám databázi", 52);
        let v: Value = reqwest::get("https://downloads.mariadb.org/rest-api/mariadb/11.4/latest/").await?.error_for_status()?.json().await?;
        fn find(v: &Value) -> Option<String> {
            match v {
                Value::Object(o) => {
                    if let Some(n) = o.get("file_name").and_then(|n| n.as_str()) {
                        if n.starts_with("mariadb-") && n.ends_with("-winx64.zip") && !n.contains("debug") { return o.get("file_download_url").and_then(|u| u.as_str()).map(String::from) }
                    }
                    o.values().find_map(find)
                }
                Value::Array(a) => a.iter().find_map(find),
                _ => None,
            }
        }
        let url = find(&v).ok_or_else(|| anyhow!("Databázi teď nejde stáhnout"))?;
        fetch(app, "Databáze", &url, &d.join("mariadb/bin/mariadbd.exe"), &d.join("mariadb"), true, 53, 82).await?;
    }
    if !d.join("db-data/mysql").exists() {
        step(app, "Připravuju databázi", 86);
        let out = host::command(&d.join("mariadb/bin/mariadb-install-db.exe")).arg(format!("--datadir={}", d.join("db-data").display())).arg(format!("--port={}", host::DB_PORT)).output().await?;
        if !out.status.success() { bail!("Databázi se nepovedlo připravit: {}", String::from_utf8_lossy(&out.stderr).trim()) }
    }
    fetch(app, "oxmysql", "https://github.com/CommunityOx/oxmysql/releases/latest/download/oxmysql.zip", &axis.join("[core]/oxmysql/fxmanifest.lua"), &axis.join("[core]/oxmysql"), true, 90, 93).await?;
    fetch(app, "Mapy (bob74_ipl)", "https://github.com/Bob74/bob74_ipl/archive/refs/heads/master.zip", &axis.join("[mlo]/bob74_ipl/fxmanifest.lua"), &axis.join("[mlo]/bob74_ipl"), true, 94, 97).await?;
    put_template("axis_queue", &axis.join("[core]"), false)?;
    put_template("axis_spawn", &res.join("[dev]"), false)?;
    put_template("tx", &res.join("[dev]"), false)?;
    step(app, "Dokončuju", 98);
    app.host.ensure_db().await?;
    let cfg = d.join("server-data/server.cfg");
    if !cfg.exists() { std::fs::write(&cfg, CFG.replace("@DB@", &host::DB_PORT.to_string()))?; }
    std::fs::write(d.join("installed.txt"), "1")?;
    Ok(())
}

const CFG: &str = r#"endpoint_add_tcp "0.0.0.0:30120"
endpoint_add_udp "0.0.0.0:30120"
set sv_master1 ""

sv_hostname "FiveM Server"
sets sv_projectName "FiveM Server"
sets sv_projectDesc "Development server"
sv_maxclients 8
sv_enforceGameBuild 3258

# licencni klic je zvlast, at ho tu nikdo nevidi
exec license.cfg

set mysql_connection_string "mysql://root@127.0.0.1:@DB@/axis?charset=utf8mb4"

add_principal group.admin group.user
add_ace group.admin command allow
add_ace group.admin command.quit deny
add_ace group.admin axis.tx allow
exec access.cfg

ensure axis_spawn
ensure oxmysql

# skripty ze zalozky Soubory (generuje Axis Host)
exec axis.cfg

ensure tx
"#;
