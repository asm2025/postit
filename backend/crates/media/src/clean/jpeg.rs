//! JPEG cleaning: keeps the picture, its color profile, and the rotation.

use std::ops::Range;

use img_parts::jpeg::{Jpeg, markers};
use img_parts::{Bytes, ImageEXIF};

use super::{CleanError, CleanedImage, orientation_only_exif, read_orientation};

/// Cleans a JPEG.
pub(super) fn clean(input: &[u8]) -> Result<CleanedImage, CleanError> {
    let (end, remove) = scan_to_eoi(input).ok_or(CleanError::NotCleanable)?;
    let sanitized = if remove.is_empty() {
        input[..end].to_vec()
    } else {
        let mut removed = 0usize;
        for range in &remove {
            removed += range.end - range.start;
        }
        let mut out = Vec::with_capacity(end - removed);
        let mut cursor = 0usize;
        for range in remove {
            out.extend_from_slice(&input[cursor..range.start]);
            cursor = range.end;
        }
        out.extend_from_slice(&input[cursor..end]);
        out
    };
    let mut jpeg =
        Jpeg::from_bytes(Bytes::from(sanitized)).map_err(|_| CleanError::NotCleanable)?;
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
            markers::APP14 => contents.starts_with(b"Adobe"),
            _ => false,
        };
    }
    true
}

/// Scans up to the EOI marker, returning the end of the image and the ranges of `APPn` and
/// `COM` segments between scans that must be removed.
///
/// `img-parts` stops parsing at the first SOS and keeps the rest as opaque entropy, so metadata
/// between progressive scans has to be cut out of the bytes before it is handed to the crate.
/// Anything after EOI is not part of the returned range.
fn scan_to_eoi(input: &[u8]) -> Option<(usize, Vec<Range<usize>>)> {
    if input.len() < 2 || input[0] != 0xFF || input[1] != markers::SOI {
        return None;
    }
    let mut pos = 2usize;
    let mut in_entropy = false;
    let mut seen_sos = false;
    let mut remove = Vec::new();
    loop {
        let marker_start;
        let marker;
        if in_entropy {
            let rest = input.get(pos..)?;
            let ff = rest.iter().position(|&byte| byte == 0xFF)?;
            marker_start = pos.checked_add(ff)?;
            pos = marker_start.checked_add(1)?;
            while input.get(pos) == Some(&0xFF) {
                pos = pos.checked_add(1)?;
            }
            let code = *input.get(pos)?;
            pos = pos.checked_add(1)?;
            match code {
                0x00 | 0x01 | 0xD0..=0xD7 => continue,
                0xD9 => return Some((pos, remove)),
                other => {
                    in_entropy = false;
                    marker = other;
                }
            }
        } else {
            if *input.get(pos)? != 0xFF {
                return None;
            }
            marker_start = pos;
            while input.get(pos) == Some(&0xFF) {
                pos = pos.checked_add(1)?;
            }
            let code = *input.get(pos)?;
            pos = pos.checked_add(1)?;
            match code {
                0x00 => return None,
                markers::SOI | 0x01 | 0xD0..=0xD7 => continue,
                markers::EOI => return Some((pos, remove)),
                other => marker = other,
            }
        }
        let len = read_length(input, pos)?;
        let segment_end = pos.checked_add(len)?;
        if segment_end > input.len() {
            return None;
        }
        if seen_sos && !keep_segment(marker, &input[pos + 2..segment_end]) {
            remove.push(marker_start..segment_end);
        }
        pos = segment_end;
        if marker == markers::SOS {
            seen_sos = true;
            in_entropy = true;
        }
    }
}

fn read_length(input: &[u8], pos: usize) -> Option<usize> {
    let raw: [u8; 2] = input.get(pos..pos.checked_add(2)?)?.try_into().ok()?;
    let len = usize::from(u16::from_be_bytes(raw));
    (len >= 2).then_some(len)
}
