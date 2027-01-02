//! Local network discovery, TCP stream framing and device name lookup.
//!
//! Discovery is the same unauthenticated HTTP-style probe used by the iOS and
//! Windows clients. It only finds a listener and its display name; it never
//! authorizes a transfer. Every real connection still runs Noise XX and the
//! SAS confirmation from `ecosys-core`.

use std::ffi::CStr;
use std::io::{Read, Write};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpListener, TcpStream};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub const LAN_PORT: u16 = 53318;
pub const DISCOVERY_REQUEST: &[u8] =
    b"GET /ecosys/info HTTP/1.0\r\nHost: ecosys.local\r\nUser-Agent: Ecosys-LAN/1\r\n\r\n";
pub const PROBE_TIMEOUT: Duration = Duration::from_millis(450);
pub const MAX_PROBES_IN_FLIGHT: usize = 48;
const MAX_PROBE_RESPONSE: usize = 16 * 1024;

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Device {
    pub name: String,
    pub platform: String,
    pub host: String,
    pub port: u16,
}

impl Device {
    pub fn address(&self) -> String {
        format!("{}:{}", self.host, self.port)
    }
}

/// Bind the LAN listener. `reuseaddr` lets a restart or a second CLI instance
/// bind after a previous listener exited.
pub fn bind_listener(port: u16) -> std::io::Result<TcpListener> {
    let address = SocketAddr::from(([0, 0, 0, 0], port));
    let listener = TcpListener::bind(address)?;
    Ok(listener)
}

fn configure_stream(stream: &TcpStream) -> std::io::Result<()> {
    stream.set_nodelay(true)
}

/// Two-byte big-endian length framed TCP stream shared with the iOS and
/// Windows LAN clients.
pub struct FramedStream {
    stream: TcpStream,
}

impl FramedStream {
    pub fn new(stream: TcpStream) -> std::io::Result<Self> {
        configure_stream(&stream)?;
        Ok(Self { stream })
    }

    pub fn peer_addr(&self) -> Option<SocketAddr> {
        self.stream.peer_addr().ok()
    }

    pub fn set_read_timeout(&self, timeout: Option<Duration>) {
        let _ = self.stream.set_read_timeout(timeout);
    }

    pub fn set_write_timeout(&self, timeout: Option<Duration>) {
        let _ = self.stream.set_write_timeout(timeout);
    }

    /// Frame and send one Noise handshake or confirmation message.
    pub fn write_message(&mut self, payload: &[u8]) -> std::io::Result<()> {
        let framed = ecosys_core::frame::encode(payload)
            .map_err(|error| std::io::Error::new(std::io::ErrorKind::InvalidInput, error.to_string()))?;
        self.write_raw(&framed)
    }

    /// Send already framed bytes (for example `SecureSession::encrypt_frame`).
    pub fn write_raw(&mut self, bytes: &[u8]) -> std::io::Result<()> {
        self.stream.write_all(bytes)?;
        self.stream.flush()
    }

    /// Read one complete frame (two-byte prefix plus payload).
    pub fn read_raw(&mut self) -> std::io::Result<Vec<u8>> {
        let mut header = [0u8; 2];
        self.stream.read_exact(&mut header)?;
        let length = u16::from_be_bytes(header) as usize;
        if length == 0 {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidData,
                "zero-length frame",
            ));
        }
        let mut frame = Vec::with_capacity(2 + length);
        frame.extend_from_slice(&header);
        frame.resize(2 + length, 0);
        self.stream.read_exact(&mut frame[2..])?;
        Ok(frame)
    }

    /// Read one frame and return only its payload.
    pub fn read_message(&mut self) -> std::io::Result<Vec<u8>> {
        let frame = self.read_raw()?;
        let payload = ecosys_core::frame::decode(&frame)
            .map_err(|error| std::io::Error::new(std::io::ErrorKind::InvalidData, error.to_string()))?;
        Ok(payload.to_vec())
    }
}

/// Send the discovery probe to one host and parse the answer.
pub fn probe_host(host: &str, port: u16, timeout: Duration) -> Option<Device> {
    let ip: IpAddr = host.parse().ok()?;
    let address = SocketAddr::new(ip, port);
    let mut stream = TcpStream::connect_timeout(&address, timeout).ok()?;
    let _ = stream.set_read_timeout(Some(timeout + Duration::from_millis(400)));
    let _ = stream.set_write_timeout(Some(timeout));
    stream.write_all(DISCOVERY_REQUEST).ok()?;
    stream.flush().ok()?;

    let mut buffer = Vec::with_capacity(1024);
    let mut chunk = [0u8; 1024];
    while buffer.len() < MAX_PROBE_RESPONSE {
        match stream.read(&mut chunk) {
            Ok(0) => break,
            Ok(read) => buffer.extend_from_slice(&chunk[..read]),
            Err(_) => break,
        }
    }
    parse_probe_response(&buffer, host)
}

/// Parse one HTTP-style discovery response. The probe carries no trust.
pub fn parse_probe_response(response: &[u8], host: &str) -> Option<Device> {
    let text = std::str::from_utf8(response).ok()?;
    let header_end = text.find("\r\n\r\n")?;
    let (header, body) = text.split_at(header_end);
    let status = header.lines().next()?;
    if !status.starts_with("HTTP/1.") || !status.contains(" 200") {
        return None;
    }
    let value: serde_json::Value = serde_json::from_str(body.trim_start_matches("\r\n")).ok()?;
    if value.get("service")?.as_str()? != "ecosys-lan" {
        return None;
    }
    if value.get("version")?.as_u64()? != 1 {
        return None;
    }
    let name = value.get("name")?.as_str()?.trim();
    if name.is_empty() || name.len() > 256 {
        return None;
    }
    let platform = value.get("platform").and_then(|v| v.as_str()).unwrap_or("unknown");
    let port = value.get("port").and_then(|v| v.as_u64()).unwrap_or(LAN_PORT as u64);
    if port == 0 || port > u16::MAX as u64 {
        return None;
    }
    Some(Device {
        name: sanitize_name(name),
        platform: platform.chars().filter(|c| !c.is_control()).take(16).collect(),
        host: host.to_string(),
        port: port as u16,
    })
}

/// Display-only name sanitation: strip control characters and bound to 64
/// UTF-8 bytes, matching the discovery documents of the native clients.
pub fn sanitize_name(raw: &str) -> String {
    let cleaned: String = raw.chars().filter(|c| !c.is_control()).collect();
    let trimmed = cleaned.trim();
    let mut out = String::new();
    for character in trimmed.chars() {
        if out.len() + character.len_utf8() > 64 {
            break;
        }
        out.push(character);
    }
    if out.is_empty() {
        "Ecosys-Gerät".to_string()
    } else {
        out
    }
}

/// Find listening Ecosys devices in the local IPv4 networks.
///
/// Each non-loopback IPv4 interface contributes at most 254 hosts of its
/// subnet. Hosts are probed in parallel with a short timeout.
pub fn discover(port: u16, own_ip: Option<Ipv4Addr>, own_port: u16) -> Vec<Device> {
    let hosts = local_ipv4_hosts();
    let mut candidates: Vec<Ipv4Addr> = Vec::new();
    for host in hosts {
        if Some(host) == own_ip && port == own_port {
            continue;
        }
        if !candidates.contains(&host) {
            candidates.push(host);
        }
    }
    if candidates.is_empty() {
        return Vec::new();
    }

    let found: Arc<Mutex<Vec<Device>>> = Arc::new(Mutex::new(Vec::new()));
    let next = Arc::new(Mutex::new(candidates.into_iter()));
    let worker_count = MAX_PROBES_IN_FLIGHT.min(254);
    std::thread::scope(|scope| {
        for _ in 0..worker_count {
            let found = Arc::clone(&found);
            let next = Arc::clone(&next);
            scope.spawn(move || loop {
                let host = {
                    let mut guard = next.lock().unwrap();
                    guard.next()
                };
                let Some(ip) = host else { break };
                let host_text = ip.to_string();
                if let Some(device) = probe_host(&host_text, port, PROBE_TIMEOUT) {
                    if let Ok(mut list) = found.lock() {
                        if !list.iter().any(|item| item.host == device.host && item.port == device.port) {
                            list.push(device);
                        }
                    }
                }
            });
        }
    });

    let mut devices = found.lock().map(|list| list.clone()).unwrap_or_default();
    devices.sort_by(|left, right| left.name.to_lowercase().cmp(&right.name.to_lowercase()));
    devices
}

/// Probe the given host once to display its name (used on inbound connections
/// where the initiator has not sent its encrypted hello yet).
pub fn lookup_name(ip: IpAddr, port: u16) -> Option<Device> {
    probe_host(&ip.to_string(), port, Duration::from_millis(350))
}

/// Enumerate local IPv4 candidate hosts.
pub fn local_ipv4_hosts() -> Vec<Ipv4Addr> {
    let interfaces = local_ipv4_interfaces();
    // Prefer physical Wi-Fi/Ethernet interfaces over tunnels/bridges.
    let preferred: Vec<_> = interfaces
        .iter()
        .filter(|(name, _, _)| is_preferred_interface(name))
        .cloned()
        .collect();
    let chosen = if preferred.is_empty() { interfaces } else { preferred };

    let mut hosts = Vec::new();
    for (_, ip, mask) in chosen.into_iter().take(4) {
        let ip_value = u32::from(ip);
        let mask_value = u32::from(mask);
        if mask_value == 0 {
            continue;
        }
        let network = ip_value & mask_value;
        let broadcast = network | !mask_value;
        let mut start = network.saturating_add(1);
        let mut end = broadcast.saturating_sub(1);
        if end < start || end.saturating_sub(start) > 254 {
            // Bound large subnets to the /24 around the local address.
            let base = ip_value & 0xffff_ff00;
            start = base.max(1);
            end = (base | 0xff).saturating_sub(1);
        }
        let mut count = 0u32;
        let mut cursor = start;
        while cursor <= end && count < 254 {
            let candidate = Ipv4Addr::from(cursor);
            if candidate != ip && !candidate.is_loopback() && !candidate.is_unspecified() {
                hosts.push(candidate);
            }
            count += 1;
            cursor = match cursor.checked_add(1) {
                Some(next) => next,
                None => break,
            };
        }
    }
    hosts
}

fn is_preferred_interface(name: &str) -> bool {
    ["en", "eth", "wlan", "wl", "wifi"]
        .iter()
        .any(|prefix| name.starts_with(prefix))
}

fn is_skipped_interface(name: &str) -> bool {
    ["utun", "awdl", "llw", "bridge", "docker", "veth", "virbr", "vmnet", "tun", "tap", "lo"]
        .iter()
        .any(|prefix| name.starts_with(prefix))
}

/// Read IPv4 addresses and netmasks from the operating system.
#[cfg(unix)]
fn local_ipv4_interfaces() -> Vec<(String, Ipv4Addr, Ipv4Addr)> {
    let mut results = Vec::new();
    unsafe {
        let mut list: *mut libc::ifaddrs = std::ptr::null_mut();
        if libc::getifaddrs(&mut list) != 0 || list.is_null() {
            return results;
        }
        let mut cursor = list;
        while !cursor.is_null() {
            let entry = &*cursor;
            cursor = entry.ifa_next;
            if entry.ifa_addr.is_null() || entry.ifa_netmask.is_null() {
                continue;
            }
            let flags = entry.ifa_flags as u32;
            if flags & (libc::IFF_UP as u32) == 0 || flags & (libc::IFF_LOOPBACK as u32) != 0 {
                continue;
            }
            let family = (*entry.ifa_addr).sa_family as i32;
            if family != libc::AF_INET as i32 {
                continue;
            }
            let name = CStr::from_ptr(entry.ifa_name).to_string_lossy().into_owned();
            if is_skipped_interface(&name) {
                continue;
            }
            let address = &*(entry.ifa_addr as *const libc::sockaddr_in);
            let mask = &*(entry.ifa_netmask as *const libc::sockaddr_in);
            let ip = Ipv4Addr::from(address.sin_addr.s_addr.to_ne_bytes());
            let netmask = Ipv4Addr::from(mask.sin_addr.s_addr.to_ne_bytes());
            if ip.is_loopback() || ip.is_link_local() || ip.is_unspecified() {
                continue;
            }
            results.push((name, ip, netmask));
        }
        libc::freeifaddrs(list);
    }
    results
}

#[cfg(not(unix))]
fn local_ipv4_interfaces() -> Vec<(String, Ipv4Addr, Ipv4Addr)> {
    Vec::new()
}

/// Best-effort local IPv4 address for excluding our own listener from scans.
pub fn own_ipv4() -> Option<Ipv4Addr> {
    local_ipv4_interfaces().into_iter().next().map(|(_, ip, _)| ip)
}

/// True when `started` is older than `timeout`.
pub fn elapsed_since(started: Instant, timeout: Duration) -> bool {
    started.elapsed() > timeout
}

#[allow(dead_code)]
pub fn make_stream(stream: TcpStream) -> std::io::Result<FramedStream> {
    FramedStream::new(stream)
}
