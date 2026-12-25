//! GIF cleaning: keeps the frames, color tables, and loop count.

use super::{CleanError, CleanedImage};

/// Cleans a GIF by walking its blocks.
pub(super) fn clean(input: &[u8]) -> Result<CleanedImage, CleanError> {
    if input.len() < 13 || (&input[..6] != b"GIF87a" && &input[..6] != b"GIF89a") {
        return Err(CleanError::NotCleanable);
    }
    let mut out = Vec::with_capacity(input.len());
    out.extend_from_slice(&input[..13]);
    let packed = input[10];
    let mut pos = 13usize;
    if packed & 0x80 != 0 {
        let table_len = 3usize
            .checked_shl(u32::from(packed & 0x07) + 1)
            .ok_or(CleanError::NotCleanable)?;
        let end = pos
            .checked_add(table_len)
            .filter(|&end| end <= input.len())
            .ok_or(CleanError::NotCleanable)?;
        out.extend_from_slice(&input[pos..end]);
        pos = end;
    }
    loop {
        let block = *input.get(pos).ok_or(CleanError::NotCleanable)?;
        match block {
            0x3B => {
                out.push(0x3B);
                break;
            }
            0x2C => {
                let start = pos;
                if pos.checked_add(10).is_none_or(|end| end > input.len()) {
                    return Err(CleanError::NotCleanable);
                }
                let image_packed = input[pos + 9];
                pos += 10;
                if image_packed & 0x80 != 0 {
                    let table_len = 3usize
                        .checked_shl(u32::from(image_packed & 0x07) + 1)
                        .ok_or(CleanError::NotCleanable)?;
                    pos = pos
                        .checked_add(table_len)
                        .filter(|&end| end <= input.len())
                        .ok_or(CleanError::NotCleanable)?;
                }
                if pos >= input.len() {
                    return Err(CleanError::NotCleanable);
                }
                pos += 1;
                pos = skip_sub_blocks(input, pos)?;
                out.extend_from_slice(&input[start..pos]);
            }
            0x21 => {
                let label = *input.get(pos + 1).ok_or(CleanError::NotCleanable)?;
                let start = pos;
                pos += 2;
                match label {
                    0xF9 => {
                        pos = skip_sub_blocks(input, pos)?;
                        out.extend_from_slice(&input[start..pos]);
                    }
                    0xFF => {
                        let (next, extension) = read_application_extension(input, pos)?;
                        if let Some(extension) = extension {
                            out.extend_from_slice(&extension);
                        }
                        pos = next;
                    }
                    _ => {
                        pos = skip_sub_blocks(input, pos)?;
                    }
                }
            }
            _ => return Err(CleanError::NotCleanable),
        }
    }
    Ok(CleanedImage {
        bytes: out,
        animated: true,
        orientation: 1,
    })
}

fn skip_sub_blocks(input: &[u8], mut pos: usize) -> Result<usize, CleanError> {
    loop {
        let len = usize::from(*input.get(pos).ok_or(CleanError::NotCleanable)?);
        pos += 1;
        if len == 0 {
            return Ok(pos);
        }
        pos = pos
            .checked_add(len)
            .filter(|&end| end <= input.len())
            .ok_or(CleanError::NotCleanable)?;
    }
}

/// Reads an application extension. Returns where it ends and, for the loop extension, the block
/// to write back with only its loop sub-block.
fn read_application_extension(
    input: &[u8],
    pos: usize,
) -> Result<(usize, Option<Vec<u8>>), CleanError> {
    let block_len = usize::from(*input.get(pos).ok_or(CleanError::NotCleanable)?);
    let id_start = pos + 1;
    let mut cursor = id_start
        .checked_add(block_len)
        .filter(|&end| end <= input.len())
        .ok_or(CleanError::NotCleanable)?;
    let id = &input[id_start..cursor];
    let recognized =
        block_len == 11 && (id == b"NETSCAPE2.0".as_slice() || id == b"ANIMEXTS1.0".as_slice());
    let mut loop_block: Option<&[u8]> = None;
    loop {
        let len = usize::from(*input.get(cursor).ok_or(CleanError::NotCleanable)?);
        let data_start = cursor + 1;
        if len == 0 {
            cursor = data_start;
            break;
        }
        let end = data_start
            .checked_add(len)
            .filter(|&end| end <= input.len())
            .ok_or(CleanError::NotCleanable)?;
        if recognized && loop_block.is_none() && len == 3 && input[data_start] == 0x01 {
            loop_block = Some(&input[cursor..end]);
        }
        cursor = end;
    }
    let extension = loop_block.map(|sub_block| {
        let mut out = Vec::with_capacity(2 + 1 + 11 + sub_block.len() + 1);
        out.extend_from_slice(&[0x21, 0xFF, 0x0B]);
        out.extend_from_slice(id);
        out.extend_from_slice(sub_block);
        out.push(0x00);
        out
    });
    Ok((cursor, extension))
}
