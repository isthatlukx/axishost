//! Rychla zaloha, kdyz se dve PC nespoji naprimo (mobilni internet, prisny router).
//! Verejne relay pusti jen par desitek kB/s, proto si hostitel spusti vlastni a vystavi ho
//! pres bezplatny Cloudflare Quick Tunnel. Data jsou porad sifrovana mezi obema PC.
use crate::{host, tunnel, App};
use anyhow::{anyhow, bail, Context, Result};
use iroh::{endpoint::presets, Endpoint, PublicKey, RelayMode, RelayUrl, SecretKey};
use iroh_relay::server::{Access, AccessControl, ClientRequest, RelayConfig, Server, ServerConfig};
use std::collections::HashSet;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, BufReader};

/// pres relay smi jen hostitel a ten, kdo zna jeho kod - neni to verejna sluzba
#[derive(Debug, Clone, Default)]
struct Guests(Arc<Mutex<HashSet<PublicKey>>>);
impl AccessControl for Guests {
    async fn on_connect(&self, r: &ClientRequest) -> Access {
        if self.0.lock().unwrap().contains(&r.endpoint_id()) { Access::Allow } else { Access::Deny { reason: None } }
    }
}
struct Live { url: String, child: tokio::process::Child, guests: Guests, _relay: Server, _ep: Endpoint }
#[derive(Default)]
pub struct Turbo(tokio::sync::Mutex<Option<Live>>);

fn preset(key: SecretKey, url: RelayUrl) -> iroh::endpoint::Builder {
    crate::net::setup(Endpoint::builder(presets::N0)).secret_key(key).relay_mode(RelayMode::custom([url])).clear_address_lookup().clear_ip_transports()
}
/// spojeni ze strany kamarada
pub async fn endpoint(key: SecretKey, url: &str) -> Result<Endpoint> { Ok(preset(key, url.parse()?).bind().await?) }

impl Turbo {
    pub async fn url_for(&self, app: &Arc<App>, guest: PublicKey) -> Result<String> {
        let mut g = self.0.lock().await;
        if let Some(l) = g.as_mut() {
            if l.child.try_wait()?.is_none() { l.guests.0.lock().unwrap().insert(guest); return Ok(l.url.clone()) }
            *g = None;
        }
        let l = open(app).await?;
        l.guests.0.lock().unwrap().insert(guest);
        let url = l.url.clone();
        *g = Some(l);
        Ok(url)
    }
    pub async fn stop(&self) { if let Some(mut l) = self.0.lock().await.take() { let _ = l.child.kill().await; } }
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
    let guests = Guests::default();
    guests.0.lock().unwrap().insert(key.public());
    let mut rc = RelayConfig::new(([127, 0, 0, 1], 0));
    rc.access = Arc::new(guests.clone());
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
    Ok(Live { url, child, guests, _relay: relay, _ep: ep })
}
