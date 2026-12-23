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
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    thread::JoinHandle,
    time::{Duration, Instant},
};

use base64::prelude::*;
use boringtun::{
    noise::{Tunn, TunnResult, errors::WireGuardError},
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

/// Datagram that makes the proxy answer [`PROBE_REPLY`]: proves the socket
/// and thread are alive (iOS may defunct sockets of a suspended app). Can't
/// collide with WireGuard: its messages start with type 1–4 and three zeros.
pub const PROBE: &[u8] = b"BITCHORD-PROBE";
pub const PROBE_REPLY: &[u8] = b"BITCHORD-PONG";

// Keep timer service responsive during a transfer or handshake. Idle peers
// wake on incoming UDP (including the shutdown probe), or on this backstop.
const IDLE: Duration = Duration::from_secs(10);
const ACTIVE: Duration = Duration::from_millis(200);
pub(crate) static WAKEUPS: AtomicU64 = AtomicU64::new(0);

/// Counters for diagnosing the tunnel ("did WireGuard ever reach us?").
#[derive(Default)]
pub struct Stats {
    pub datagrams: AtomicU64,
    pub handshakes: AtomicU64,
    pub handshake_failures: AtomicU64,
    pub initiations_sent: AtomicU64,
    pub tunnel_packets: AtomicU64,
    pub swapped: AtomicU64,
    pub dropped: AtomicU64,
    pub rebinds: AtomicU64,
    last_handshake: Mutex<Option<Instant>>,
    last_datagram: Mutex<Option<Instant>>,
    last_error: Mutex<Option<String>>,
    last_dropped: Mutex<Option<String>>,
}

impl Stats {
    fn bump(c: &AtomicU64) {
        c.fetch_add(1, Ordering::Relaxed);
    }
    fn set<T>(m: &Mutex<Option<T>>, v: T) {
        *m.lock().unwrap_or_else(|p| p.into_inner()) = Some(v);
    }
    fn get<T: Clone>(m: &Mutex<Option<T>>) -> Option<T> {
        m.lock().unwrap_or_else(|p| p.into_inner()).clone()
    }
}

/// Snapshot of [`Stats`].
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Status {
    pub listening: String,
    pub datagrams: u64,
    pub handshakes: u64,
    pub handshake_failures: u64,
    pub initiations_sent: u64,
    pub tunnel_packets: u64,
    pub swapped: u64,
    pub dropped: u64,
    pub rebinds: u64,
    pub seconds_since_handshake: Option<u64>,
    pub seconds_since_datagram: Option<u64>,
    pub last_error: Option<String>,
    pub last_dropped: Option<String>,
}

pub struct LoopbackProxy {
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
    stats: Arc<Stats>,
    pub local_addr: SocketAddr,
}

fn bind_with_retry(addr: SocketAddr, tries: u32) -> io::Result<UdpSocket> {
    let mut last = None;
    for i in 0..tries {
        match UdpSocket::bind(addr) {
            Ok(s) => return Ok(s),
            Err(e) if e.kind() == io::ErrorKind::AddrInUse && i + 1 < tries => {
                last = Some(e);
                std::thread::sleep(Duration::from_millis(100));
            }
            Err(e) => return Err(e),
        }
    }
    Err(last.unwrap_or_else(|| io::Error::other("bind failed")))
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
        // A just-stopped proxy (or a defunct socket) may hold the port briefly.
        let sock = bind_with_retry(addr, 20)?;
        sock.set_read_timeout(Some(IDLE))?;
        let local_addr = sock.local_addr()?;
        let stop = Arc::new(AtomicBool::new(false));
        let stats = Arc::new(Stats::default());
        let (stop2, stats2) = (stop.clone(), stats.clone());
        let thread = std::thread::Builder::new()
            .name("bitchord-loopback-wg".into())
            .spawn(move || run(sock, local_addr, stop2, stats2))?;
        tracing::info!("selfsign: loopback WireGuard peer listening on {local_addr}");
        Ok(Self { stop, thread: Some(thread), stats, local_addr })
    }

    /// Thread running and the socket answering a probe within `timeout`.
    pub fn is_alive(&self, timeout: Duration) -> bool {
        if self.thread.as_ref().is_none_or(|t| t.is_finished()) {
            return false;
        }
        probe(self.local_addr, timeout)
    }

    pub fn status(&self) -> Status {
        let st = &self.stats;
        let age = |m: &Mutex<Option<Instant>>| Stats::get(m).map(|t| t.elapsed().as_secs());
        Status {
            listening: self.local_addr.to_string(),
            datagrams: st.datagrams.load(Ordering::Relaxed),
            handshakes: st.handshakes.load(Ordering::Relaxed),
            handshake_failures: st.handshake_failures.load(Ordering::Relaxed),
            initiations_sent: st.initiations_sent.load(Ordering::Relaxed),
            tunnel_packets: st.tunnel_packets.load(Ordering::Relaxed),
            swapped: st.swapped.load(Ordering::Relaxed),
            dropped: st.dropped.load(Ordering::Relaxed),
            rebinds: st.rebinds.load(Ordering::Relaxed),
            seconds_since_handshake: age(&st.last_handshake),
            seconds_since_datagram: age(&st.last_datagram),
            last_error: Stats::get(&st.last_error),
            last_dropped: Stats::get(&st.last_dropped),
        }
    }

    pub fn stop(mut self) {
        self.shutdown();
    }

    fn shutdown(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(t) = self.thread.take() {
            if let Ok(wake) = UdpSocket::bind(SocketAddr::new(self.local_addr.ip(), 0)) {
                let _ = wake.send_to(PROBE, self.local_addr);
            }
            let _ = t.join();
        }
    }
}

impl Drop for LoopbackProxy {
    fn drop(&mut self) {
        self.shutdown();
    }
}

/// Sends [`PROBE`] to `addr` and waits for [`PROBE_REPLY`].
pub fn probe(addr: SocketAddr, timeout: Duration) -> bool {
    let Ok(s) = UdpSocket::bind("127.0.0.1:0") else { return false };
    if s.set_read_timeout(Some(timeout.max(Duration::from_millis(10)))).is_err() || s.send_to(PROBE, addr).is_err() {
        return false;
    }
    let mut b = [0u8; 32];
    matches!(s.recv_from(&mut b), Ok((n, from)) if from == addr && &b[..n] == PROBE_REPLY)
}

fn new_tunn() -> Tunn {
    let client_public = PublicKey::from(&secret(CLIENT_PRIVATE_KEY));
    Tunn::new(secret(PROXY_PRIVATE_KEY), client_public, None, None, rand_index(), None)
}

fn rand_index() -> u32 {
    use rand::Rng;
    rand::thread_rng().r#gen::<u32>() >> 8
}

fn describe_drop(p: &[u8]) -> String {
    if p.len() >= 20 && p[0] >> 4 == 4 {
        format!(
            "{}.{}.{}.{} -> {}.{}.{}.{} (proto {})",
            p[12], p[13], p[14], p[15], p[16], p[17], p[18], p[19], p[9]
        )
    } else {
        format!("{} bytes, not IPv4", p.len())
    }
}

fn run(mut sock: UdpSocket, addr: SocketAddr, stop: Arc<AtomicBool>, stats: Arc<Stats>) {
    let mut tunn = new_tunn();
    let mut peer: Option<SocketAddr> = None;
    let mut rx = vec![0u8; 65_535];
    let mut out = vec![0u8; 65_535 + 256];
    let mut out2 = vec![0u8; 65_535 + 256];
    let mut last_initiation: Option<Instant> = None;
    let mut session_age: Option<Duration> = None;

    let mut active_since: Option<Instant> = None;
    while !stop.load(Ordering::SeqCst) {
        let received = sock.recv_from(&mut rx);
        WAKEUPS.fetch_add(1, Ordering::Relaxed);
        match received {
            Ok((_, from)) if !from.ip().is_loopback() => {}
            Ok((n, from)) if &rx[..n] == PROBE => {
                let _ = sock.send_to(PROBE_REPLY, from);
            }
            Ok((n, from)) => {
                if active_since.is_none() {
                    let _ = sock.set_read_timeout(Some(ACTIVE));
                }
                active_since = Some(Instant::now());
                Stats::bump(&stats.datagrams);
                Stats::set(&stats.last_datagram, Instant::now());
                let kind = rx[0];
                let mut first = true;
                loop {
                    let datagram: &[u8] = if first { &rx[..n] } else { &[] };
                    let src = if first { Some(from.ip()) } else { None };
                    let was_first = first;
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
                            Stats::bump(&stats.tunnel_packets);
                            if swap_ipv4(p) {
                                Stats::bump(&stats.swapped);
                                if let TunnResult::WriteToNetwork(e) = tunn.encapsulate(p, &mut out2) {
                                    let _ = sock.send_to(e, from);
                                }
                            } else {
                                Stats::bump(&stats.dropped);
                                Stats::set(&stats.last_dropped, describe_drop(p));
                            }
                            break;
                        }
                        TunnResult::WriteToTunnelV6(..) => {
                            peer = Some(from);
                            Stats::bump(&stats.dropped);
                            Stats::set(&stats.last_dropped, "IPv6 packet".to_string());
                            break;
                        }
                        TunnResult::Done => break,
                        TunnResult::Err(e) => {
                            if was_first {
                                record_error(&stats, kind, &e);
                                // A data packet for a session we don't have: the
                                // WireGuard app still uses keys from before this
                                // proxy (re)started and would wait ~15 s+ before
                                // re-handshaking. Start the handshake ourselves.
                                let stale = kind == 4
                                    && matches!(e, WireGuardError::WrongIndex | WireGuardError::NoCurrentSession | WireGuardError::InvalidAeadTag);
                                if stale && last_initiation.is_none_or(|t| t.elapsed() > Duration::from_secs(1)) {
                                    if let TunnResult::WriteToNetwork(h) = tunn.format_handshake_initiation(&mut out, true) {
                                        let _ = sock.send_to(h, from);
                                        peer = Some(from);
                                        last_initiation = Some(Instant::now());
                                        Stats::bump(&stats.initiations_sent);
                                        tracing::info!("selfsign: stale WireGuard session from {from}; initiating a handshake");
                                    }
                                }
                            }
                            break;
                        }
                    }
                }
                // A new session shows as a reset "time since last handshake".
                let age = tunn.stats().0;
                if let Some(a) = age
                    && session_age.is_none_or(|old| a < old)
                {
                    Stats::bump(&stats.handshakes);
                    Stats::set(&stats.last_handshake, Instant::now() - a);
                    tracing::info!("selfsign: WireGuard handshake with {from}");
                }
                session_age = age.or(session_age);
            }
            Err(e) if matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut) => {}
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(e) => {
                // iOS defuncts sockets of suspended apps: every call then fails.
                // Rebind (like em_proxy) instead of spinning on a dead socket.
                tracing::warn!("selfsign: loopback WireGuard socket error ({e}); rebinding {addr}");
                Stats::set(&stats.last_error, format!("socket: {e}"));
                drop(sock);
                loop {
                    if stop.load(Ordering::SeqCst) {
                        return;
                    }
                    std::thread::sleep(Duration::from_millis(250));
                    if let Ok(s) = UdpSocket::bind(addr)
                        && s.set_read_timeout(Some(IDLE)).is_ok()
                    {
                        active_since = None;
                        sock = s;
                        break;
                    }
                }
                Stats::bump(&stats.rebinds);
                // The WireGuard app keeps its session; ours is still valid.
                continue;
            }
        }
        if let Some(p) = peer
            && let TunnResult::WriteToNetwork(x) = tunn.update_timers(&mut out)
        {
            let _ = sock.send_to(x, p);
        }
        session_age = tunn.stats().0.or(session_age);
        if active_since.is_some_and(|t| t.elapsed() >= IDLE) {
            let _ = sock.set_read_timeout(Some(IDLE));
            active_since = None;
        }
    }
}

fn record_error(stats: &Stats, kind: u8, e: &WireGuardError) {
    if kind == 1 {
        // Initiation we couldn't accept: almost always other keys.
        Stats::bump(&stats.handshake_failures);
        Stats::set(&stats.last_error, format!("handshake rejected: {e:?} (the WireGuard profile's keys don't match BitChord's)"));
    } else {
        Stats::set(&stats.last_error, format!("packet type {kind} rejected: {e:?}"));
    }
    tracing::debug!("selfsign: loopback wg: type {kind}: {e:?}");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shutdown_wakes_idle_receiver() {
        let proxy = LoopbackProxy::start("127.0.0.1:0").unwrap();
        assert!(proxy.is_alive(Duration::from_secs(1)));
        let start = Instant::now();
        proxy.stop();
        assert!(start.elapsed() < Duration::from_secs(2));
    }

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

    // ---- End-to-end: a userspace WireGuard client (boringtun, the profile's
    // private key) against the proxy over real loopback UDP, carrying TCP
    // between "the app" (10.7.0.0:50000) and "lockdownd" (10.7.0.0:62078).

    fn csum(data: &[u8], mut sum: u32) -> u16 {
        for c in data.chunks(2) {
            sum += u16::from_be_bytes([c[0], *c.get(1).unwrap_or(&0)]) as u32;
        }
        while sum > 0xffff {
            sum = (sum & 0xffff) + (sum >> 16);
        }
        !(sum as u16)
    }

    fn tcp(src: ([u8; 4], u16), dst: ([u8; 4], u16), flags: u8, payload: &[u8]) -> Vec<u8> {
        let total = 20 + 20 + payload.len();
        let mut p = vec![0u8; total];
        p[0] = 0x45;
        p[2..4].copy_from_slice(&(total as u16).to_be_bytes());
        p[8] = 64;
        p[9] = 6;
        p[12..16].copy_from_slice(&src.0);
        p[16..20].copy_from_slice(&dst.0);
        let h = csum(&p[..20], 0);
        p[10..12].copy_from_slice(&h.to_be_bytes());
        p[20..22].copy_from_slice(&src.1.to_be_bytes());
        p[22..24].copy_from_slice(&dst.1.to_be_bytes());
        p[32] = 5 << 4;
        p[33] = flags;
        p[34..36].copy_from_slice(&65535u16.to_be_bytes());
        p[40..].copy_from_slice(payload);
        let t = tcp_checksum(&p);
        p[36..38].copy_from_slice(&t.to_be_bytes());
        p
    }

    /// TCP checksum over the pseudo-header, with the checksum field zeroed.
    fn tcp_checksum(p: &[u8]) -> u16 {
        let mut seg = p[20..].to_vec();
        seg[16] = 0;
        seg[17] = 0;
        let mut pseudo = Vec::new();
        pseudo.extend_from_slice(&p[12..20]);
        pseudo.extend_from_slice(&[0, 6]);
        pseudo.extend_from_slice(&(seg.len() as u16).to_be_bytes());
        let mut sum = 0u32;
        for c in pseudo.chunks(2) {
            sum += u16::from_be_bytes([c[0], c[1]]) as u32;
        }
        csum(&seg, sum)
    }

    fn valid(p: &[u8]) -> bool {
        csum(&p[..20], 0) == 0 && tcp_checksum(p) == u16::from_be_bytes([p[36], p[37]])
    }

    fn port(p: &[u8], at: usize) -> u16 {
        u16::from_be_bytes([p[20 + at], p[21 + at]])
    }

    struct Client {
        tunn: Tunn,
        sock: UdpSocket,
        proxy: SocketAddr,
    }

    impl Client {
        fn new(private: &str, proxy: SocketAddr) -> Self {
            let sock = UdpSocket::bind("127.0.0.1:0").unwrap();
            sock.set_read_timeout(Some(Duration::from_millis(300))).unwrap();
            let tunn = Tunn::new(secret(private), PublicKey::from(&secret(PROXY_PRIVATE_KEY)), None, None, 9, None);
            Self { tunn, sock, proxy }
        }

        /// Sends one inner packet and returns what comes back into the tunnel
        /// (handling handshakes either side starts), or None.
        fn roundtrip(&mut self, packet: &[u8]) -> Option<Vec<u8>> {
            let mut out = vec![0u8; 4096];
            let mut rx = vec![0u8; 4096];
            if let TunnResult::WriteToNetwork(b) = self.tunn.encapsulate(packet, &mut out) {
                self.sock.send_to(b, self.proxy).unwrap();
            }
            for _ in 0..15 {
                let Ok((n, _)) = self.sock.recv_from(&mut rx) else {
                    // Lost (e.g. sent on a stale session): try again, like TCP would.
                    if let TunnResult::WriteToNetwork(b) = self.tunn.encapsulate(packet, &mut out) {
                        self.sock.send_to(b, self.proxy).unwrap();
                    }
                    continue;
                };
                let mut first = true;
                loop {
                    let d: &[u8] = if first { &rx[..n] } else { &[] };
                    first = false;
                    match self.tunn.decapsulate(None, d, &mut out) {
                        TunnResult::WriteToNetwork(b) => {
                            self.sock.send_to(b, self.proxy).unwrap();
                        }
                        TunnResult::WriteToTunnelV4(p, _) => return Some(p.to_vec()),
                        _ => break,
                    }
                }
            }
            None
        }
    }

    const APP: ([u8; 4], u16) = ([10, 7, 0, 0], 50000);
    const DEV: ([u8; 4], u16) = ([10, 7, 0, 1], 62078);
    const LOCKDOWND: ([u8; 4], u16) = ([10, 7, 0, 0], 62078);
    const APP_SEEN: ([u8; 4], u16) = ([10, 7, 0, 1], 50000);

    #[test]
    fn tcp_to_lockdownd_through_the_loop() {
        let proxy = LoopbackProxy::start("127.0.0.1:0").unwrap();
        let mut c = Client::new(CLIENT_PRIVATE_KEY, proxy.local_addr);

        // App -> 10.7.0.1:62078 (SYN). iOS must receive it as 10.7.0.1:50000 -> 10.7.0.0:62078.
        let syn = c.roundtrip(&tcp(APP, DEV, 0x02, b"")).expect("SYN reflected");
        assert_eq!((&syn[12..16], &syn[16..20]), (&[10, 7, 0, 1][..], &[10, 7, 0, 0][..]));
        assert_eq!((port(&syn, 0), port(&syn, 2)), (50000, 62078));
        assert!(valid(&syn), "checksums survive the swap");

        // lockdownd (10.7.0.0:62078) answers to 10.7.0.1:50000; the app must see 10.7.0.1:62078 -> 10.7.0.0:50000.
        let synack = c.roundtrip(&tcp(LOCKDOWND, APP_SEEN, 0x12, b"")).expect("SYN-ACK reflected");
        assert_eq!((&synack[12..16], &synack[16..20]), (&[10, 7, 0, 1][..], &[10, 7, 0, 0][..]));
        assert_eq!((port(&synack, 0), port(&synack, 2)), (62078, 50000));
        assert!(valid(&synack));

        // Data both ways.
        let req = c.roundtrip(&tcp(APP, DEV, 0x18, b"<plist>QueryType</plist>")).unwrap();
        assert_eq!(&req[40..], b"<plist>QueryType</plist>");
        assert!(valid(&req));
        let resp = c.roundtrip(&tcp(LOCKDOWND, APP_SEEN, 0x18, b"<plist>com.apple.mobile.lockdown</plist>")).unwrap();
        assert_eq!(&resp[40..], b"<plist>com.apple.mobile.lockdown</plist>");

        let st = proxy.status();
        assert!(st.handshakes >= 1, "{st:?}");
        assert_eq!(st.swapped, 4);
        assert_eq!(st.dropped, 0);
        assert_eq!(st.seconds_since_handshake, Some(0));
        proxy.stop();
    }

    #[test]
    fn wrong_source_is_dropped_and_reported() {
        let proxy = LoopbackProxy::start("127.0.0.1:0").unwrap();
        let mut c = Client::new(CLIENT_PRIVATE_KEY, proxy.local_addr);
        assert!(c.roundtrip(&tcp(([10, 9, 0, 2], 1), DEV, 0x02, b"")).is_none());
        let st = proxy.status();
        assert!(st.dropped >= 1, "{st:?}");
        assert!(st.last_dropped.unwrap().starts_with("10.9.0.2 -> 10.7.0.1"));
        proxy.stop();
    }

    /// The app (and so the proxy) restarted while the WireGuard app kept its
    /// session: the new proxy must start a handshake itself.
    #[test]
    fn recovers_after_proxy_restart() {
        let first = LoopbackProxy::start("127.0.0.1:0").unwrap();
        let addr = first.local_addr;
        let mut c = Client::new(CLIENT_PRIVATE_KEY, addr);
        assert!(c.roundtrip(&tcp(APP, DEV, 0x02, b"")).is_some());
        first.stop();

        let second = LoopbackProxy::start(&addr.to_string()).unwrap();
        let again = c.roundtrip(&tcp(APP, DEV, 0x02, b"")).expect("works again without the client re-handshaking first");
        assert_eq!(&again[16..20], &[10, 7, 0, 0]);
        let st = second.status();
        assert!(st.initiations_sent >= 1, "{st:?}");
        assert!(st.handshakes >= 1, "{st:?}");
        second.stop();
    }

    #[test]
    fn wrong_keys_are_reported() {
        let proxy = LoopbackProxy::start("127.0.0.1:0").unwrap();
        let other = BASE64_STANDARD.encode([7u8; 32]);
        let mut c = Client::new(&other, proxy.local_addr);
        assert!(c.roundtrip(&tcp(APP, DEV, 0x02, b"")).is_none());
        let st = proxy.status();
        assert!(st.datagrams >= 1);
        assert_eq!(st.handshakes, 0);
        assert!(st.handshake_failures >= 1, "{st:?}");
        assert!(st.last_error.unwrap().contains("keys"));
        proxy.stop();
    }

    #[test]
    fn probe_and_liveness() {
        let proxy = LoopbackProxy::start("127.0.0.1:0").unwrap();
        let addr = proxy.local_addr;
        assert!(proxy.is_alive(Duration::from_millis(500)));
        assert_eq!(proxy.status().datagrams, 0, "probes aren't WireGuard traffic");
        proxy.stop();
        assert!(!probe(addr, Duration::from_millis(200)));
    }
}
