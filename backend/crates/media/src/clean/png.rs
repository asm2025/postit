//! PNG cleaning: keeps the image, animation, color information, and rotation.

use img_parts::png::{Png, PngChunk};
use img_parts::{Bytes, ImageEXIF};

use super::{CleanError, CleanedImage, orientation_only_exif, read_orientation};

/// The only chunks kept, besides the orientation block written back.
const KEPT: &[[u8; 4]] = &[
    *b"IHDR", *b"PLTE", *b"tRNS", *b"cHRM", *b"gAMA", *b"iCCP", *b"sBIT", *b"sRGB", *b"cICP",
    *b"mDCV", *b"cLLI", *b"bKGD", *b"pHYs", *b"acTL", *b"fcTL", *b"fdAT", *b"IDAT", *b"IEND",
];

/// Cleans a PNG.
pub(super) fn clean(input: &[u8]) -> Result<CleanedImage, CleanError> {
    let mut png =
        Png::from_bytes(Bytes::copy_from_slice(input)).map_err(|_| CleanError::NotCleanable)?;
    let chunks = png.chunks();
    if chunks.len() < 2
        || chunks.first().map(PngChunk::kind) != Some(*b"IHDR")
        || chunks.last().map(PngChunk::kind) != Some(*b"IEND")
    {
        return Err(CleanError::NotCleanable);
    }
    let orientation = png.exif().map_or(1, |tiff| read_orientation(&tiff));
    let animated = png.chunk_by_type(*b"acTL").is_some();
    png.chunks_mut()
        .retain(|chunk| KEPT.contains(&chunk.kind()));
    if orientation != 1 {
        png.set_exif(Some(Bytes::from(orientation_only_exif(orientation))));
    }
    let bytes = png.encoder().bytes().to_vec();
    Ok(CleanedImage {
        bytes,
        animated,
        orientation,
    })
}
