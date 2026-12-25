//! JPEG cleaning: keeps the picture, its color profile, and the rotation.

use img_parts::jpeg::{Jpeg, markers};
use img_parts::{Bytes, ImageEXIF};

use super::{CleanError, CleanedImage, orientation_only_exif, read_orientation};

/// Cleans a JPEG.
pub(super) fn clean(input: &[u8]) -> Result<CleanedImage, CleanError> {
    let end = eoi_end(input).ok_or(CleanError::NotCleanable)?;
    let mut jpeg = Jpeg::from_bytes(Bytes::copy_from_slice(&input[..end]))
        .map_err(|_| CleanError::NotCleanable)?;
    let orientation = jpeg.exif().map_or(1, |tiff| read_orientation(&tiff));
    jpeg.segments_mut()
        .retain(|segment| keep_segment(segment.marker(), segment.contents()));
    if orientation != 1 {
        jpeg.set_exif(Some(Bytes::from(orientation_only_exif(orientation))));
    }
    let bytes = jpeg.encoder().bytes().to_vec();
    Ok(CleanedImage {
        bytes,
        animated: false,
        orientation,
    })
}

fn keep_segment(marker: u8, contents: &[u8]) -> bool {
    if marker == markers::COM {
        return false;
    }
    if (0xE0..=0xEF).contains(&marker) {
        return match marker {
            markers::APP0 => contents.starts_with(b"JFIF\0"),
            markers::APP2 => contents.starts_with(b"ICC_PROFILE\0"),
            markers::APP14 => true,
            _ => false,
        };
    }
    true
}

/// Returns the end of the image at its EOI marker, or `None` when the file is truncated.
///
/// Progressive JPEGs put more marker segments between scans, so the walker follows them until
/// the EOI marker. Anything after EOI is not part of the returned range.
fn eoi_end(input: &[u8]) -> Option<usize> {
    if input.len() < 2 || input[0] != 0xFF || input[1] != markers::SOI {
        return None;
    }
    let mut pos = 2usize;
    let mut in_entropy = false;
    loop {
        if in_entropy {
            let rest = input.get(pos..)?;
            let ff = rest.iter().position(|&byte| byte == 0xFF)?;
            pos = pos.checked_add(ff)?.checked_add(1)?;
            while input.get(pos) == Some(&0xFF) {
                pos = pos.checked_add(1)?;
            }
            let code = *input.get(pos)?;
            pos = pos.checked_add(1)?;
            match code {
                0x00 | 0x01 | 0xD0..=0xD7 => {}
                0xD9 => return Some(pos),
                other => {
                    in_entropy = false;
                    let len = read_length(input, pos)?;
                    pos = pos.checked_add(len)?;
                    if pos > input.len() {
                        return None;
                    }
                    if other == markers::SOS {
                        in_entropy = true;
                    }
                }
            }
            continue;
        }
        if *input.get(pos)? != 0xFF {
            return None;
        }
        while input.get(pos) == Some(&0xFF) {
            pos = pos.checked_add(1)?;
        }
        let marker = *input.get(pos)?;
        pos = pos.checked_add(1)?;
        match marker {
            0x00 => return None,
            markers::SOI | 0x01 | 0xD0..=0xD7 => {}
            markers::EOI => return Some(pos),
            _ => {
                let len = read_length(input, pos)?;
                pos = pos.checked_add(len)?;
                if pos > input.len() {
                    return None;
                }
                if marker == markers::SOS {
                    in_entropy = true;
                }
            }
        }
    }
}

fn read_length(input: &[u8], pos: usize) -> Option<usize> {
    let raw: [u8; 2] = input.get(pos..pos.checked_add(2)?)?.try_into().ok()?;
    let len = usize::from(u16::from_be_bytes(raw));
    (len >= 2).then_some(len)
}
