//! WebP cleaning: keeps the frames, animation, color profile, and rotation.

use img_parts::riff::{RiffChunk, RiffContent};
use img_parts::webp::{
    CHUNK_ALPH, CHUNK_ANIM, CHUNK_ANMF, CHUNK_EXIF, CHUNK_ICCP, CHUNK_VP8, CHUNK_VP8L, CHUNK_VP8X,
    CHUNK_XMP, WebP,
};
use img_parts::{Bytes, ImageEXIF};

use super::{CleanError, CleanedImage, orientation_only_exif, read_orientation};

/// Cleans a WebP.
pub(super) fn clean(input: &[u8]) -> Result<CleanedImage, CleanError> {
    let mut webp =
        WebP::from_bytes(Bytes::copy_from_slice(input)).map_err(|_| CleanError::NotCleanable)?;
    let orientation = webp.exif().map_or(1, |tiff| read_orientation(&tiff));
    let had_vp8x = webp.has_chunk(CHUNK_VP8X);
    let animated = webp.has_chunk(CHUNK_ANIM) || webp.has_chunk(CHUNK_ANMF);
    let mut original_flags = None;

    let mut chunks = Vec::with_capacity(webp.chunks().len() + 1);
    for chunk in webp.chunks() {
        match chunk.id() {
            CHUNK_VP8 | CHUNK_VP8L | CHUNK_ALPH | CHUNK_ANIM | CHUNK_ICCP => {
                chunks.push(chunk.clone());
            }
            CHUNK_VP8X => {
                let data = chunk.content().data().ok_or(CleanError::NotCleanable)?;
                if data.len() != 10 {
                    return Err(CleanError::NotCleanable);
                }
                original_flags = data.first().copied();
                chunks.push(chunk.clone());
            }
            CHUNK_ANMF => {
                let data = clean_anmf(chunk)?;
                chunks.push(RiffChunk::new(CHUNK_ANMF, RiffContent::Data(data)));
            }
            _ => {}
        }
    }
    if orientation != 1 {
        chunks.push(RiffChunk::new(
            CHUNK_EXIF,
            RiffContent::Data(Bytes::from(orientation_only_exif(orientation))),
        ));
    }
    *webp.chunks_mut() = chunks;

    let needs_vp8x = had_vp8x
        || webp.chunks().iter().any(|chunk| {
            matches!(
                chunk.id(),
                CHUNK_ICCP | CHUNK_ALPH | CHUNK_ANIM | CHUNK_ANMF | CHUNK_EXIF | CHUNK_XMP
            )
        });
    if needs_vp8x && !webp.has_chunk(CHUNK_VP8X) {
        let (width, height) = webp.dimensions().ok_or(CleanError::NotCleanable)?;
        let mut data = vec![0u8; 10];
        data[4..7].copy_from_slice(&(width - 1).to_le_bytes()[..3]);
        data[7..10].copy_from_slice(&(height - 1).to_le_bytes()[..3]);
        let chunk = RiffChunk::new(CHUNK_VP8X, RiffContent::Data(Bytes::from(data)));
        webp.chunks_mut().insert(0, chunk);
    }

    let flags = if let Some(original) = original_flags {
        // Only the EXIF and XMP flags are corrected; alpha, ICC, and animation bits are kept.
        let mut flags = original & !0x0C;
        if orientation != 1 {
            flags |= 0x08;
        }
        flags
    } else {
        compute_flags(webp.chunks())
    };
    if let Some(pos) = webp
        .chunks()
        .iter()
        .position(|chunk| chunk.id() == CHUNK_VP8X)
    {
        let Some(chunk) = webp.chunks_mut().get_mut(pos) else {
            return Err(CleanError::NotCleanable);
        };
        match chunk.content_mut() {
            RiffContent::Data(data) => {
                if data.len() != 10 {
                    return Err(CleanError::NotCleanable);
                }
                let mut updated = data.to_vec();
                updated[0] = flags;
                *data = Bytes::from(updated);
            }
            RiffContent::List { .. } => return Err(CleanError::NotCleanable),
        }
    }

    let bytes = webp.encoder().bytes().to_vec();
    Ok(CleanedImage {
        bytes,
        animated,
        orientation,
    })
}

fn clean_anmf(chunk: &RiffChunk) -> Result<Bytes, CleanError> {
    let data = chunk.content().data().ok_or(CleanError::NotCleanable)?;
    if data.len() < 16 {
        return Err(CleanError::NotCleanable);
    }
    let mut out = Vec::with_capacity(data.len());
    out.extend_from_slice(&data[..16]);
    let mut rest = &data[16..];
    while !rest.is_empty() {
        if rest.len() < 8 {
            return Err(CleanError::NotCleanable);
        }
        let id = [rest[0], rest[1], rest[2], rest[3]];
        let size = u32::from_le_bytes([rest[4], rest[5], rest[6], rest[7]]);
        let size = usize::try_from(size).map_err(|_| CleanError::NotCleanable)?;
        let padded = size
            .checked_add(size % 2)
            .and_then(|value| value.checked_add(8))
            .ok_or(CleanError::NotCleanable)?;
        if rest.len() < padded {
            return Err(CleanError::NotCleanable);
        }
        if id == CHUNK_ALPH || id == CHUNK_VP8 || id == CHUNK_VP8L {
            out.extend_from_slice(&rest[..8 + size]);
            if size % 2 == 1 {
                out.push(0);
            }
        }
        rest = &rest[padded..];
    }
    Ok(Bytes::from(out))
}

fn compute_flags(chunks: &[RiffChunk]) -> u8 {
    let mut flags = 0u8;
    let mut alpha = false;
    for chunk in chunks {
        match chunk.id() {
            CHUNK_ICCP => flags |= 0x20,
            CHUNK_ALPH => alpha = true,
            CHUNK_ANIM | CHUNK_ANMF => flags |= 0x02,
            CHUNK_EXIF => flags |= 0x08,
            CHUNK_XMP => flags |= 0x04,
            CHUNK_VP8L => {
                let has_alpha = chunk
                    .content()
                    .data()
                    .is_some_and(|data| data.len() >= 5 && data[0] == 0x2F && data[4] & 0x10 != 0);
                alpha |= has_alpha;
            }
            _ => {}
        }
    }
    if alpha {
        flags |= 0x10;
    }
    flags
}
