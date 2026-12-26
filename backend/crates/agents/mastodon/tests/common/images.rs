// Synthetic images shared by the Mastodon live test and the server engine tests.

#[allow(dead_code)]
pub fn noisy_rgb(w: u32, h: u32) -> image::RgbImage {
    const TILE: usize = 256;
    let mut state = 0x9E37_79B9_u32;
    let mut tile = Vec::with_capacity(TILE * TILE * 3);
    for _ in 0..TILE * TILE {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        let b = state.to_le_bytes();
        tile.extend_from_slice(&[b[0], b[1], b[2]]);
    }
    let row_bytes = usize::try_from(w).unwrap() * 3;
    let mut data = Vec::with_capacity(row_bytes * usize::try_from(h).unwrap());
    for y in 0..usize::try_from(h).unwrap() {
        let row_start = (y % TILE) * TILE * 3;
        let row = &tile[row_start..row_start + TILE * 3];
        let mut remaining = row_bytes;
        while remaining > 0 {
            let take = remaining.min(row.len());
            data.extend_from_slice(&row[..take]);
            remaining -= take;
        }
    }
    image::RgbImage::from_raw(w, h, data).unwrap()
}

#[allow(dead_code)]
pub fn encode_jpeg(img: &image::RgbImage, quality: u8) -> Vec<u8> {
    let mut out = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, quality)
        .encode(
            img.as_raw(),
            img.width(),
            img.height(),
            image::ExtendedColorType::Rgb8,
        )
        .unwrap();
    out
}

/// A real JPEG over 2,000,000 bytes, so the agent has to send a smaller copy when a server's
/// limit is lower.
#[allow(dead_code)]
pub fn large_noisy_jpeg() -> Vec<u8> {
    let out = encode_jpeg(&noisy_rgb(2000, 1500), 95);
    assert!(
        out.len() > 2_000_000,
        "the large JPEG is {} bytes",
        out.len()
    );
    out
}
