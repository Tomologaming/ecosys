//! LAN discovery compatible with Ecosys for Windows and iOS.
//!
//! A short HTTP-style probe `GET /ecosys/info HTTP/1.0` is sent to TCP port
//! 53318 on each address of the local IPv4 /24. Discovery is unauthenticated
//! metadata only; every real connection still runs Noise XX/SAS.

use std::io::{Read, Write};
use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::{json, Value};

use crate::identity::sanitize_name;

pub const LAN_PORT: u16 = 53318;
pub const SERVICE: &str = "ecosys-lan";
pub const PLATFORM: &str = "linux";
pub const DISCOVERY_REQUEST: &[u8] =
    b"GET /ecosys/info HTTP/1.0\r\nHost: ecosys.local\r\nUser-Agent: Ecosys-LAN/1\r\n\r\n";
pub const PROBE_TIMEOUT: Duration = Duration::from_millis(450);
pub const MAX_PROBE_RESPONSE_BYTES: usize = 16 * 1024;
const MAX_CONCURRENT_PROBES: usize = 48;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DiscoveredDevice {
    pub name: String,
    pub platform: String,
    pub host: String,
    pub port: u16,
}

impl DiscoveredDevice {
    pub fn address(&self) -> String {
        format!("{}:{}", self.host, self.port)
    }
}

pub fn info_body(name: &str, port: u16) -> Vec<u8> {
    let value = json!({
        "service": SERVICE,
        "version": 1,
        "name": sanitize_name(name),
        "platform": PLATFORM,
        "port": port,
    });
    serde_json::to_vec(&value).unwrap_or_default()
}

pub fn info_response(name: &str, port: u16) -> Vec<u8> {
    let body = info_body(name, port);
    let header = format!(
        "HTTP/1.0 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    let mut response = header.into_bytes();
    response.extend_from_slice(&body);
    response
}

/// Returns `None` while the response is still incomplete or invalid.
pub fn parse_info_response(data: &[u8], host: &str) -> Option<DiscoveredDevice> {
    let separator = b"\r\n\r\n";
    let header_end = data.windows(separator.len()).position(|window| window == separator)?;
    let header = std::str::from_utf8(&data[..header_end]).ok()?;
    let mut lines = header.split("\r\n");
    let status = lines.next()?;
    if !status.starts_with("HTTP/1.") || !status.contains(" 200") {
        return None;
    }
    let mut content_length: Option<usize> = None;
    for line in lines {
        let Some((key, value)) = line.split_once(':') else { continue; };
        if key.trim().eq_ignore_ascii_case("content-length") {
            content_length = value.trim().parse().ok();
        }
    }
    let body = &data[header_end + separator.len()..];
    let bound = match content_length {
        Some(length) => {
            if length > MAX_PROBE_RESPONSE_BYTES || body.len() < length {
                return None;
            }
            length
        }
        None => body.len().min(MAX_PROBE_RESPONSE_BYTES),
    };
    let body = &body[..bound];
    if body.is_empty() {
        return None;
    }
    let document: Value = serde_json::from_slice(body).ok()?;
    if document.get("service")?.as_str()? != SERVICE
        || document.get("version")?.as_u64()? != 1
    {
        return None;
    }
    let port_value = document.get("port")?.as_u64()?;
    let port = u16::try_from(port_value).ok()?;
    if port == 0 {
        return None;
    }
    let name = document
        .get("name")
        .and_then(Value::as_str)
        .map(sanitize_name)
        .unwrap_or_else(|| "Ecosys-Gerät".to_owned());
    let platform = document
        .get("platform")
        .and_then(Value::as_str)
        .map(sanitize_name)
        .unwrap_or_else(|| "unbekannt".to_owned());
    Some(DiscoveredDevice { name, platform, host: host.to_owned(), port })
}

/// Enumerates the local IPv4 /24 neighbors (at most 254) using `getifaddrs`.
pub fn local_subnet_hosts() -> Vec<Ipv4Addr> {
    let mut interfaces: Vec<(String, Ipv4Addr, Ipv4Addr)> = Vec::new();
    unsafe {
        let mut head: *mut libc::ifaddrs = std::ptr::null_mut();
        if libc::getifaddrs(&mut head) != 0 || head.is_null() {
            return Vec::new();
        }
        let mut cursor = head;
        while !cursor.is_null() {
            let entry = &*cursor;
            cursor = entry.ifa_next;
            if entry.ifa_addr.is_null() || entry.ifa_netmask.is_null() {
                continue;
            }
            let flags = entry.ifa_flags as i32;
            if flags & libc::IFF_UP == 0 || flags & libc::IFF_LOOPBACK != 0 {
                continue;
            }
            if entry.ifa_addr.read().sa_family as i32 != libc::AF_INET {
                continue;
            }
            let name = std::ffi::CStr::from_ptr(entry.ifa_name)
                .to_string_lossy()
                .into_owned();
            let address = ipv4_from_sockaddr(entry.ifa_addr as *const libc::sockaddr);
            let mask = ipv4_from_sockaddr(entry.ifa_netmask as *const libc::sockaddr);
            let (Some(address), Some(mask)) = (address, mask) else { continue; };
            if address.is_link_local() || address.is_loopback() {
                continue;
            }
            interfaces.push((name, address, mask));
        }
        libc::freeifaddrs(head);
    }

    let is_virtual = |name: &str| {
        name.starts_with("docker")
            || name.starts_with("virbr")
            || name.starts_with("br-")
            || name.starts_with("veth")
            || name.starts_with("tun")
            || name.starts_with("tap")
            || name.starts_with("utun")
            || name.starts_with("awdl")
            || name.starts_with("llw")
            || name.starts_with("bridge")
    };
    let usable: Vec<_> = interfaces
        .iter()
        .filter(|(name, _, _)| !is_virtual(name))
        .cloned()
        .collect();
    let preferred: Vec<_> = usable
        .iter()
        .filter(|(name, _, _)| {
            name.starts_with("en") || name.starts_with("eth") || name.starts_with("wl")
        })
        .cloned()
        .collect();
    let chosen = if preferred.is_empty() { usable } else { preferred };

    let mut hosts = Vec::new();
    for (_, address, mask) in chosen.into_iter().take(2) {
        let ip = u32::from(address);
        let mask_bits = u32::from(mask);
        if mask_bits == 0 {
            continue;
        }
        let network = ip & mask_bits;
        let broadcast = network | !mask_bits;
        let (mut start, mut end) = (network.saturating_add(1), broadcast.saturating_sub(1));
        if end < start {
            continue;
        }
        // Cap at the caller's /24 so large subnets do not explode the scan.
        if u64::from(end) - u64::from(start) > 253 {
            let base = ip & 0xFFFF_FF00;
            start = base + 1;
            end = base + 254;
        }
        let mut candidate = start;
        while candidate <= end {
            if candidate != ip && candidate != network && candidate != broadcast {
                let host = Ipv4Addr::from(candidate);
                if !hosts.contains(&host) {
                    hosts.push(host);
                }
                if hosts.len() >= 254 {
                    return hosts;
                }
            }
            if candidate == u32::MAX {
                break;
            }
            candidate += 1;
        }
    }
    hosts
}

unsafe fn ipv4_from_sockaddr(pointer: *const libc::sockaddr) -> Option<Ipv4Addr> {
    if pointer.is_null() {
        return None;
    }
    let address = &*(pointer as *const libc::sockaddr_in);
    if address.sin_family as i32 != libc::AF_INET {
        return None;
    }
    Some(Ipv4Addr::from(u32::from_be(address.sin_addr.s_addr)))
}

/// Probes one host and returns its discovery document if it is an Ecosys
/// listener. Any error or malformed response yields `None`.
pub fn probe(host: Ipv4Addr, port: u16, timeout: Duration) -> Option<DiscoveredDevice> {
    let address = SocketAddr::from((host, port));
    let mut stream = TcpStream::connect_timeout(&address, timeout).ok()?;
    stream.set_read_timeout(Some(timeout)).ok()?;
    stream.set_write_timeout(Some(timeout)).ok()?;
    stream.write_all(DISCOVERY_REQUEST).ok()?;
    let mut buffer = Vec::new();
    let mut chunk = [0u8; 2048];
    loop {
        match stream.read(&mut chunk) {
            Ok(0) => break,
            Ok(count) => {
                buffer.extend_from_slice(&chunk[..count]);
                if buffer.len() > MAX_PROBE_RESPONSE_BYTES {
                    return None;
                }
                if let Some(device) = parse_info_response(&buffer, &host.to_string()) {
                    return Some(device);
                }
            }
            Err(_) => break,
        }
    }
    parse_info_response(&buffer, &host.to_string())
}

/// Scans the local subnet in parallel and returns devices sorted by name.
pub fn scan(port: u16, timeout: Duration) -> Vec<DiscoveredDevice> {
    let hosts = local_subnet_hosts();
    if hosts.is_empty() {
        return Vec::new();
    }
    let cursor = Arc::new(AtomicUsize::new(0));
    let found = Arc::new(Mutex::new(Vec::<DiscoveredDevice>::new()));
    let workers = hosts.len().min(MAX_CONCURRENT_PROBES);
    let mut threads = Vec::with_capacity(workers);
    for _ in 0..workers {
        let hosts = hosts.clone();
        let cursor = Arc::clone(&cursor);
        let found = Arc::clone(&found);
        threads.push(std::thread::spawn(move || loop {
            let index = cursor.fetch_add(1, Ordering::SeqCst);
            let Some(host) = hosts.get(index).copied() else { break; };
            if let Some(device) = probe(host, port, timeout) {
                let mut guard = found.lock().unwrap();
                if !guard
                    .iter()
                    .any(|item| item.host == device.host && item.port == device.port)
                {
                    guard.push(device);
                }
            }
        }));
    }
    for thread in threads {
        let _ = thread.join();
    }
    let mut devices = Arc::try_unwrap(found)
        .map(|mutex| mutex.into_inner().unwrap_or_default())
        .unwrap_or_default();
    devices.sort_by(|left, right| left.name.to_lowercase().cmp(&right.name.to_lowercase()));
    devices
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn info_response_round_trips_through_parser() {
        let response = info_response("Momos Linux-PC", 53318);
        let parsed = parse_info_response(&response, "192.168.1.20").unwrap();
        assert_eq!(parsed.name, "Momos Linux-PC");
        assert_eq!(parsed.platform, "linux");
        assert_eq!(parsed.host, "192.168.1.20");
        assert_eq!(parsed.port, 53318);
    }

    #[test]
    fn parser_waits_for_complete_response_and_rejects_wrong_service() {
        let response = info_response("Laptop", 53318);
        assert!(parse_info_response(&response[..response.len() - 3], "10.0.0.2").is_none());
        let mut forged = response.clone();
        let position = String::from_utf8_lossy(&forged).find("ecosys-lan").unwrap();
        forged[position..position + 10].copy_from_slice(b"other-lann");
        assert!(parse_info_response(&forged, "10.0.0.2").is_none());
        assert!(parse_info_response(b"HTTP/1.0 404 Not Found\r\n\r\n{}", "10.0.0.2").is_none());
    }

    #[test]
    fn probe_finds_a_listening_loopback_server() {
        // A minimal fake listener on an ephemeral port answers the probe.
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut request = Vec::new();
            let mut byte = [0u8; 1];
            while !request.ends_with(b"\r\n\r\n") {
                if stream.read(&mut byte).unwrap_or(0) == 0 {
                    break;
                }
                request.push(byte[0]);
            }
            stream.write_all(&info_response("Testgerät", port)).unwrap();
        });
        let device = probe(Ipv4Addr::LOCALHOST, port, Duration::from_secs(2)).unwrap();
        assert_eq!(device.name, "Testgerät");
        assert_eq!(device.port, port);
        server.join().unwrap();
    }
}
