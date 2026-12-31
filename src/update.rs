//! Aktualizace appky z GitHub Releases. Stahne se dopredu, overi otisk a vymeni se jen AxisHost.exe;
//! server, databaze, skripty i nastaveni lezi jinde a nesaha se na ne.
use crate::App;
use anyhow::{anyhow, bail, Result};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

#[derive(Default, Clone)]
pub struct Ready { pub version: String, pub file: PathBuf }

fn nums(v: &str) -> Vec<u32> { v.trim_start_matches('v').split('.').map(|x| x.parse().unwrap_or(0)).collect() }

async fn check(app: &App) -> Result<()> {
    let api = std::env::var("AXIS_UPDATE_URL").unwrap_or("https://api.github.com/repos/isthatlukx/axishost/releases/latest".into());
    let c = reqwest::Client::builder().user_agent("axis-host").connect_timeout(Duration::from_secs(10)).build()?;
    let v: Value = c.get(api).send().await?.error_for_status()?.json().await?;
    let tag = v["tag_name"].as_str().unwrap_or("").trim_start_matches('v').to_string();
    if nums(&tag) <= nums(env!("CARGO_PKG_VERSION")) || app.update.lock().unwrap().version == tag { return Ok(()) }
    let dir = app.dir.join("update");
    // verze, ktera tu nenastartovala, se znovu nezkousi
    if std::fs::read_to_string(dir.join("bad.txt")).is_ok_and(|b| b.trim() == tag) { return Ok(()) }
    let a = v["assets"].as_array().and_then(|a| a.iter().find(|a| a["name"] == "AxisHost.exe" && a["state"] == "uploaded")).ok_or_else(|| anyhow!("program jeste neni prilozeny"))?;
    let want = a["digest"].as_str().and_then(|d| d.strip_prefix("sha256:")).ok_or_else(|| anyhow!("chybi otisk"))?.to_lowercase();
    let b = c.get(a["browser_download_url"].as_str().unwrap_or("")).send().await?.error_for_status()?.bytes().await?;
    let got: String = Sha256::digest(&b).iter().map(|x| format!("{x:02x}")).collect();
    if got != want { bail!("otisk nesedi") }
    std::fs::create_dir_all(&dir)?;
    let file = dir.join("AxisHost.new");
    std::fs::write(&file, &b)?;
    *app.update.lock().unwrap() = Ready { version: tag, file };
    Ok(())
}
pub async fn run(app: Arc<App>) {
    let _ = std::fs::remove_dir_all(app.dir.join("update/old"));
    if let Ok(e) = std::env::current_exe() { let _ = std::fs::remove_file(e.with_extension("old")); }
    tokio::time::sleep(Duration::from_secs(1)).await;
    loop { let _ = check(&app).await; tokio::time::sleep(Duration::from_secs(1200)).await; }
}

/// Vola se uplne nakonec, kdyz uz server i databaze nebezi. relaunch = hned znovu otevrit.
pub fn apply(app: &App, relaunch: bool) -> Result<()> {
    let r = app.update.lock().unwrap().clone();
    if r.version.is_empty() { return Ok(()) }
    let exe = std::env::current_exe()?;
    let old = exe.with_extension("old");
    let _ = std::fs::remove_file(&old);
    std::fs::rename(&exe, &old)?;
    let put = || -> Result<()> {
        std::fs::copy(&r.file, &exe)?;
        #[cfg(unix)]
        std::fs::set_permissions(&exe, std::os::unix::fs::PermissionsExt::from_mode(0o755))?;
        Ok(())
    };
    if let Err(e) = put() { let _ = std::fs::remove_file(&exe); std::fs::rename(&old, &exe)?; return Err(e) }
    let _ = std::fs::remove_file(&r.file);
    if !relaunch { return Ok(()) }
    let mut args = vec!["--updated"];
    if app.hosting() { args.push("--host"); }
    if app.was_running.load(std::sync::atomic::Ordering::Relaxed) { args.push("--run"); }
    if std::env::args().any(|a| a == "--headless") { args.push("--headless"); }
    let start = |a: &[&str]| std::process::Command::new(&exe).args(a).spawn();
    let ok = match start(&args) {
        Ok(mut c) => {
            let mut ok = false;
            for _ in 0..60 {
                std::thread::sleep(Duration::from_millis(500));
                if app.dir.join("app.json").exists() { ok = true; break }
                if c.try_wait().is_ok_and(|s| s.is_some()) { break }
            }
            if !ok { let _ = c.kill(); let _ = c.wait(); }
            ok
        }
        Err(_) => false,
    };
    if !ok {
        // nova verze tu nejede: vratit starou a dal ji nenabizet
        let _ = std::fs::write(app.dir.join("update/bad.txt"), &r.version);
        let _ = std::fs::remove_file(&exe);
        std::fs::rename(&old, &exe)?;
        start(&args)?;
    }
    Ok(())
}
pub fn json(app: &App) -> Value { let r = app.update.lock().unwrap(); if r.version.is_empty() { json!("") } else { json!(r.version) } }
