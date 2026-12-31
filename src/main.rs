#![cfg_attr(all(windows, not(debug_assertions)), windows_subsystem = "windows")]
mod host;
mod meet;
mod net;
mod public;
mod setup;
mod tunnel;
mod turbo;
mod update;
mod web;
mod win;

use anyhow::Result;
use serde_json::{json, Value};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

pub struct App {
    pub dir: PathBuf,
    pub token: String,
    pub host: Arc<host::Host>,
    pub setup: Mutex<setup::Status>,
    pub endpoint: OnceLock<iroh::Endpoint>,
    pub client: Mutex<Option<Arc<tunnel::Client>>>,
    pub update: Mutex<update::Ready>,
    hosting: AtomicBool,
    pub was_running: AtomicBool,
    pub key: iroh::SecretKey,
    pub turbo: turbo::Turbo,
    events: Box<dyn Fn(&str) + Send + Sync>,
}
impl App {
    pub fn hosting(&self) -> bool { self.hosting.load(Ordering::Relaxed) }
    pub fn set_hosting(&self) { self.hosting.store(true, Ordering::Relaxed); }
    pub fn code(&self) -> String { tunnel::code_of(&self.key.public()) }
    pub fn event(&self, e: &str) { (self.events)(e) }
    fn settings(&self) -> Value { std::fs::read(self.dir.join("settings.json")).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or(json!({})) }
    pub fn hosts(&self) -> Value { let s = self.settings(); if s["hosts"].is_array() { s["hosts"].clone() } else { json!([]) } }
    pub fn my_name(&self) -> String { self.settings()["name"].as_str().unwrap_or("").to_string() }
    pub fn remember(&self, code: &str, title: &str, name: &str) -> Result<()> {
        let mut h: Vec<Value> = self.hosts().as_array().cloned().unwrap_or_default();
        h.retain(|x| x["code"] != code); h.insert(0, json!({ "code": code, "title": title })); h.truncate(5);
        std::fs::write(self.dir.join("settings.json"), serde_json::to_string_pretty(&json!({ "name": name.chars().take(24).collect::<String>(), "hosts": h }))?)?;
        Ok(())
    }
    pub fn forget(&self, code: &str) -> Result<()> {
        let mut s = self.settings();
        if let Some(h) = s["hosts"].as_array_mut() { h.retain(|x| x["code"] != code); }
        std::fs::write(self.dir.join("settings.json"), serde_json::to_string_pretty(&s)?)?;
        Ok(())
    }
    /// FiveM se necha spustit jen z Pruzkumnika nebo prohlizece, jinak hodi chybu.
    pub fn play(&self) {
        #[cfg(windows)]
        let _ = std::process::Command::new(PathBuf::from(std::env::var_os("SystemRoot").unwrap_or("C:\\Windows".into())).join("explorer.exe")).arg(self.game_url()).spawn();
        #[cfg(not(windows))]
        let _ = open::that_detached(self.game_url());
    }
    pub fn game_url(&self) -> String {
        let p = self.client.lock().unwrap().as_ref().map(|c| c.game_port);
        format!("fivem://connect/127.0.0.1:{}", p.unwrap_or(tunnel::GAME_PORT))
    }
    /// Je tohle PC dosazitelne pro ostatni? "" = jeste se zjistuje, "ok", jinak duvod
    pub fn net(&self) -> String {
        use iroh::Watcher;
        let Some(e) = self.endpoint.get() else { return String::new() };
        if std::env::var("AXIS_NO_RELAY").is_ok() { return "ok".into() }
        let l = e.home_relay_status().get();
        if self.turbo.ready() || l.iter().any(|r| r.is_connected()) { return "ok".into() }
        l.iter().find_map(|r| r.last_error().map(|e| format!("{e:#}"))).unwrap_or_default().chars().take(300).collect()
    }
    pub async fn shutdown(&self) {
        let c = self.client.lock().unwrap().take();
        if let Some(c) = c { c.close().await; }
        self.was_running.store(self.host.is_running(), Ordering::Relaxed);
        self.turbo.stop().await;
        self.host.shutdown().await;
        // jeste stihnout zavrit port na routeru
        for _ in 0..40 { if self.host.st.lock().unwrap().public.is_empty() { break } tokio::time::sleep(std::time::Duration::from_millis(100)).await; }
        let _ = std::fs::remove_file(self.dir.join("app.json"));
    }
}

fn data_dir() -> PathBuf {
    if let Ok(d) = std::env::var("AXIS_DATA") { return d.into() }
    let base = std::env::var("LOCALAPPDATA").or_else(|_| std::env::var("HOME").map(|h| h + "/.local/share")).unwrap_or(".".into());
    PathBuf::from(base).join("AxisHost")
}
fn load_key(dir: &std::path::Path) -> Result<iroh::SecretKey> {
    let f = dir.join("identity.key");
    if let Ok(b) = std::fs::read(&f) { if let Ok(k) = <[u8; 32]>::try_from(b.as_slice()) { return Ok(iroh::SecretKey::from_bytes(&k)) } }
    let mut k = [0u8; 32];
    getrandom::fill(&mut k).map_err(|e| anyhow::anyhow!("{e}"))?;
    std::fs::write(f, k)?;
    Ok(iroh::SecretKey::from_bytes(&k))
}

/// Spusti server na pozadi a vrati adresu uvodni stranky.
async fn boot(events: Box<dyn Fn(&str) + Send + Sync>) -> Result<(Arc<App>, String)> {
    let dir = data_dir();
    std::fs::create_dir_all(&dir)?;
    let key = load_key(&dir)?;
    let app = Arc::new(App {
        host: host::Host::new(dir.clone()), token: host::random_hex(16), setup: Default::default(), endpoint: OnceLock::new(), client: Default::default(),
        update: Default::default(), hosting: AtomicBool::new(false), was_running: AtomicBool::new(false), key: key.clone(), turbo: Default::default(), events, dir: dir.clone(),
    });
    // stejny port pokazde, at si okno pamatuje oblibene
    let l = match tokio::net::TcpListener::bind(("127.0.0.1", 47120)).await { Ok(l) => l, Err(_) => tokio::net::TcpListener::bind(("127.0.0.1", 0)).await? };
    let url = format!("http://{}/", l.local_addr()?);
    std::fs::write(dir.join("app.json"), json!({ "url": url, "token": app.token, "code": app.code() }).to_string())?;
    tokio::spawn(web::serve_local(app.clone(), l));
    app.host.run();
    let a = app.clone();
    tokio::spawn(async move {
        loop {
            match tunnel::start(a.clone(), key.clone()).await { Ok(e) => { let _ = a.endpoint.set(e); break } Err(_) => tokio::time::sleep(std::time::Duration::from_secs(3)).await }
        }
    });
    tokio::spawn(update::run(app.clone()));
    tokio::spawn(turbo::run(app.clone()));
    // po aktualizaci pokracovat tam, kde se skoncilo
    if std::env::args().any(|a| a == "--host") && setup::installed(&app.dir) && setup::has_key(&app.dir) {
        app.set_hosting();
        let h = app.host.clone();
        if std::env::args().any(|a| a == "--run") { tokio::spawn(async move { let _ = h.start().await; }); }
        return Ok((app, format!("{url}panel")));
    }
    Ok((app, url))
}
/// Uz jednou bezi? Tak jen ukaz jeho okno.
async fn already_running() -> bool {
    let Some(v) = std::fs::read(data_dir().join("app.json")).ok().and_then(|b| serde_json::from_slice::<Value>(&b).ok()) else { return false };
    let c = reqwest::Client::builder().no_proxy().timeout(std::time::Duration::from_secs(2)).build().unwrap();
    c.post(format!("{}hub/focus", v["url"].as_str().unwrap_or(""))).header("X-Token", v["token"].as_str().unwrap_or("")).send().await.is_ok_and(|r| r.status().is_success())
}

fn main() {
    let rt = tokio::runtime::Runtime::new().unwrap();
    if std::env::args().any(|a| a == "--updated") { std::thread::sleep(std::time::Duration::from_millis(1500)); }
    else if rt.block_on(already_running()) { return }
    let headless = cfg!(not(windows)) || std::env::args().any(|a| a == "--headless");
    if headless {
        rt.block_on(async {
            let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<String>();
            let (app, url) = boot(Box::new(move |e| { let _ = tx.send(e.into()); })).await.unwrap();
            println!("{url}");
            let mut again = false;
            while let Some(e) = rx.recv().await { println!("event {e}"); if e == "quit" { break } if e == "play" { app.play(); } if e == "update" { again = true; break } }
            app.shutdown().await;
            let _ = update::apply(&app, again);
        });
        return;
    }
    #[cfg(windows)]
    win::window(rt);
}
