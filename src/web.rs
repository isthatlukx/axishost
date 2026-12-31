//! Stranky a API. Stejny server obsluhuje okno na tomhle PC i kamarada pres tunel,
//! rozdil je v `Peer`: ten urcuje sifrovane spojeni, ne nic, co by slo poslat v pozadavku.
use crate::{host::{random_hex, s, Request}, setup, tunnel, App};
use anyhow::{anyhow, bail, Result};
use axum::{body::Body, extract::{Path as P, Query, Request as Req, State}, http::{header, HeaderMap, StatusCode}, middleware::{from_fn_with_state, Next}, response::{IntoResponse, Response}, routing::{get, post}, Extension, Router};
use futures_util::StreamExt;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::Arc;
use std::time::Instant;
use tokio::io::AsyncWriteExt;

#[derive(Clone, PartialEq)]
pub enum Peer { Local, Remote(String) }
/// jak je kamos pripojeny (jen pro ukazatel v panelu)
#[derive(Clone)]
pub struct Link(pub Option<iroh::endpoint::Connection>);
type A = State<Arc<App>>;
type Q = Query<HashMap<String, String>>;

struct Fail(StatusCode, String);
impl<E: Into<anyhow::Error>> From<E> for Fail { fn from(e: E) -> Self { Fail(StatusCode::BAD_REQUEST, format!("Chyba: {:#}", e.into())) } }
impl IntoResponse for Fail { fn into_response(self) -> Response { (self.0, axum::Json(json!({ "msg": self.1 }))).into_response() } }
type R = std::result::Result<Response, Fail>;
fn ok(v: Value) -> R { Ok(axum::Json(v).into_response()) }
fn msg(m: impl Into<String>) -> R { ok(json!({ "msg": m.into() })) }

fn page(app: &App, html: &str) -> Response {
    ([(header::CONTENT_TYPE, "text/html; charset=utf-8")], html.replace("__TOKEN__", &app.token).replace("__VERSION__", env!("CARGO_PKG_VERSION"))).into_response()
}
fn png(b: &'static [u8]) -> Response { ([(header::CONTENT_TYPE, "image/png")], b).into_response() }

pub fn router(app: Arc<App>) -> Router {
    let api = Router::new()
        .route("/api/state", get(state)).route("/api/errors", get(|State(a): A| async move { ok(a.host.errors()) }).post(|State(a): A| async move { a.host.clear_errors(); msg("Chyby vymazány") }))
        .route("/api/f8", get(|State(a): A| async move { ok(a.host.f8()) }).post(|State(a): A| async move { a.host.clear_f8(); msg("F8 vymazáno") }))
        .route("/api/resources", get(|State(a): A| async move { ok(tokio::task::spawn_blocking(move || a.host.list_json()).await?) }))
        .route("/api/auto", post(auto)).route("/api/power", post(power)).route("/api/res", post(res)).route("/api/cmd", post(cmd))
        .route("/api/cfg", get(|State(a): A| async move { ok(json!({ "text": a.host.read_cfg()? })) }).post(|State(a): A, B(b): B| async move { msg(a.host.save_cfg(s(&b["text"]))?) }))
        .route("/api/files", get(|State(a): A, Query(q): Q| async move { ok(a.host.dir_list(arg(&q, "p"))?) }))
        .route("/api/file", get(file_get).post(|State(a): A, B(b): B| async move { a.host.save_file(s(&b["p"]), s(&b["text"]))?; msg("Uloženo") }))
        .route("/api/raw", get(raw)).route("/api/upload", post(upload)).route("/api/fs", post(|State(a): A, B(b): B| async move { msg(a.host.fs_action(&b)?) }))
        .route("/api/db", get(|State(a): A| async move { ok(a.host.tables().await?) })).route("/api/db/table", get(|State(a): A, Query(q): Q| async move { ok(a.host.table(arg(&q, "t"), arg(&q, "page").parse().unwrap_or(0)).await?) }))
        .route("/api/db/backup", post(|State(a): A| async move { msg(a.host.backup().await?) })).route("/api/db/row", post(|State(a): A, B(b): B| async move { msg(a.host.row(&b).await?) })).route("/api/db/import", post(db_import))
        .route("/api/db/export", get(|State(a): A| async move { send_file(a.host.export().await?).await }))
        .route("/api/db/cell", post(|State(a): A, B(b): B| async move { a.host.set_cell(&b).await?; msg("Uloženo") })).route("/api/db/sql", post(|State(a): A, B(b): B| async move { ok(a.host.sql(s(&b["sql"])).await?) }))
        .route("/api/access", get(access).post(|State(a): A, B(b): B| async move { msg(a.host.save_access(&b)?) }))
        .route("/api/join", post(|State(a): A, B(b): B| async move { msg(a.host.answer_join(s(&b["id"]), match s(&b["role"]) { "admin" => "admin", "allow" => "allow", _ => "no" })?) }))
        .route("/api/open", post(open_dir)).route("/api/requests", post(requests)).route("/api/devices/delete", post(device_delete))
        .layer(from_fn_with_state(app.clone(), need_panel));
    let hub = Router::new()
        .route("/hub/state", get(hub_state)).route("/hub/host", post(hub_host)).route("/hub/install", post(hub_install)).route("/hub/key", post(hub_key)).route("/hub/clip", post(hub_clip))
        .route("/hub/connect", post(hub_connect)).route("/hub/forget", post(hub_forget)).route("/hub/open", post(hub_open))
        .route("/hub/update", post(|State(a): A| async move { if a.update.lock().unwrap().version.is_empty() { return bail_msg("Žádná novější verze") } a.event("update"); msg("Aktualizuju") }))
        .route("/hub/focus", post(|State(a): A| async move { a.event("focus"); msg("ok") })).route("/hub/quit", post(|State(a): A| async move { a.event("quit"); msg("Zavírám") }))
        .layer(from_fn_with_state(app.clone(), need_local));
    Router::new()
        .route("/", get(root)).route("/panel", get(panel)).route("/auth/request", post(ask)).route("/auth/poll", post(poll)).route("/auth/name", get(|State(a): A| async move { ok(json!({ "name": a.host.access()["title"] })) }))
        .route("/{name}", get(|P(n): P<String>| async move { match n.as_str() { "logo.png" | "icon-192.png" => png(include_bytes!("../web/icon-192.png")), "icon-512.png" => png(include_bytes!("../web/icon-512.png")), _ => StatusCode::NOT_FOUND.into_response() } }))
        .merge(api).merge(hub).layer(axum::middleware::from_fn(guard)).with_state(app)
}
fn arg<'a>(q: &'a HashMap<String, String>, k: &str) -> &'a str { q.get(k).map(|v| v.as_str()).unwrap_or("") }

/// JSON telo (nejvys 5 MB)
struct B(Value);
impl<S: Send + Sync> axum::extract::FromRequest<S> for B {
    type Rejection = Fail;
    async fn from_request(r: Req, _: &S) -> std::result::Result<Self, Fail> {
        let b = axum::body::to_bytes(r.into_body(), 5 << 20).await.map_err(|_| Fail(StatusCode::PAYLOAD_TOO_LARGE, "Moc velký požadavek".into()))?;
        Ok(B(serde_json::from_slice(&b).unwrap_or(Value::Null)))
    }
}

/// Cizi web v prohlizeci (ani podvrzena domena) sem nesmi nic poslat.
async fn guard(r: Req, next: Next) -> Response {
    let get = |h: &HeaderMap, k| h.get(k).and_then(|v: &header::HeaderValue| v.to_str().ok()).unwrap_or("").to_string();
    let host = get(r.headers(), header::HOST);
    let origin = get(r.headers(), header::ORIGIN);
    let fine = host.parse::<std::net::SocketAddrV4>().is_ok_and(|a| a.ip().is_loopback()) && (origin.is_empty() || origin == format!("http://{host}"));
    if !fine { return StatusCode::FORBIDDEN.into_response() }
    let mut out = next.run(r).await;
    let h = out.headers_mut();
    h.insert(header::CACHE_CONTROL, "no-store".parse().unwrap());
    h.insert(header::X_FRAME_OPTIONS, "DENY".parse().unwrap());
    h.insert(header::X_CONTENT_TYPE_OPTIONS, "nosniff".parse().unwrap());
    out
}
fn has_token(app: &App, r: &Req) -> bool { r.headers().get("x-token").and_then(|v| v.to_str().ok()) == Some(&app.token) }
async fn need_panel(State(a): A, Extension(p): Extension<Peer>, r: Req, next: Next) -> Response {
    let may = a.hosting() && has_token(&a, &r) && match &p { Peer::Local => true, Peer::Remote(id) => a.host.allowed(id) };
    if may { next.run(r).await } else { (StatusCode::FORBIDDEN, axum::Json(json!({ "error": "token" }))).into_response() }
}
async fn need_local(State(a): A, Extension(p): Extension<Peer>, r: Req, next: Next) -> Response {
    if p == Peer::Local && has_token(&a, &r) { next.run(r).await } else { StatusCode::FORBIDDEN.into_response() }
}

async fn root(State(a): A, Extension(p): Extension<Peer>) -> Response {
    match p {
        Peer::Local => page(&a, include_str!("../web/home.html")),
        Peer::Remote(id) if a.host.allowed(&id) => page(&a, include_str!("../web/index.html")),
        Peer::Remote(_) => ([(header::CONTENT_TYPE, "text/html; charset=utf-8")], include_str!("../web/ask.html")).into_response(),
    }
}
async fn panel(State(a): A, Extension(p): Extension<Peer>) -> Response {
    if p == Peer::Local && a.hosting() { page(&a, include_str!("../web/index.html")) } else { axum::response::Redirect::to("/").into_response() }
}

// ---- panel ----
async fn state(State(a): A, Extension(p): Extension<Peer>, Extension(l): Extension<Link>, Query(q): Q) -> R {
    let mut v = a.host.state(arg(&q, "since").parse().unwrap_or(0), p == Peer::Local);
    if p == Peer::Local { v["update"] = crate::update::json(&a); v["net"] = json!(a.net()); }
    if let Some(c) = &l.0 { v["link"] = json!(if tunnel::direct(c) { "primo" } else { "zaloha" }); }
    ok(v)
}
async fn auto(State(a): A, B(b): B) -> R { let on = b["on"] == true; a.host.set_auto(on); msg(if on { "Skripty se po uložení samy restartují" } else { "Automatický restart vypnutý" }) }
async fn power(State(a): A, Extension(p): Extension<Peer>, B(b): B) -> R {
    match s(&b["action"]) {
        "start" => msg(a.host.start().await?),
        "stop" => msg(a.host.stop(false)),
        "restart" => if a.host.is_running() { msg(a.host.stop(true)) } else { msg(a.host.start().await?) },
        "exit" if p == Peer::Local => { a.event("quit"); msg("Zavírám") }
        "play" if p == Peer::Local => { a.host.arm(); a.event("play"); msg("Spouštím FiveM") }
        _ => bail_msg("Tohle může jen hostitel"),
    }
}
fn bail_msg(m: &str) -> R { Err(Fail(StatusCode::BAD_REQUEST, m.into())) }
async fn res(State(a): A, B(b): B) -> R {
    let n = s(&b["name"]);
    if n.is_empty() || !n.chars().all(|c| c.is_ascii_alphanumeric() || "_-.".contains(c)) { return bail_msg("Špatný název") }
    msg(match s(&b["action"]) {
        "start" => { a.host.send("refresh"); a.host.send(&format!("ensure {n}")) }
        // refresh nacte i nove nahrane soubory
        "restart" => { a.host.send("refresh"); a.host.send(&format!("ensure {n}")) }
        "stop" => a.host.send(&format!("stop {n}")),
        _ => return bail_msg("Neznámá akce"),
    })
}
async fn cmd(State(a): A, B(b): B) -> R { let c = s(&b["cmd"]); if c.trim().is_empty() { return bail_msg("Prázdný příkaz") } msg(a.host.send(c)) }
async fn file_get(State(a): A, Query(q): Q) -> R {
    let f = a.host.safe(arg(&q, "p"))?;
    if std::fs::metadata(&f)?.len() > 1 << 20 { return bail_msg("Soubor je moc velký na úpravu") }
    ok(json!({ "text": String::from_utf8_lossy(&std::fs::read(f)?) }))
}
async fn raw(State(a): A, Query(q): Q) -> R { send_file(a.host.safe(arg(&q, "p"))?).await }
async fn db_import(State(a): A, r: Req) -> R {
    let tmp = a.host.upload_tmp()?;
    let run = async {
        let mut f = tokio::io::BufWriter::with_capacity(1 << 20, tokio::fs::File::create(&tmp).await?);
        let mut st = r.into_body().into_data_stream();
        while let Some(b) = st.next().await { f.write_all(&b.map_err(|_| anyhow!("Přenos se přerušil"))?).await?; }
        f.flush().await?; drop(f);
        a.host.import(&tmp).await
    };
    let out = run.await;
    let _ = tokio::fs::remove_file(&tmp).await;
    msg(out?)
}
async fn send_file(p: std::path::PathBuf) -> R {
    let f = tokio::fs::File::open(p).await?;
    let len = f.metadata().await?.len();
    let st = futures_util::stream::try_unfold(f, |mut f| async move {
        use tokio::io::AsyncReadExt;
        let mut b = bytes::BytesMut::with_capacity(256 << 10);
        let n = f.read_buf(&mut b).await?;
        Ok::<_, std::io::Error>((n > 0).then(|| (b.freeze(), f)))
    });
    Ok(([(header::CONTENT_TYPE, "application/octet-stream".to_string()), (header::CONTENT_LENGTH, len.to_string())], Body::from_stream(st)).into_response())
}
/// Soubor jde rovnou na disk vedle a na misto se presune az cely.
async fn upload(State(a): A, Query(q): Q, r: Req) -> R {
    let to = a.host.safe(arg(&q, "p"))?;
    if to == a.host.src() || to.is_dir() { return bail_msg("Špatný název souboru") }
    let size: Option<u64> = r.headers().get(header::CONTENT_LENGTH).and_then(|v| v.to_str().ok()?.parse().ok());
    let tmp = a.host.upload_tmp()?;
    let run = async {
        let mut f = tokio::io::BufWriter::with_capacity(1 << 20, tokio::fs::File::create(&tmp).await?);
        let (mut st, mut got) = (r.into_body().into_data_stream(), 0u64);
        while let Some(b) = st.next().await { let b = b.map_err(|_| anyhow!("Přenos se přerušil"))?; got += b.len() as u64; f.write_all(&b).await?; }
        f.flush().await?; drop(f);
        if size.is_some_and(|n| n != got) { bail!("Přenos se přerušil") }
        if let Some(d) = to.parent() { tokio::fs::create_dir_all(d).await?; }
        // server muze soubor zrovna cist
        let mut last = Ok(());
        for i in 0..5u64 { last = tokio::fs::rename(&tmp, &to).await; if last.is_ok() { break } tokio::time::sleep(std::time::Duration::from_millis(60 * (i + 1))).await; }
        last?;
        anyhow::Ok(())
    };
    let r = run.await;
    if r.is_err() { let _ = tokio::fs::remove_file(&tmp).await; }
    r?;
    ok(json!({ "ok": true }))
}
async fn access(State(a): A, Extension(p): Extension<Peer>) -> R {
    let mut v = a.host.access();
    v["host"] = json!(p == Peer::Local);
    if p == Peer::Local { v["code"] = json!(a.code()); }
    v["devices"] = json!(a.host.devices().iter().map(|d| json!({ "id": s(&d["peer"]).chars().take(12).collect::<String>(), "name": d["name"], "added": d["added"] })).collect::<Vec<_>>());
    ok(v)
}
async fn open_dir(State(a): A, Extension(p): Extension<Peer>, B(b): B) -> R {
    if p != Peer::Local { return msg("Složku nejde otevřít odsud, na to je záložka Soubory") }
    let d = match s(&b["name"]) { "" => Some(a.host.src()), ":backups" => Some(a.dir.join("backups")), n => a.host.path_of(n) };
    match d { Some(d) => { let _ = open::that_detached(d); msg("Otvírám složku") } None => bail_msg("Nenalezeno") }
}

// ---- zadosti o pristup do panelu ----
async fn ask(State(a): A, Extension(p): Extension<Peer>, B(b): B) -> R {
    let Peer::Remote(peer) = p else { return bail_msg("Tohle je pro připojení z jiného PC") };
    let name: String = s(&b["name"]).chars().filter(|c| c.is_alphanumeric() || " _.-".contains(*c)).take(24).collect::<String>().trim().to_string();
    if name.is_empty() { return bail_msg("Napiš svoje jméno") }
    let code = format!("{}", u16::from_str_radix(&random_hex(2), 16).unwrap() as u32 % 9000 + 1000);
    let mut st = a.host.st.lock().unwrap();
    st.requests.retain(|r| r.at.elapsed().as_secs() < 300 && r.peer != peer);
    if st.requests.len() >= 10 { return bail_msg("Moc žádostí, zkus to za chvíli") }
    st.requests.push(Request { peer, name, code: code.clone(), state: "wait", at: Instant::now() });
    drop(st);
    a.event("attention");
    ok(json!({ "match": code }))
}
async fn poll(State(a): A, Extension(p): Extension<Peer>) -> R {
    let Peer::Remote(peer) = p else { return bail_msg("") };
    if a.host.allowed(&peer) { return ok(json!({ "state": "ok" })) }
    let mut st = a.host.st.lock().unwrap();
    let state = st.requests.iter().find(|r| r.peer == peer && r.at.elapsed().as_secs() < 300).map(|r| r.state).unwrap_or("gone");
    if state == "no" { st.requests.retain(|r| r.peer != peer); }
    ok(json!({ "state": state }))
}
async fn requests(State(a): A, Extension(p): Extension<Peer>, B(b): B) -> R {
    // o tom, kdo smi do panelu, rozhoduje jen hostitel
    if p != Peer::Local { return Err(Fail(StatusCode::FORBIDDEN, "Tohle může jen hostitel".into())) }
    let mut st = a.host.st.lock().unwrap();
    let Some(i) = st.requests.iter().position(|r| r.code == s(&b["match"]) && r.state == "wait") else { return bail_msg("Žádost už neplatí") };
    if b["allow"] != true { st.requests[i].state = "no"; return msg("Zamítnuto") }
    let r = st.requests.remove(i);
    drop(st);
    let mut d = a.host.devices();
    d.retain(|x| x["peer"] != r.peer.as_str());
    d.push(json!({ "peer": r.peer, "name": r.name, "added": chrono::Local::now().format("%-d.%-m.%Y %H:%M").to_string() }));
    a.host.save_devices(&d)?;
    msg(format!("{} má přístup", r.name))
}
async fn device_delete(State(a): A, Extension(p): Extension<Peer>, B(b): B) -> R {
    if p != Peer::Local { return Err(Fail(StatusCode::FORBIDDEN, "Tohle může jen hostitel".into())) }
    let id = s(&b["id"]);
    if id.len() < 12 { return bail_msg("Nenalezeno") }
    let mut d = a.host.devices();
    d.retain(|x| !s(&x["peer"]).starts_with(id));
    a.host.save_devices(&d)?;
    msg("Přístup odebrán")
}

// ---- uvodni obrazovka (jen tohle PC) ----
async fn hub_state(State(a): A) -> R {
    let c = a.client.lock().unwrap().clone();
    let link = match c { Some(c) => c.how().await, None => "" };
    ok(json!({ "hosting": a.hosting(), "running": a.host.is_running(), "ready": setup::installed(&a.dir) && setup::has_key(&a.dir), "installed": setup::installed(&a.dir), "hasKey": setup::has_key(&a.dir), "setup": a.setup.lock().unwrap().json(),
        "link": link, "hosts": a.hosts(), "name": a.my_name(), "update": crate::update::json(&a), "net": a.net() }))
}
async fn hub_host(State(a): A) -> R { a.set_hosting(); msg("ok") }
async fn hub_install(State(a): A) -> R { a.set_hosting(); a.setup.lock().unwrap().error.clear(); setup::start(a.clone()); msg("Stahuju") }
async fn hub_key(State(a): A, B(b): B) -> R { setup::save_key(&a.dir, s(&b["key"]))?; msg("Klíč uložený") }
/// Klic se ze schranky vezme jen kdyz je na rade a vypada jako cfxk_...
async fn hub_clip(State(a): A) -> R {
    if setup::has_key(&a.dir) { return ok(json!({})) }
    #[cfg(windows)]
    if let Some(t) = tokio::task::spawn_blocking(|| arboard::Clipboard::new().ok()?.get_text().ok()).await? { let t = t.trim(); if setup::valid_key(t) { return ok(json!({ "key": t })) } }
    ok(json!({}))
}
async fn hub_connect(State(a): A, B(b): B) -> R {
    let id = tunnel::parse_code(s(&b["code"]))?;
    let old = a.client.lock().unwrap().take();
    if let Some(c) = old { c.close().await; }
    let ep = a.endpoint.get().cloned().ok_or_else(|| anyhow!("Síť ještě nenaběhla, zkus to za chvilku"))?;
    let c = match tunnel::Client::connect(ep, id).await {
        Ok(c) => c,
        Err(e) => {
            let e = format!("{e:#}");
            let why = if e.contains("vlastní kód") { return bail_msg(&e) } else if e.contains("nejde internet") { "Tvůj počítač se nedostane na internet. Zkontroluj připojení, VPN nebo antivirus." } else if e.contains("nikdo nehostuje") { "Kámoš teď nehostuje, nebo má starou verzi. Musí mít 1.0.4 nebo novější a dát Hostovat server." } else { "Kámoš teď není dostupný. Má otevřený Axis Host a dal Hostovat server? U tlačítka Kód pro kámoše mu musí svítit zelená." };
            return Err(Fail(StatusCode::BAD_REQUEST, format!("{why}\n\nPodrobnosti: {}", e.chars().take(300).collect::<String>())));
        }
    };
    let http = reqwest::Client::builder().no_proxy().timeout(std::time::Duration::from_secs(10)).build()?;
    let title = match http.get(format!("{}auth/name", c.url)).send().await { Ok(r) => r.json::<Value>().await.ok().map(|v| s(&v["name"]).chars().take(28).collect::<String>()).unwrap_or_default(), Err(_) => String::new() };
    a.remember(&tunnel::code_of(&id), &title, s(&b["name"]))?;
    let out = json!({ "url": c.url, "gamePort": c.game_port });
    *a.client.lock().unwrap() = Some(c);
    ok(out)
}
async fn hub_forget(State(a): A, B(b): B) -> R { a.forget(s(&b["code"]))?; msg("Odebráno") }
async fn hub_open(State(a): A, B(b): B) -> R {
    let u = match s(&b["what"]) { "key" => "https://portal.cfx.re/servers/registration-keys", "update" => "https://github.com/isthatlukx/axishost/releases/latest", _ => return bail_msg("") };
    let _ = open::that_detached(u); let _ = a; ok(json!({}))
}

// ---- spusteni ----
pub async fn serve_local(app: Arc<App>, l: tokio::net::TcpListener) -> Result<()> { axum::serve(l, router(app).layer(Extension(Peer::Local)).layer(Extension(Link(None)))).await?; Ok(()) }
pub async fn serve_io<T>(app: Arc<App>, io: T, peer: Peer, link: Link) where T: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin + Send + 'static {
    let svc = hyper_util::service::TowerToHyperService::new(router(app).layer(Extension(peer)).layer(Extension(link)));
    let _ = hyper::server::conn::http1::Builder::new().serve_connection(hyper_util::rt::TokioIo::new(io), svc).await;
}
