//! Sit tak, jak ji vidi Windows: stejne DNS a stejne duveryhodne certifikaty jako prohlizec.
//! Bez toho se tunel nenavazal na PC s antivirem, VPN nebo vlastnim DNS, i kdyz internet normalne jel.
use iroh::dns::{BoxIter, DnsError, DnsResolver, Resolver, TxtRecordData};
use iroh::tls::CaTlsConfig;
use n0_future::boxed::BoxFuture;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

#[derive(Debug, Clone)]
struct System { txt: DnsResolver }
async fn lookup(host: String) -> Result<Vec<IpAddr>, DnsError> {
    let h = host.trim_end_matches('.').to_string();
    let all: Vec<IpAddr> = tokio::net::lookup_host((h, 0)).await.map_err(|e| DnsError::from(n0_error::AnyError::from_std(e)))?.map(|a| a.ip()).collect();
    Ok(all)
}
impl Resolver for System {
    fn lookup_ipv4(&self, host: String) -> BoxFuture<Result<BoxIter<Ipv4Addr>, DnsError>> {
        Box::pin(async move { Ok(Box::new(lookup(host).await?.into_iter().filter_map(|i| if let IpAddr::V4(v) = i { Some(v) } else { None })) as BoxIter<Ipv4Addr>) })
    }
    fn lookup_ipv6(&self, host: String) -> BoxFuture<Result<BoxIter<Ipv6Addr>, DnsError>> {
        Box::pin(async move { Ok(Box::new(lookup(host).await?.into_iter().filter_map(|i| if let IpAddr::V6(v) = i { Some(v) } else { None })) as BoxIter<Ipv6Addr>) })
    }
    fn lookup_txt(&self, host: String) -> BoxFuture<Result<BoxIter<TxtRecordData>, DnsError>> {
        let r = self.txt.clone();
        Box::pin(async move { let v: Vec<TxtRecordData> = r.lookup_txt(host, std::time::Duration::from_secs(4)).await?.collect(); Ok(Box::new(v.into_iter()) as BoxIter<TxtRecordData>) })
    }
    fn clear_cache(&self) { self.txt.clear_cache(); }
    fn reset(&self) -> Box<dyn Resolver> { Box::new(System { txt: DnsResolver::new() }) }
}
pub fn setup(b: iroh::endpoint::Builder) -> iroh::endpoint::Builder {
    b.dns_resolver(DnsResolver::custom(System { txt: DnsResolver::new() })).ca_tls_config(CaTlsConfig::system())
}
