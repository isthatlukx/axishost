//! Primy sifrovany tunel mezi dvema PC (iroh). Zadne ucty, zadne nastavovani routeru.
//! Jeden proud = jedno TCP spojeni (prvni byte: P = panel, G = hra). UDP hry jde datagramy.
use crate::App;
use anyhow::{anyhow, bail, Result};
use bytes::{BufMut, Bytes, BytesMut};
use iroh::{endpoint::presets, endpoint::Connection, Endpoint, EndpointAddr, PublicKey, RelayMode, SecretKey, TransportAddr};
use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tokio::net::{TcpListener, TcpSocket, TcpStream, UdpSocket};

pub const ALPN: &[u8] = b"axis-host/1";
pub const GAME_PORT: u16 = 30120;

pub fn code_of(id: &PublicKey) -> String { format!("AXIS-{}", id.to_z32()) }
pub fn parse_code(code: &str) -> Result<PublicKey> {
    let c: String = code.chars().filter(|c| !c.is_whitespace()).collect::<String>().to_lowercase();
    let c = c.strip_prefix("axis-").unwrap_or(&c);
    PublicKey::from_z32(c).map_err(|_| anyhow!("Tenhle kód není správně. Zkopíruj ho celý."))
}
/// Kazdy hostitel / host dostane vlastni adresu 127.x.x.x, at se nemichaji cookies ani hraci.
fn loop_ip(id: &PublicKey, net: u8) -> Ipv4Addr {
    let b = id.as_bytes();
    Ipv4Addr::new(127, net, b[0], b[1].max(1).min(254))
}

pub async fn start(app: Arc<App>, key: SecretKey) -> Result<Endpoint> {
    let mut b = crate::net::setup(Endpoint::builder(presets::N0)).secret_key(key).alpns(vec![ALPN.to_vec()]);
    if std::env::var("AXIS_NO_RELAY").is_ok() { b = b.relay_mode(RelayMode::Disabled).clear_address_lookup(); }
    if let Ok(a) = std::env::var("AXIS_BIND") { b = b.bind_addr(a.parse::<SocketAddr>()?)?; }
    let ep = b.bind().await?;
    accept(app, ep.clone());
    Ok(ep)
}
pub fn accept(app: Arc<App>, ep: Endpoint) {
    tokio::spawn(async move {
        while let Some(inc) = ep.accept().await {
            let app = app.clone();
            tokio::spawn(async move {
                let Ok(conn) = inc.await else { return };
                // cizi PC sem smi, jen kdyz se tu hostuje
                if !app.hosting() { conn.close(1u32.into(), b"off"); return }
                serve(app, conn).await;
            });
        }
    });
}

async fn serve(app: Arc<App>, conn: Connection) {
    let id = conn.remote_id();
    let from = loop_ip(&id, 77);
    let udp = tokio::spawn(serve_udp(conn.clone(), from));
    while let Ok((send, mut recv)) = conn.accept_bi().await {
        let (app, c2) = (app.clone(), conn.clone());
        tokio::spawn(async move {
            let mut kind = [0u8; 1];
            if recv.read_exact(&mut kind).await.is_err() { return }
            let io = tokio::io::join(recv, send);
            match kind[0] {
                b'P' => crate::web::serve_io(app, io, crate::web::Peer::Remote(id.to_z32()), crate::web::Link(Some(c2))).await,
                b'G' => {
                    let mut io = io;
                    if let Ok(mut t) = dial_game(from).await { let _ = tokio::io::copy_bidirectional(&mut io, &mut t).await; }
                }
                // "nejdeme naprimo, dej mi rychlejsi cestu"
                b'R' => {
                    let mut io = io;
                    if let Ok(u) = app.turbo.url_for(&app).await { let _ = tokio::io::AsyncWriteExt::write_all(&mut io, u.as_bytes()).await; }
                    let _ = tokio::io::AsyncWriteExt::shutdown(&mut io).await;
                }
                _ => {}
            }
        });
    }
    udp.abort();
}
async fn dial_game(from: Ipv4Addr) -> Result<TcpStream> {
    let s = TcpSocket::new_v4()?;
    s.bind(SocketAddr::new(IpAddr::V4(from), 0))?;
    let t = s.connect(SocketAddr::from(([127, 0, 0, 1], GAME_PORT))).await?;
    let _ = t.set_nodelay(true);
    Ok(t)
}

// ---- UDP: [tok u16][cislo paketu u16][cast u8][casti u8] data
fn send_udp(conn: &Connection, flow: u16, pkt: u16, data: &[u8]) {
    let max = conn.max_datagram_size().unwrap_or(1100).saturating_sub(6).max(200);
    let n = data.len().div_ceil(max).max(1);
    if n > 255 { return }
    for i in 0..n {
        let part = &data[i * max..data.len().min((i + 1) * max)];
        let mut b = BytesMut::with_capacity(part.len() + 6);
        b.put_u16(flow); b.put_u16(pkt); b.put_u8(i as u8); b.put_u8(n as u8); b.put_slice(part);
        let _ = conn.send_datagram(b.freeze());
    }
}
#[derive(Default)]
struct Joiner { parts: HashMap<(u16, u16), (Instant, Vec<Option<Bytes>>)> }
impl Joiner {
    fn add(&mut self, d: Bytes) -> Option<(u16, Bytes)> {
        if d.len() < 6 { return None }
        let (flow, pkt) = (u16::from_be_bytes([d[0], d[1]]), u16::from_be_bytes([d[2], d[3]]));
        let (i, n) = (d[4] as usize, d[5] as usize);
        if n == 0 || i >= n { return None }
        let body = d.slice(6..);
        if n == 1 { return Some((flow, body)) }
        if self.parts.len() > 256 { self.parts.retain(|_, v| v.0.elapsed() < Duration::from_secs(1)); }
        if self.parts.len() > 2048 { self.parts.clear(); }
        let e = self.parts.entry((flow, pkt)).or_insert_with(|| (Instant::now(), vec![None; n]));
        if e.1.len() != n || e.0.elapsed() > Duration::from_secs(2) { *e = (Instant::now(), vec![None; n]); }
        e.1[i] = Some(body);
        if e.1.iter().any(|p| p.is_none()) { return None }
        let (_, v) = self.parts.remove(&(flow, pkt))?;
        let mut out = BytesMut::new();
        for p in v.into_iter().flatten() { out.extend_from_slice(&p); }
        Some((flow, out.freeze()))
    }
}
async fn serve_udp(conn: Connection, from: Ipv4Addr) {
    let mut join = Joiner::default();
    let flows: Arc<Mutex<HashMap<u16, Arc<UdpSocket>>>> = Default::default();
    while let Ok(d) = conn.read_datagram().await {
        let Some((flow, data)) = join.add(d) else { continue };
        let known = flows.lock().unwrap().get(&flow).cloned();
        let sock = match known {
            Some(s) => s,
            None => {
                if flows.lock().unwrap().len() >= 32 { continue }
                let Ok(s) = UdpSocket::bind((from, 0)).await else { continue };
                if s.connect(("127.0.0.1", GAME_PORT)).await.is_err() { continue }
                let s = Arc::new(s);
                flows.lock().unwrap().insert(flow, s.clone());
                let (c, f, r) = (conn.clone(), flows.clone(), s.clone());
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 65536];
                    let mut pkt = 0u16;
                    let mut quiet = Instant::now();
                    loop {
                        tokio::select! {
                            r = tokio::time::timeout(Duration::from_secs(5), r.recv(&mut buf)) => match r {
                                Ok(Ok(n)) => { quiet = Instant::now(); send_udp(&c, flow, pkt, &buf[..n]); pkt = pkt.wrapping_add(1); }
                                // server zrovna nebezi (Windows vraci chybu hned)
                                Ok(Err(_)) => tokio::time::sleep(Duration::from_millis(50)).await,
                                Err(_) => {}
                            },
                            _ = c.closed() => break,
                        }
                        if quiet.elapsed() > Duration::from_secs(90) { break }
                    }
                    f.lock().unwrap().remove(&flow);
                });
                s
            }
        };
        let _ = sock.send(&data).await;
    }
}

// ---- strana, ktera se pripojuje ----
pub struct Client {
    ep: Endpoint,
    fast: tokio::sync::Mutex<Option<Endpoint>>,
    pub id: PublicKey,
    conn: tokio::sync::Mutex<Option<Connection>>,
    game: Arc<UdpSocket>,
    peers: Mutex<Peers>,
    pub url: String,
    pub game_port: u16,
    tasks: Mutex<Vec<tokio::task::JoinHandle<()>>>,
}
pub fn direct(c: &Connection) -> bool { c.paths().iter().any(|p| p.is_selected() && p.is_ip()) }
#[derive(Default)]
struct Peers { by_addr: HashMap<SocketAddr, (u16, u16)>, by_flow: HashMap<u16, SocketAddr>, next: u16 }

impl Client {
    pub async fn connect(ep: Endpoint, id: PublicKey) -> Result<Arc<Client>> {
        if id == ep.id() { bail!("To je tvůj vlastní kód. Zadej kód od kámoše.") }
        let web = match TcpListener::bind((loop_ip(&id, 66), 47121)).await { Ok(l) => l, Err(_) => TcpListener::bind((loop_ip(&id, 66), 0)).await? };
        let mut game = None;
        for p in 30130..30190u16 {
            if let (Ok(t), Ok(u)) = (TcpListener::bind(("127.0.0.1", p)).await, UdpSocket::bind(("127.0.0.1", p)).await) { game = Some((p, t, u)); break }
        }
        let (port, gt, gu) = game.ok_or_else(|| anyhow!("Není volný port pro hru"))?;
        let c = Arc::new(Client {
            ep, id, fast: Default::default(), conn: Default::default(), game: Arc::new(gu), peers: Default::default(),
            url: format!("http://{}/", web.local_addr()?), game_port: port, tasks: Default::default(),
        });
        c.get().await?;
        let mut t = vec![tokio::spawn(c.clone().pump(web, b'P')), tokio::spawn(c.clone().pump(gt, b'G')), tokio::spawn(c.clone().udp_out())];
        c.tasks.lock().unwrap().append(&mut t);
        Ok(c)
    }
    pub async fn close(&self) {
        for t in self.tasks.lock().unwrap().drain(..) { t.abort(); }
        if let Some(c) = self.conn.lock().await.take() { c.close(0u32.into(), b"bye"); }
        if let Some(e) = self.fast.lock().await.take() { e.close().await; }
    }
    /// "primo" = nejkratsi cestou mezi PC, "zaloha" = rychla zaloha pres hostitele, "relay" = pomala verejna zaloha
    pub async fn how(&self) -> &'static str {
        match &*self.conn.lock().await {
            Some(c) if c.close_reason().is_none() => if direct(c) { "primo" } else if self.fast.lock().await.is_some() { "zaloha" } else { "relay" },
            _ => "odpojeno",
        }
    }
    async fn get(self: &Arc<Self>) -> Result<Connection> {
        let mut g = self.conn.lock().await;
        if let Some(c) = &*g { if c.close_reason().is_none() { return Ok(c.clone()) } }
        if let Some(e) = self.fast.lock().await.take() { e.close().await; }
        let c = match self.dial().await? {
            (c, Some(e)) => { *self.fast.lock().await = Some(e); c }
            (c, None) => self.faster(c).await,
        };
        *g = Some(c.clone());
        let (me, rc) = (Arc::downgrade(self), c.clone());
        tokio::spawn(async move {
            let mut join = Joiner::default();
            while let Ok(d) = rc.read_datagram().await {
                let Some(me) = me.upgrade() else { return };
                if let Some((flow, data)) = join.add(d) {
                    let to = me.peers.lock().unwrap().by_flow.get(&flow).copied();
                    if let Some(to) = to { let _ = me.game.send_to(&data, to).await; }
                }
            }
        });
        Ok(c)
    }
    /// Zkousi to vic cestami naraz: podle zverejnene adresy i pres vsechny spojovaci servery.
    async fn dial(&self) -> Result<(Connection, Option<Endpoint>)> {
        if let Ok(a) = std::env::var("AXIS_TEST_ADDR") {
            return Ok((tokio::time::timeout(Duration::from_secs(20), self.ep.connect(EndpointAddr::from_parts(self.id, [TransportAddr::Ip(a.parse()?)]), ALPN)).await.map_err(|_| anyhow!("Hostitel neodpovídá"))??, None));
        }
        let (mut a, mut b) = (std::pin::pin!(self.dial_public()), std::pin::pin!(self.dial_backup()));
        tokio::select! {
            r = &mut a => match r { Ok(c) => Ok((c, None)), Err(e) => b.await.map_err(|b| anyhow!("{b:#} · {e:#}")) },
            // verejna cesta umi prejit na prime spojeni, tak ji dat jeste chvilku
            r = &mut b => match r {
                Ok((c, None)) => Ok((c, None)),
                Ok(x) => match tokio::time::timeout(Duration::from_secs(4), &mut a).await { Ok(Ok(c)) => { if let Some(e) = x.1 { e.close().await; } Ok((c, None)) } _ => Ok(x) },
                Err(e) => a.await.map(|c| (c, None)).map_err(|a| anyhow!("{e:#} · {a:#}")),
            },
        }
    }
    /// Podle toho, co o sobe hostitel zapsal: rovnou na jeho adresu, nebo pres jeho zalozni cestu.
    async fn dial_backup(&self) -> Result<(Connection, Option<Endpoint>)> {
        let t0 = Instant::now();
        let mut fast: Option<(String, Endpoint)> = None;
        let mut last;
        loop {
            match crate::meet::find(&self.id).await {
                Ok(Some(p)) => {
                    last = "hostitel neodpovídá".to_string();
                    if !p.relay.is_empty() && fast.as_ref().is_none_or(|f| f.0 != p.relay) {
                        match crate::turbo::endpoint(self.ep.secret_key().clone(), &p.relay).await { Ok(e) => fast = Some((p.relay.clone(), e)), Err(e) => last = format!("{e:#}") }
                    }
                    let direct = async {
                        if p.ips.is_empty() { return std::future::pending().await }
                        match self.ep.connect(EndpointAddr::from_parts(self.id, p.ips.iter().map(|a| TransportAddr::Ip(*a))), ALPN).await { Ok(c) => c, Err(_) => std::future::pending().await }
                    };
                    let relay = async {
                        // prime spojeni ma prednost
                        tokio::time::sleep(Duration::from_millis(700)).await;
                        let Some((u, e)) = &fast else { return std::future::pending().await };
                        let Ok(u) = u.parse() else { return std::future::pending().await };
                        match e.connect(EndpointAddr::from_parts(self.id, [TransportAddr::Relay(u)]), ALPN).await { Ok(c) => c, Err(_) => std::future::pending().await }
                    };
                    let got = tokio::time::timeout(Duration::from_secs(10), async { tokio::select! { c = direct => (c, false), c = relay => (c, true) } }).await;
                    match got { Ok((c, true)) => return Ok((c, fast.take().map(|f| f.1))), Ok((c, false)) => { if let Some(f) = fast { f.1.close().await; } return Ok((c, None)) } Err(_) => {} }
                }
                Ok(None) => last = "tenhle kód teď nikdo nehostuje".to_string(),
                Err(e) => last = format!("nejde internet: {e:#}"),
            }
            if t0.elapsed() > Duration::from_secs(45) { break }
            tokio::time::sleep(Duration::from_secs(3)).await;
        }
        if let Some(f) = fast { f.1.close().await; }
        bail!("{last}")
    }
    async fn dial_public(&self) -> Result<Connection> {
        let relays: Vec<_> = iroh::defaults::prod::default_relay_map().urls::<Vec<_>>().into_iter().map(TransportAddr::Relay).collect();
        let mut last = String::new();
        for _ in 0..3 {
            let ways = [EndpointAddr::new(self.id), EndpointAddr::from_parts(self.id, relays.clone())].map(|a| Box::pin(async {
                match tokio::time::timeout(Duration::from_secs(14), self.ep.connect(a, ALPN)).await { Ok(Ok(c)) => Ok(c), Ok(Err(e)) => Err(format!("{e:#}")), Err(_) => Err("bez odpovědi".to_string()) }
            }));
            match futures_util::future::select_ok(ways).await { Ok((c, _)) => return Ok(c), Err(e) => last = e }
            tokio::time::sleep(Duration::from_secs(1)).await;
        }
        bail!("{last}")
    }
    /// Par vterin zkousi prime spojeni. Kdyz nevyjde, vezme rychlou zalohu od hostitele.
    async fn faster(&self, c: Connection) -> Connection {
        if let Some(e) = self.fast.lock().await.take() { e.close().await; }
        if std::env::var("AXIS_NO_RELAY").is_ok() { return c }
        let test = std::env::var("AXIS_TEST_BACKUP").is_ok(); // jen pro zkousku zalohy
        for _ in 0..25 { if direct(&c) && !test { return c } tokio::time::sleep(Duration::from_millis(200)).await; }
        let go = async {
            let (mut s, mut r) = c.open_bi().await?;
            s.write_all(b"R").await?;
            let url = String::from_utf8(r.read_to_end(300).await?)?;
            if !url.starts_with("https://") { bail!("bez zalohy") }
            let e = crate::turbo::endpoint(self.ep.secret_key().clone(), &url).await?;
            // nova adresa se po svete objevi az za chvilku
            for _ in 0..12 {
                let to = EndpointAddr::from_parts(self.id, [TransportAddr::Relay(url.parse()?)]);
                if let Ok(Ok(n)) = tokio::time::timeout(Duration::from_secs(5), e.connect(to, ALPN)).await { return anyhow::Ok((e, n)) }
                if direct(&c) && !test { bail!("uz jede naprimo") }
                tokio::time::sleep(Duration::from_secs(1)).await;
            }
            bail!("zaloha neodpovida")
        };
        match tokio::time::timeout(Duration::from_secs(100), go).await {
            Ok(Ok((e, n))) => { *self.fast.lock().await = Some(e); n }
            _ => c,
        }
    }
    async fn pump(self: Arc<Self>, l: TcpListener, kind: u8) {
        loop {
            let Ok((mut tcp, _)) = l.accept().await else { tokio::time::sleep(Duration::from_millis(100)).await; continue };
            let me = self.clone();
            tokio::spawn(async move {
                let _ = tcp.set_nodelay(true);
                let Ok(c) = me.get().await else { return };
                let Ok((mut send, recv)) = c.open_bi().await else { return };
                if send.write_all(&[kind]).await.is_err() { return }
                let mut io = tokio::io::join(recv, send);
                let _ = tokio::io::copy_bidirectional_with_sizes(&mut tcp, &mut io, 65536, 65536).await;
            });
        }
    }
    async fn udp_out(self: Arc<Self>) {
        let mut buf = vec![0u8; 65536];
        loop {
            // Windows tu hlasi chybu, kdyz se hra zavre - neni to konec
            let Ok((n, from)) = self.game.recv_from(&mut buf).await else { tokio::time::sleep(Duration::from_millis(5)).await; continue };
            let (flow, pkt) = {
                let mut p = self.peers.lock().unwrap();
                match p.by_addr.get_mut(&from) {
                    Some(x) => { x.1 = x.1.wrapping_add(1); *x }
                    None => {
                        if p.by_addr.len() > 200 { p.by_addr.clear(); p.by_flow.clear(); }
                        p.next = p.next.wrapping_add(1);
                        let f = p.next;
                        p.by_addr.insert(from, (f, 0)); p.by_flow.insert(f, from);
                        (f, 0)
                    }
                }
            };
            if let Ok(c) = self.get().await { send_udp(&c, flow, pkt, &buf[..n]); }
        }
    }
}
