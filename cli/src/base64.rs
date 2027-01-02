//! Strict standard Base64 (RFC 4648 with padding) decoder for `file.chunk`.

const INVALID: u8 = 0xFF;

fn value(byte: u8) -> u8 {
    match byte {
        b'A'..=b'Z' => byte - b'A',
        b'a'..=b'z' => byte - b'a' + 26,
        b'0'..=b'9' => byte - b'0' + 52,
        b'+' => 62,
        b'/' => 63,
        _ => INVALID,
    }
}

/// Decode standard padded Base64. Rejects any non-alphabet byte, bad padding
/// and lengths that are not a multiple of four.
pub fn decode(input: &str) -> Result<Vec<u8>, ()> {
    let bytes = input.as_bytes();
    if bytes.is_empty() || bytes.len() % 4 != 0 {
        return Err(());
    }
    let mut output = Vec::with_capacity(bytes.len() / 4 * 3);
    for (index, block) in bytes.chunks(4).enumerate() {
        let last_block = index + 1 == bytes.len() / 4;
        let a = value(block[0]);
        let b = value(block[1]);
        if a == INVALID || b == INVALID {
            return Err(());
        }
        let pad_c = block[2] == b'=';
        let pad_d = block[3] == b'=';
        if (pad_c || pad_d) && !last_block {
            return Err(());
        }
        if pad_c && !pad_d {
            return Err(());
        }
        let c = if pad_c { 0 } else { value(block[2]) };
        let d = if pad_d { 0 } else { value(block[3]) };
        if c == INVALID || d == INVALID {
            return Err(());
        }
        let triple = ((a as u32) << 18) | ((b as u32) << 12) | ((c as u32) << 6) | d as u32;
        output.push(((triple >> 16) & 0xFF) as u8);
        if !pad_c {
            output.push(((triple >> 8) & 0xFF) as u8);
        }
        if !pad_d {
            output.push((triple & 0xFF) as u8);
        }
        // Reject non-canonical padding bits.
        if pad_c && (b & 0x0F) != 0 {
            return Err(());
        }
        if pad_d && !pad_c && (c & 0x03) != 0 {
            return Err(());
        }
    }
    Ok(output)
}
