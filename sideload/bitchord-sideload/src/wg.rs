//! Loopback WireGuard peer for the iOS app (CONTRACT.md "WireGuard").
//!
//! Same trick as SideStore's em_proxy, written from scratch on boringtun
//! (BSD-3-Clause) because em_proxy is AGPL-3.0: the WireGuard app
//! (Address 10.7.0.0, AllowedIPs 10.7.0.1, Endpoint 127.0.0.1:51820) sends
//! the app's packets for 10.7.0.1 to this peer; we swap source and
//! destination and send them straight back, so iOS delivers them to its own
//! tunnel address where lockdownd listens. Swapping the two addresses
//! leaves the IPv4 header and TCP/UDP pseudo-header checksums unchanged.
//!
//! The keys are fixed (like em_proxy's): the peer only binds 127.0.0.1 and
//! lockdownd still demands the pairing file, so they guard nothing secret.

use std::{
    io,
    net::{SocketAddr, UdpSocket},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    thread::JoinHandle,
    time::Duration,
};

use base64::prelude::*;
use boringtun::{
    noise::{Tunn, TunnResult},
    x25519::{PublicKey, StaticSecret},
};

/// Private key of the WireGuard app's interface (goes into the .conf).
const CLIENT_PRIVATE_KEY: &str = "/PPrJYi4oxAwL7FgoFOSmUu4ZhkXWwfyn92ILgSsncs=";
/// Private key of this loopback peer.
const PROXY_PRIVATE_KEY: &str = "xxr3jtI3pFRgbGD6yReKzg4cdXE5dfpyEBS01fnp9B8=";

pub const DEFAULT_BIND: &str = "127.0.0.1:51820";
pub const TUNNEL_HOST: &str = "10.7.0.1";

fn secret(b64: &str) -> StaticSecret {
    let bytes: [u8; 32] = BASE64_STANDARD
        .decode(b64)
        .expect("valid key constant")
        .try_into()
        .expect("32-byte key");
    StaticSecret::from(bytes)
}

fn public_b64(s: &StaticSecret) -> String {
    BASE64_STANDARD.encode(PublicKey::from(s).as_bytes())
}

/// Keys for the WireGuard app: its interface private key and the public key
/// of this loopback peer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Keys {
    pub private_key: String,
    pub peer_public_key: String,
}

pub fn keys() -> Keys {
    Keys {
        private_key: CLIENT_PRIVATE_KEY.to_string(),
        peer_public_key: public_b64(&secret(PROXY_PRIVATE_KEY)),
    }
}

/// The `.conf` the app shares to the WireGuard app.
pub fn config_text(tunnel_name_comment: Option<&str>) -> String {
    let k = keys();
    let mut s = String::new();
    if let Some(c) = tunnel_name_comment {
        s.push_str(&format!("# {c}\n"));
    }
    s.push_str(&format!(
        "[Interface]\nPrivateKey = {}\nAddress = 10.7.0.0/32\n\n[Peer]\nPublicKey = {}\nAllowedIPs = 10.7.0.1/32\nEndpoint = {}\n",
        k.private_key, k.peer_public_key, DEFAULT_BIND
    ));
    s
}

const CLIENT_ADDR: [u8; 4] = [10, 7, 0, 0];
const DEVICE_ADDR: [u8; 4] = [10, 7, 0, 1];

/// Swaps source and destination of an IPv4 packet from the tunnel address
/// (10.7.0.0) to the device address (10.7.0.1). Returns false (and leaves
/// the packet alone) for anything else or a malformed header.
pub fn swap_ipv4(packet: &mut [u8]) -> bool {
    if packet.len() < 20 || packet[0] >> 4 != 4 {
        return false;
    }
    let ihl = ((packet[0] & 0x0f) as usize) * 4;
    let total = u16::from_be_bytes([packet[2], packet[3]]) as usize;
    if ihl < 20 || ihl > packet.len() || total < ihl || total > packet.len() {
        return false;
    }
    if packet[12..16] != CLIENT_ADDR || packet[16..20] != DEVICE_ADDR {
        return false;
    }
    let (src, dst) = packet[12..20].split_at_mut(4);
    src.swap_with_slice(dst);
    true
}

pub struct LoopbackProxy {
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
    pub local_addr: SocketAddr,
}

impl LoopbackProxy {
    pub fn start(bind: &str) -> io::Result<Self> {
        let bind = if bind.trim().is_empty() { DEFAULT_BIND } else { bind.trim() };
        let addr: SocketAddr = bind
            .parse()
            .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, format!("bad bind address {bind}")))?;
        if !addr.ip().is_loopback() {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "the tunnel peer may only listen on loopback"));
        }
        let sock = UdpSocket::bind(addr)?;
        sock.set_read_timeout(Some(Duration::from_millis(200)))?;
        let local_addr = sock.local_addr()?;
        let stop = Arc::new(AtomicBool::new(false));
        let stop2 = stop.clone();
        let thread = std::thread::Builder::new()
            .name("bitchord-loopback-wg".into())
            .spawn(move || run(sock, stop2))?;
        Ok(Self { stop, thread: Some(thread), local_addr })
    }

    pub fn stop(mut self) {
        self.shutdown();
    }

    fn shutdown(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

impl Drop for LoopbackProxy {
    fn drop(&mut self) {
        self.shutdown();
    }
}

fn new_tunn() -> Tunn {
    let client_public = PublicKey::from(&secret(CLIENT_PRIVATE_KEY));
    Tunn::new(secret(PROXY_PRIVATE_KEY), client_public, None, None, rand_index(), None)
}

fn rand_index() -> u32 {
    use rand::Rng;
    rand::thread_rng().r#gen::<u32>() >> 8
}

fn run(sock: UdpSocket, stop: Arc<AtomicBool>) {
    let mut tunn = new_tunn();
    let mut peer: Option<SocketAddr> = None;
    let mut rx = vec![0u8; 65_535];
    let mut out = vec![0u8; 65_535 + 256];
    let mut out2 = vec![0u8; 65_535 + 256];

    while !stop.load(Ordering::SeqCst) {
        match sock.recv_from(&mut rx) {
            Ok((_, from)) if !from.ip().is_loopback() => {}
            Ok((n, from)) => {
                let mut first = true;
                loop {
                    let datagram: &[u8] = if first { &rx[..n] } else { &[] };
                    let src = if first { Some(from.ip()) } else { None };
                    first = false;
                    match tunn.decapsulate(src, datagram, &mut out) {
                        TunnResult::WriteToNetwork(p) => {
                            peer = Some(from);
                            let _ = sock.send_to(p, from);
                            // Flush queued packets.
                            continue;
                        }
                        TunnResult::WriteToTunnelV4(p, _) => {
                            peer = Some(from);
                            if swap_ipv4(p)
                                && let TunnResult::WriteToNetwork(e) = tunn.encapsulate(p, &mut out2)
                            {
                                let _ = sock.send_to(e, from);
                            }
                            break;
                        }
                        TunnResult::WriteToTunnelV6(..) => {
                            peer = Some(from);
                            break;
                        }
                        TunnResult::Done => break,
                        TunnResult::Err(e) => {
                            tracing::debug!("loopback wg: {e:?}");
                            break;
                        }
                    }
                }
            }
            Err(e) if matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut) => {}
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(e) => {
                tracing::warn!("loopback wg socket error: {e}");
                std::thread::sleep(Duration::from_millis(200));
            }
        }
        if let Some(p) = peer
            && let TunnResult::WriteToNetwork(x) = tunn.update_timers(&mut out)
        {
            let _ = sock.send_to(x, p);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn loopback_only() {
        assert!(LoopbackProxy::start("0.0.0.0:0").is_err());
        assert!(LoopbackProxy::start("192.168.1.2:0").is_err());
        assert!(LoopbackProxy::start("nonsense").is_err());
        LoopbackProxy::start("127.0.0.1:0").unwrap().stop();
    }

    #[test]
    fn keys_are_consistent() {
        let k = keys();
        assert_eq!(BASE64_STANDARD.decode(&k.private_key).unwrap().len(), 32);
        assert_eq!(BASE64_STANDARD.decode(&k.peer_public_key).unwrap().len(), 32);
        assert_ne!(k.peer_public_key, public_b64(&secret(CLIENT_PRIVATE_KEY)));
        let conf = config_text(None);
        assert!(conf.contains("Address = 10.7.0.0/32"));
        assert!(conf.contains("AllowedIPs = 10.7.0.1/32"));
        assert!(conf.contains("Endpoint = 127.0.0.1:51820"));
        assert!(conf.contains(&format!("PublicKey = {}", k.peer_public_key)));
    }

    fn ipv4_udp(src: [u8; 4], dst: [u8; 4], payload: &[u8]) -> Vec<u8> {
        let total = 20 + 8 + payload.len();
        let mut p = vec![0u8; total];
        p[0] = 0x45;
        p[2..4].copy_from_slice(&(total as u16).to_be_bytes());
        p[8] = 64;
        p[9] = 17;
        p[12..16].copy_from_slice(&src);
        p[16..20].copy_from_slice(&dst);
        let mut sum: u32 = 0;
        for i in (0..20).step_by(2) {
            sum += u16::from_be_bytes([p[i], p[i + 1]]) as u32;
        }
        while sum > 0xffff {
            sum = (sum & 0xffff) + (sum >> 16);
        }
        p[10..12].copy_from_slice(&(!(sum as u16)).to_be_bytes());
        p[20..22].copy_from_slice(&5000u16.to_be_bytes());
        p[22..24].copy_from_slice(&62078u16.to_be_bytes());
        p[24..26].copy_from_slice(&((8 + payload.len()) as u16).to_be_bytes());
        p[28..].copy_from_slice(payload);
        p
    }

    #[test]
    fn swap() {
        let mut p = ipv4_udp([10, 7, 0, 0], [10, 7, 0, 1], b"x");
        let csum = [p[10], p[11]];
        assert!(swap_ipv4(&mut p));
        assert_eq!(&p[12..16], &[10, 7, 0, 1]);
        assert_eq!(&p[16..20], &[10, 7, 0, 0]);
        assert_eq!([p[10], p[11]], csum);
        assert!(!swap_ipv4(&mut [0x60; 40]));
        assert!(!swap_ipv4(&mut [0x45; 10]));
        // Only 10.7.0.0 -> 10.7.0.1.
        let mut other = ipv4_udp([10, 7, 0, 5], [10, 7, 0, 1], b"x");
        assert!(!swap_ipv4(&mut other));
        let mut back = ipv4_udp([10, 7, 0, 1], [10, 7, 0, 0], b"x");
        assert!(!swap_ipv4(&mut back));
        // Bad header length / total length.
        let mut bad = ipv4_udp([10, 7, 0, 0], [10, 7, 0, 1], b"x");
        bad[0] = 0x44;
        assert!(!swap_ipv4(&mut bad));
        let mut bad = ipv4_udp([10, 7, 0, 0], [10, 7, 0, 1], b"x");
        bad[2..4].copy_from_slice(&500u16.to_be_bytes());
        assert!(!swap_ipv4(&mut bad));
        let mut bad = ipv4_udp([10, 7, 0, 0], [10, 7, 0, 1], b"x");
        bad[0] = 0x4f;
        assert!(!swap_ipv4(&mut bad));
    }

    /// Plays the WireGuard app against the proxy over real UDP: handshake,
    /// one packet to 10.7.0.1, and it must come back as 10.7.0.1 -> 10.7.0.0.
    #[test]
    fn reflects_packets() {
        let proxy = LoopbackProxy::start("127.0.0.1:0").unwrap();
        let sock = UdpSocket::bind("127.0.0.1:0").unwrap();
        sock.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
        let proxy_public = PublicKey::from(&secret(PROXY_PRIVATE_KEY));
        let mut client = Tunn::new(secret(CLIENT_PRIVATE_KEY), proxy_public, None, None, 7, None);

        let packet = ipv4_udp([10, 7, 0, 0], [10, 7, 0, 1], b"hello lockdownd");
        let mut out = vec![0u8; 2048];
        let mut rx = vec![0u8; 2048];
        // First encapsulate queues the packet and yields the handshake.
        match client.encapsulate(&packet, &mut out) {
            TunnResult::WriteToNetwork(h) => {
                sock.send_to(h, proxy.local_addr).unwrap();
            }
            other => panic!("expected handshake, got {other:?}"),
        }
        let mut got = None;
        for _ in 0..10 {
            let (n, _) = sock.recv_from(&mut rx).unwrap();
            let mut first = true;
            loop {
                let d: &[u8] = if first { &rx[..n] } else { &[] };
                first = false;
                match client.decapsulate(None, d, &mut out) {
                    TunnResult::WriteToNetwork(p) => {
                        sock.send_to(p, proxy.local_addr).unwrap();
                    }
                    TunnResult::WriteToTunnelV4(p, src) => {
                        got = Some((p.to_vec(), src));
                        break;
                    }
                    _ => break,
                }
            }
            if got.is_some() {
                break;
            }
        }
        let (p, src) = got.expect("reflected packet");
        assert_eq!(src.octets(), [10, 7, 0, 1]);
        assert_eq!(&p[16..20], &[10, 7, 0, 0]);
        assert_eq!(&p[28..], b"hello lockdownd");
        proxy.stop();
    }
}
