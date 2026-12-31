//! Rychla zaloha, kdyz se dve PC nespoji naprimo (mobilni internet, prisny router).
//! Verejne relay pusti jen par desitek kB/s, proto si hostitel spusti vlastni a vystavi ho
//! pres bezplatny Cloudflare Quick Tunnel. Data jsou porad sifrovana mezi obema PC.
use crate::{host, meet, tunnel, App};
use anyhow::{anyhow, bail, Context, Result};
use iroh::{endpoint::presets, Endpoint, RelayMode, RelayUrl, SecretKey};
use iroh_relay::server::{RelayConfig, Server, ServerConfig};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::io::{AsyncBufReadExt, BufReader};

// Adresa je nahodna a zapsana jen tam, kde ji najde ten, kdo zna kod.
struct Live { url: String, child: tokio::process::Child, _relay: Server, _ep: Endpoint }
#[derive(Default)]
pub struct Turbo { live: tokio::sync::Mutex<Option<Live>>, ready: AtomicBool, quit: tokio::sync::Notify }

/// Drzi zalozni cestu zapnutou celou dobu hostovani a hlasi, kde hostitele najit.
pub async fn run(app: Arc<App>) {
    if std::env::var("AXIS_NO_RELAY").is_ok() { return }
    let me = app.key.public();
    let (mut said, mut said_at, mut check, mut bad, mut wait) = (meet::Place::default(), Instant::now(), Instant::now(), 0, 0u64);
    loop {
        tokio::time::sleep(Duration::from_secs(2 + wait)).await;
        if !app.hosting() { continue }
        let ips = app.endpoint.get().map(|e| e.addr().ip_addrs().copied().collect::<Vec<_>>()).unwrap_or_default();
        let now = meet::Place { relay: app.turbo.url().await.unwrap_or_default(), ips };
        if now != said || said_at.elapsed() > Duration::from_secs(300) {
            let ok = meet::publish(&me, &now).await.is_ok();
            app.turbo.ready.store(ok && !now.relay.is_empty(), Ordering::Relaxed);
            if ok { said = now.clone(); said_at = Instant::now(); }
        }
        if now.relay.is_empty() {
            wait = if app.turbo.url_for(&app).await.is_ok() { 0 } else { (wait + 5).min(30) };
            check = Instant::now(); bad = 0;
        } else if check.elapsed() > Duration::from_secs(45) {
            // po uspani PC program bezi dal, ale adresa uz nemusi platit
            check = Instant::now();
            let up = async { reqwest::Client::builder().timeout(Duration::from_secs(10)).build()?.get(format!("{}/ping", now.relay)).send().await?.error_for_status() }.await.is_ok();
            bad = if up { 0 } else { bad + 1 };
            if bad >= 3 { app.turbo.drop_live().await; bad = 0; }
        }
    }
}

fn preset(key: SecretKey, url: RelayUrl) -> iroh::endpoint::Builder {
    crate::net::setup(Endpoint::builder(presets::N0)).secret_key(key).relay_mode(RelayMode::custom([url])).clear_address_lookup().clear_ip_transports()
}
/// spojeni ze strany kamarada
pub async fn endpoint(key: SecretKey, url: &str) -> Result<Endpoint> { Ok(preset(key, url.parse()?).bind().await?) }

impl Turbo {
    pub fn ready(&self) -> bool { self.ready.load(Ordering::Relaxed) }
    /// adresa zalozni cesty, kdyz zrovna bezi
    async fn url(&self) -> Option<String> {
        let mut g = self.live.lock().await;
        let l = g.as_mut()?;
        if matches!(l.child.try_wait(), Ok(None)) { return Some(l.url.clone()) }
        *g = None;
        None
    }
    pub async fn url_for(&self, app: &Arc<App>) -> Result<String> {
        if let Some(u) = self.url().await { return Ok(u) }
        let mut g = self.live.lock().await;
        if let Some(l) = &*g { return Ok(l.url.clone()) }
        // zavreni appky nesmi cekat, az se cesta dostavi
        let l = tokio::select! { l = open(app) => l?, _ = self.quit.notified() => bail!("zavírá se") };
        let url = l.url.clone();
        *g = Some(l);
        Ok(url)
    }
    pub async fn stop(&self) { self.quit.notify_one(); self.drop_live().await; }
    async fn drop_live(&self) { self.ready.store(false, Ordering::Relaxed); if let Some(mut l) = self.live.lock().await.take() { let _ = l.child.kill().await; } }
}

async fn open(app: &Arc<App>) -> Result<Live> {
    let exe = app.dir.join(if cfg!(windows) { "cloudflared.exe" } else { "cloudflared" });
    if !exe.exists() {
        let name = if cfg!(windows) { "cloudflared-windows-amd64.exe" } else { "cloudflared-linux-amd64" };
        let b = reqwest::get(format!("https://github.com/cloudflare/cloudflared/releases/latest/download/{name}")).await?.error_for_status()?.bytes().await?;
        let tmp = exe.with_extension("part");
        std::fs::write(&tmp, &b)?;
        #[cfg(unix)]
        std::fs::set_permissions(&tmp, std::os::unix::fs::PermissionsExt::from_mode(0o755))?;
        std::fs::rename(tmp, &exe)?;
    }
    let key = app.key.clone();
    let rc = RelayConfig::new(([127, 0, 0, 1], 0));
    let mut sc = ServerConfig::default();
    sc.relay = Some(rc);
    let relay = Server::spawn(sc).await.map_err(|e| anyhow!("{e}"))?;
    let port = relay.http_addr().ok_or_else(|| anyhow!("relay"))?.port();

    let mut child = host::command(&exe).args(["tunnel", "--no-autoupdate", "--url", &format!("http://127.0.0.1:{port}")])
        .stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::piped()).kill_on_drop(true).spawn().context("cloudflared")?;
    crate::win::guard(&child);
    let mut lines = BufReader::new(child.stderr.take().unwrap()).lines();
    let re = regex::Regex::new(r"https://[a-z0-9]+(?:-[a-z0-9]+)+\.trycloudflare\.com").unwrap();
    let mut url = String::new();
    let mut up = false;
    tokio::time::timeout(Duration::from_secs(40), async {
        while let Ok(Some(l)) = lines.next_line().await {
            if let Some(m) = re.find(&l) { url = m.as_str().into(); }
            up |= l.contains("Registered tunnel connection");
            if up && !url.is_empty() { break }
        }
    }).await.ok();
    if url.is_empty() || !up { bail!("Cloudflare tunel nenaběhl") }
    // Nova adresa se v DNS objevi az za par vterin. Kdo se zepta driv, tomu si jeho sit "neexistuje"
    // zapamatuje na minutu, proto se pocka tady a teprve pak se adresa posle dal.
    let dns = reqwest::Client::builder().timeout(Duration::from_secs(4)).build()?;
    for _ in 0..25 {
        tokio::time::sleep(Duration::from_millis(1000)).await;
        let q = dns.get("https://cloudflare-dns.com/dns-query").query(&[("name", url.trim_start_matches("https://")), ("type", "A")]).header("accept", "application/dns-json");
        if let Ok(r) = q.send().await { if r.json::<serde_json::Value>().await.is_ok_and(|v| v["Answer"].as_array().is_some_and(|a| !a.is_empty())) { break } }
    }
    // vystup se musi cist dal, jinak se program zasekne
    tokio::spawn(async move { while let Ok(Some(_)) = lines.next_line().await {} });

    let ep = preset(key, format!("http://127.0.0.1:{port}").parse()?).alpns(vec![tunnel::ALPN.to_vec()]).bind().await?;
    tokio::time::timeout(Duration::from_secs(10), ep.online()).await.context("záložní cesta")?;
    tunnel::accept(app.clone(), ep.clone());
    Ok(Live { url, child, _relay: relay, _ep: ep })
}
