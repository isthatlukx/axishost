//! Hraci bez Axis Hostu: kdyz hostitel server otevre (whitelist / vsem), poprosime router o port 30120.
//! V DEV TIME se nic neotvira. Kdyz to router nedovoli, hraje se pres kod z appky.
use crate::host::{s, Host};
use crate::tunnel::GAME_PORT;
use igd_next::{aio::tokio::{search_gateway, Tokio}, aio::Gateway, PortMappingProtocol as P, SearchOptions};
use std::net::{IpAddr, SocketAddr};
use std::sync::Arc;
use std::time::{Duration, Instant};

async fn open() -> anyhow::Result<(Gateway<Tokio>, IpAddr)> {
    let mut o = SearchOptions::default();
    o.timeout = Some(Duration::from_secs(5));
    let g = search_gateway(o).await?;
    let sock = std::net::UdpSocket::bind("0.0.0.0:0")?;
    sock.connect(g.addr)?;
    let me = SocketAddr::new(sock.local_addr()?.ip(), GAME_PORT);
    let ip = g.get_external_ip().await?;
    if let IpAddr::V4(v) = ip { let o = v.octets(); if v.is_private() || v.is_loopback() || v.is_unspecified() || (o[0] == 100 && (64..128).contains(&o[1])) { anyhow::bail!("poskytovatel nedava verejnou IP") } }
    for p in [P::TCP, P::UDP] {
        if g.add_port(p, GAME_PORT, me, 3600, "Axis Host").await.is_err() { g.add_port(p, GAME_PORT, me, 0, "Axis Host").await?; }
    }
    Ok((g, ip))
}
pub async fn close(g: &Gateway<Tokio>) { for p in [P::TCP, P::UDP] { let _ = g.remove_port(p, GAME_PORT).await; } }

pub async fn run(h: Arc<Host>) {
    if std::env::var("AXIS_NO_UPNP").is_ok() { return }
    let mut have: Option<(Gateway<Tokio>, Instant)> = None;
    let mut wait = Instant::now();
    loop {
        tokio::time::sleep(Duration::from_secs(3)).await;
        let want = h.is_running() && s(&h.access()["mode"]) != "dev";
        if !want {
            if let Some((g, _)) = have.take() { close(&g).await; }
            h.st.lock().unwrap().public.clear();
            wait = Instant::now();
            continue;
        }
        if have.as_ref().is_some_and(|x| x.1.elapsed() < Duration::from_secs(1800)) || Instant::now() < wait { continue }
        match open().await {
            Ok((g, ip)) => { h.st.lock().unwrap().public = format!("{ip}:{GAME_PORT}"); have = Some((g, Instant::now())); }
            Err(_) => { h.st.lock().unwrap().public = "ne".into(); have = None; wait = Instant::now() + Duration::from_secs(300); }
        }
    }
}
