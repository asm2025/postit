//! Removes hidden data from uploaded images, keeping only what is needed to show or play them.

mod gif;
mod jpeg;
mod png;
mod video;
mod webp;

pub use video::clean_video;

/// A file whose hidden data was removed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CleanedImage {
    /// The bytes of the cleaned file.
    pub bytes: Vec<u8>,
    /// Whether the picture is animated.
    pub animated: bool,
    /// The EXIF orientation value, from 1 to 8.
    pub orientation: u8,
}

/// Why a file could not be cleaned.
#[derive(Debug, thiserror::Error)]
pub enum CleanError {
    /// The file is damaged or is not in a cleanable form.
    #[error("the file cannot be cleaned")]
    NotCleanable,
    /// The external tool the cleaner needs is not installed.
    #[error("the cleaning tool is not installed")]
    ToolMissing,
    /// Reading or writing a file failed.
    #[error("cleaning I/O failed: {0}")]
    Io(#[from] std::io::Error),
}

/// Cleans an image of the given MIME type, removing metadata and anything after its end.
///
/// # Errors
///
/// Returns [`CleanError::NotCleanable`] when the MIME type is not an image this module supports
/// or the input cannot be read as that format.
pub fn clean_image(mime: &str, input: &[u8]) -> Result<CleanedImage, CleanError> {
    match mime {
        "image/jpeg" => jpeg::clean(input),
        "image/png" => png::clean(input),
        "image/webp" => webp::clean(input),
        "image/gif" => gif::clean(input),
        _ => Err(CleanError::NotCleanable),
    }
}

/// Reads the EXIF orientation value from a TIFF block, defaulting to 1.
pub(crate) fn read_orientation(tiff: &[u8]) -> u8 {
    let tiff = tiff.strip_prefix(b"Exif\0\0").unwrap_or(tiff);
    let (little, offset) = if tiff.starts_with(b"II*\0") {
        (true, read_u32(tiff, 4, true))
    } else if tiff.starts_with(b"MM\0*") {
        (false, read_u32(tiff, 4, false))
    } else {
        return 1;
    };
    let Some(offset) = offset.and_then(|value| usize::try_from(value).ok()) else {
        return 1;
    };
    let Some(count) = read_u16(tiff, offset, little) else {
        return 1;
    };
    let Some(entries) = offset.checked_add(2) else {
        return 1;
    };
    for index in 0..usize::from(count) {
        let Some(entry) = index
            .checked_mul(12)
            .and_then(|step| entries.checked_add(step))
        else {
            return 1;
        };
        let Some(tag) = read_u16(tiff, entry, little) else {
            return 1;
        };
        if tag != 0x0112 {
            continue;
        }
        let Some(kind) = entry
            .checked_add(2)
            .and_then(|pos| read_u16(tiff, pos, little))
        else {
            return 1;
        };
        let Some(items) = entry
            .checked_add(4)
            .and_then(|pos| read_u32(tiff, pos, little))
        else {
            return 1;
        };
        if items == 0 {
            continue;
        }
        let value = match kind {
            3 => entry
                .checked_add(8)
                .and_then(|pos| read_u16(tiff, pos, little))
                .map(u32::from),
            4 => entry
                .checked_add(8)
                .and_then(|pos| read_u32(tiff, pos, little)),
            _ => None,
        };
        return value
            .and_then(|value| u8::try_from(value).ok())
            .filter(|value| (1..=8).contains(value))
            .unwrap_or(1);
    }
    1
}

fn read_u16(bytes: &[u8], offset: usize, little: bool) -> Option<u16> {
    let raw: [u8; 2] = bytes.get(offset..offset.checked_add(2)?)?.try_into().ok()?;
    Some(if little {
        u16::from_le_bytes(raw)
    } else {
        u16::from_be_bytes(raw)
    })
}

fn read_u32(bytes: &[u8], offset: usize, little: bool) -> Option<u32> {
    let raw: [u8; 4] = bytes.get(offset..offset.checked_add(4)?)?.try_into().ok()?;
    Some(if little {
        u32::from_le_bytes(raw)
    } else {
        u32::from_be_bytes(raw)
    })
}

/// A little-endian TIFF block holding only the orientation tag.
pub(crate) fn orientation_only_exif(orientation: u8) -> Vec<u8> {
    let mut tiff = Vec::with_capacity(26);
    tiff.extend_from_slice(b"II*\0");
    tiff.extend_from_slice(&8u32.to_le_bytes());
    tiff.extend_from_slice(&1u16.to_le_bytes());
    tiff.extend_from_slice(&0x0112u16.to_le_bytes());
    tiff.extend_from_slice(&3u16.to_le_bytes());
    tiff.extend_from_slice(&1u32.to_le_bytes());
    tiff.extend_from_slice(&u32::from(orientation).to_le_bytes());
    tiff.extend_from_slice(&0u32.to_le_bytes());
    tiff
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn orientation_round_trips() {
        for orientation in 1..=8 {
            let exif = orientation_only_exif(orientation);
            assert_eq!(read_orientation(&exif), orientation);
        }
    }

    #[test]
    fn big_endian_orientation_is_read() {
        let mut tiff = Vec::new();
        tiff.extend_from_slice(b"MM\0*");
        tiff.extend_from_slice(&8u32.to_be_bytes());
        tiff.extend_from_slice(&1u16.to_be_bytes());
        tiff.extend_from_slice(&0x0112u16.to_be_bytes());
        tiff.extend_from_slice(&3u16.to_be_bytes());
        tiff.extend_from_slice(&1u32.to_be_bytes());
        tiff.extend_from_slice(&[0, 6, 0, 0]);
        tiff.extend_from_slice(&0u32.to_be_bytes());
        assert_eq!(read_orientation(&tiff), 6);
    }

    #[test]
    fn damaged_tiff_defaults_to_upright() {
        for tiff in [&b""[..], b"II*\0", b"II*\0\xFF\xFF\xFF\xFF", b"junk"] {
            assert_eq!(read_orientation(tiff), 1);
        }
    }
}
