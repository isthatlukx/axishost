//! Kde se dva pocitace najdou: hostitel sem zapise svoji zalozni cestu a adresy, kamos si je podle kodu precte.
//! Bezi to vedle beznych spojovacich serveru, ktere nektere site nebo antiviry nepusti.
//! Zaznam je pod klicem odvozenym z kodu, takze ho najde jen ten, kdo kod ma. Spojeni samotne overuje az tunel.
use anyhow::{bail, Result};
use iroh::{PublicKey, SecretKey};
use iroh_dns::pkarr::SignedPacket;
use sha2::Digest;
use std::net::SocketAddr;
use std::sync::OnceLock;
use std::time::Duration;

const PLACES: [&str; 2] = ["https://dns.iroh.link/pkarr", "https://relay.pkarr.org"];
#[derive(Clone, Default, PartialEq, Debug)]
pub struct Place { pub relay: String, pub ips: Vec<SocketAddr> }

fn key(host: &PublicKey) -> SecretKey {
    let mut h = sha2::Sha256::new();
    h.update(b"axis-host/meet/1"); h.update(host.as_bytes());
    SecretKey::from_bytes(&h.finalize().into())
}
fn http() -> &'static reqwest::Client {
    static C: OnceLock<reqwest::Client> = OnceLock::new();
    C.get_or_init(|| reqwest::Client::builder().timeout(Duration::from_secs(8)).build().unwrap_or_default())
}
fn pack(host: &PublicKey, p: &Place) -> Result<SignedPacket> {
    let mut v = vec![];
    if !p.relay.is_empty() { v.push(format!("r={}", p.relay)); }
    v.extend(p.ips.iter().take(8).map(|a| format!("a={a}")));
    SignedPacket::from_txt_strings(&key(host), "_axis", v, 30).map_err(|e| anyhow::anyhow!("{e}"))
}
fn unpack(host: &PublicKey, b: &[u8]) -> Result<(u64, Place)> {
    let s = SignedPacket::from_relay_payload(&key(host).public(), b).map_err(|e| anyhow::anyhow!("{e}"))?;
    let mut p = Place::default();
    for t in s.txt_records("_axis") {
        if let Some(r) = t.strip_prefix("r=") { if r.starts_with("https://") { p.relay = r.into(); } }
        else if let Some(a) = t.strip_prefix("a=") { if let Ok(a) = a.parse() { p.ips.push(a); } }
    }
    Ok((s.timestamp().as_micros(), p))
}
pub async fn publish(host: &PublicKey, p: &Place) -> Result<()> {
    let (id, b) = (key(host).public().to_z32(), pack(host, p)?.to_relay_payload());
    let r = futures_util::future::join_all(PLACES.map(|u| { let b = b.clone(); let u = format!("{u}/{id}"); async move { http().put(u).body(b).send().await.and_then(|r| r.error_for_status()).is_ok() } })).await;
    if !r.contains(&true) { bail!("nejde zapsat, kde hostitel je") }
    Ok(())
}
/// Ok(None) = nikdo pod timhle kodem nehostuje, chyba = sluzby nejsou dostupne
pub async fn find(host: &PublicKey) -> Result<Option<Place>> {
    let id = key(host).public().to_z32();
    let all = futures_util::future::join_all(PLACES.map(|u| { let u = format!("{u}/{id}"); async move {
        let r = http().get(u).header("cache-control", "no-cache").send().await?;
        if r.status() == reqwest::StatusCode::NOT_FOUND { return Ok(None) }
        anyhow::Ok(Some(unpack(host, &r.error_for_status()?.bytes().await?)?))
    } })).await;
    if all.iter().all(|r| r.is_err()) { bail!("{:#}", all.into_iter().find_map(|r| r.err()).unwrap()) }
    Ok(all.into_iter().flatten().flatten().max_by_key(|x| x.0).map(|x| x.1))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn zaznam_tam_a_zpet() {
        let h = SecretKey::from_bytes(&[7; 32]).public();
        let p = Place { relay: "https://neco-dlouheho-nahodneho-jmena.trycloudflare.com".into(), ips: (0..8).map(|i| format!("[2001:db8:1111:2222:3333:4444:5555:{i}]:50000").parse().unwrap()).collect() };
        let b = pack(&h, &p).unwrap().to_relay_payload();
        assert_eq!(unpack(&h, &b).unwrap().1, p);
        assert!(unpack(&SecretKey::from_bytes(&[8; 32]).public(), &b).is_err());
    }
}
