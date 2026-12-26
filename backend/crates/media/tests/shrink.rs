//! Making smaller copies of large photos: limits, rotation, color profiles, and one-at-a-time decoding.
#![allow(
    clippy::unwrap_used,
    clippy::cast_possible_truncation,
    clippy::cast_precision_loss,
    clippy::cast_sign_loss,
    clippy::panic,
    clippy::too_many_lines,
    clippy::trivially_copy_pass_by_ref
)]

use std::io::Cursor;
use std::sync::{Arc, OnceLock};

use bytes::Bytes;
use chrono::{Duration, Utc};
use image::codecs::gif::{GifEncoder, Repeat};
use image::codecs::jpeg::JpegEncoder;
use image::codecs::png::PngEncoder;
use image::{
    DynamicImage, ExtendedColorType, Frame, ImageEncoder as _, ImageFormat, Rgb, RgbImage, Rgba,
    RgbaImage,
};
use img_parts::png::Png;
use img_parts::webp::WebP;
use img_parts::{Bytes as PartsBytes, ImageEXIF, ImageICC};
use postit_core::{
    ImageLimits, ImageShrinker as _, MediaAsset, MediaAssetId, MediaAssetState, MediaKind,
    ShrinkError, UserId,
};
use postit_data::media::{MediaRepo, MediaStatus, NewMedia};
use postit_data::testkit::{callers, seed_user};
use postit_media::{FsMediaStore, Shrinker, StorageKey};
use sha2::{Digest, Sha256};
use sqlx::PgPool;
use uuid::Uuid;

struct Fixture {
    _dir: tempfile::TempDir,
    store: Arc<FsMediaStore>,
}

fn fixture(pool: &PgPool) -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let store = Arc::new(FsMediaStore::open_root(dir.path(), pool.clone()).unwrap());
    Fixture { _dir: dir, store }
}

fn limits(max_bytes: u64, max_pixels: Option<u64>) -> ImageLimits {
    ImageLimits {
        max_bytes,
        max_pixels,
    }
}

/// Stores `bytes` as a ready image asset owned by `owner`, with displayed dimensions.
async fn put(
    pool: &PgPool,
    fx: &Fixture,
    owner: UserId,
    mime: &str,
    width: u32,
    height: u32,
    bytes: &[u8],
) -> (MediaAsset, std::path::PathBuf) {
    let who = callers(pool, owner, &[]).await;
    let id = MediaAssetId::from_uuid(Uuid::now_v7());
    let key = StorageKey::new(owner, id, Utc::now());
    let path = fx.store.resolve(&key).unwrap();
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(&path, bytes).unwrap();
    let mut c = pool.acquire().await.unwrap();
    MediaRepo::insert(
        &mut c,
        &who.owner,
        NewMedia {
            id,
            storage_key: key.as_str().to_string(),
            original_filename: None,
            mime: mime.into(),
            bytes: i64::try_from(bytes.len()).unwrap(),
            status: MediaStatus::Ready,
            declared_bytes: None,
            upload_expires_at: Some(Utc::now() + Duration::hours(1)),
            derived_from: None,
            fit_spec: None,
        },
    )
    .await
    .unwrap();
    let asset = MediaAsset {
        id,
        owner_id: owner,
        kind: MediaKind::Image,
        mime: mime.into(),
        bytes: bytes.len() as u64,
        width: Some(width),
        height: Some(height),
        duration_ms: None,
        sha256: None,
        state: MediaAssetState::Ready,
        animated: false,
        derived_from: None,
    };
    (asset, path)
}

// --- image helpers ---------------------------------------------------------

/// A noisy RGB image. A 256-pixel random tile is repeated so large images are quick to build
/// while every 8x8 JPEG block still holds different noise.
fn noisy_rgb(w: u32, h: u32) -> RgbImage {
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
    RgbImage::from_raw(w, h, data).unwrap()
}

fn noisy_rgba(w: u32, h: u32) -> RgbaImage {
    let mut state = 0x1234_5678_u32;
    let mut data = Vec::with_capacity((w as usize) * (h as usize) * 4);
    for _ in 0..usize::try_from(u64::from(w) * u64::from(h)).unwrap() {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        let b = state.to_le_bytes();
        data.extend_from_slice(&[b[0], b[1], b[2], 255]);
    }
    RgbaImage::from_raw(w, h, data).unwrap()
}

fn encode_jpeg(img: &RgbImage, quality: u8) -> Vec<u8> {
    let mut out = Vec::new();
    JpegEncoder::new_with_quality(&mut out, quality)
        .encode(
            img.as_raw(),
            img.width(),
            img.height(),
            ExtendedColorType::Rgb8,
        )
        .unwrap();
    out
}

fn encode_rgba_png(img: &RgbaImage) -> Vec<u8> {
    let mut out = Vec::new();
    PngEncoder::new(&mut out)
        .write_image(
            img.as_raw(),
            img.width(),
            img.height(),
            ExtendedColorType::Rgba8,
        )
        .unwrap();
    out
}

fn decode_jpeg(bytes: &[u8]) -> RgbImage {
    image::load_from_memory_with_format(bytes, ImageFormat::Jpeg)
        .unwrap()
        .to_rgb8()
}

fn decode_rgba(bytes: &[u8], format: ImageFormat) -> RgbaImage {
    image::load_from_memory_with_format(bytes, format)
        .unwrap()
        .to_rgba8()
}

// --- metadata helpers ------------------------------------------------------

fn jpeg_segment(marker: u8, contents: &[u8]) -> Vec<u8> {
    let mut segment = vec![0xFF, marker];
    segment.extend_from_slice(&u16::try_from(contents.len() + 2).unwrap().to_be_bytes());
    segment.extend_from_slice(contents);
    segment
}

fn jpeg_segments(bytes: &[u8]) -> Vec<(u8, Vec<u8>)> {
    assert_eq!(&bytes[..2], &[0xFF, 0xD8]);
    let mut pos = 2;
    let mut segments = Vec::new();
    while pos + 1 < bytes.len() {
        assert_eq!(bytes[pos], 0xFF);
        while pos < bytes.len() && bytes[pos] == 0xFF {
            pos += 1;
        }
        let marker = bytes[pos];
        pos += 1;
        if marker == 0xD9 || marker == 0xDA {
            break;
        }
        if matches!(marker, 0xD0..=0xD7 | 0x01) {
            continue;
        }
        let len = u16::from_be_bytes(bytes[pos..pos + 2].try_into().unwrap()) as usize;
        segments.push((marker, bytes[pos + 2..pos + len].to_vec()));
        pos += len;
    }
    segments
}

fn with_jpeg_segments(base: &[u8], extra: &[u8]) -> Vec<u8> {
    let mut out = base[..2].to_vec();
    out.extend_from_slice(extra);
    out.extend_from_slice(&base[2..]);
    out
}

fn orientation_tiff(orientation: u8) -> Vec<u8> {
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

fn exif_segment(orientation: u8) -> Vec<u8> {
    let block = [
        b"Exif\0\0".as_slice(),
        &orientation_tiff(orientation),
        b"CamX GPS 48.8577\0",
    ]
    .concat();
    jpeg_segment(0xE1, &block)
}

fn icc_profile(color_space: [u8; 4]) -> Vec<u8> {
    let mut profile = vec![0u8; 128];
    profile[0..4].copy_from_slice(&128u32.to_be_bytes());
    profile[16..20].copy_from_slice(&color_space);
    profile[36..40].copy_from_slice(b"acsp");
    profile
}

fn icc_segment(profile: &[u8]) -> Vec<u8> {
    let contents = [b"ICC_PROFILE\0\x01\x01".as_slice(), profile].concat();
    jpeg_segment(0xE2, &contents)
}

fn jpeg_profile(segments: &[(u8, Vec<u8>)]) -> Option<Vec<u8>> {
    let content = segments
        .iter()
        .find(|(marker, contents)| *marker == 0xE2 && contents.starts_with(b"ICC_PROFILE\0"))?
        .1
        .clone();
    content.get(14..).map(<[u8]>::to_vec)
}

fn png_with_icc(base: &[u8], profile: &[u8]) -> Vec<u8> {
    let mut png = Png::from_bytes(PartsBytes::copy_from_slice(base)).unwrap();
    png.set_icc_profile(Some(PartsBytes::copy_from_slice(profile)));
    png.encoder().bytes().to_vec()
}

fn png_profile(bytes: &[u8]) -> Option<Vec<u8>> {
    let png = Png::from_bytes(PartsBytes::copy_from_slice(bytes)).ok()?;
    png.icc_profile().map(|b| b.to_vec())
}

fn png_with_exif(base: &[u8], orientation: u8) -> Vec<u8> {
    let mut png = Png::from_bytes(PartsBytes::copy_from_slice(base)).unwrap();
    png.set_exif(Some(PartsBytes::copy_from_slice(&orientation_tiff(
        orientation,
    ))));
    png.encoder().bytes().to_vec()
}

fn encode_webp(img: &RgbImage) -> Vec<u8> {
    let mut out = Cursor::new(Vec::new());
    DynamicImage::ImageRgb8(img.clone())
        .write_to(&mut out, ImageFormat::WebP)
        .unwrap();
    out.into_inner()
}

fn webp_with_metadata(base: &[u8], icc: Option<&[u8]>, orientation: Option<u8>) -> Vec<u8> {
    let mut webp = WebP::from_bytes(PartsBytes::copy_from_slice(base)).unwrap();
    if let Some(icc) = icc {
        webp.set_icc_profile(Some(PartsBytes::copy_from_slice(icc)));
    }
    if let Some(orientation) = orientation {
        webp.set_exif(Some(PartsBytes::copy_from_slice(&orientation_tiff(
            orientation,
        ))));
    }
    webp.encoder().bytes().to_vec()
}

fn quadrant_rgb(w: u32, h: u32) -> RgbImage {
    RgbImage::from_fn(w, h, |x, y| {
        let right = x >= w / 2;
        let bottom = y >= h / 2;
        match (right, bottom) {
            (false, false) => Rgb([255, 0, 0]),
            (true, false) => Rgb([0, 255, 0]),
            (false, true) => Rgb([0, 0, 255]),
            (true, true) => Rgb([255, 255, 255]),
        }
    })
}

fn noisy_quadrants(w: u32, h: u32) -> RgbImage {
    let mut img = quadrant_rgb(w, h);
    let mut state = 0x51A7_3C2D_u32;
    for pixel in img.pixels_mut() {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        let b = state.to_le_bytes();
        for (channel, noise) in pixel.0.iter_mut().zip(b) {
            let value = i16::from(*channel) + i16::from(noise % 33) - 16;
            *channel = u8::try_from(value.clamp(0, 255)).unwrap();
        }
    }
    img
}

fn riff_chunk(id: &[u8; 4], data: &[u8]) -> Vec<u8> {
    let mut chunk = Vec::new();
    chunk.extend_from_slice(id);
    chunk.extend_from_slice(&u32::try_from(data.len()).unwrap().to_le_bytes());
    chunk.extend_from_slice(data);
    if !data.len().is_multiple_of(2) {
        chunk.push(0);
    }
    chunk
}

fn webp_file(chunks: &[Vec<u8>]) -> Vec<u8> {
    let body: Vec<u8> = chunks.concat();
    let mut out = b"RIFF".to_vec();
    out.extend_from_slice(&u32::try_from(4 + body.len()).unwrap().to_le_bytes());
    out.extend_from_slice(b"WEBP");
    out.extend_from_slice(&body);
    out
}

fn riff_chunks(bytes: &[u8]) -> Vec<([u8; 4], Vec<u8>)> {
    assert_eq!(&bytes[..4], b"RIFF");
    assert_eq!(&bytes[8..12], b"WEBP");
    let mut pos = 12;
    let mut chunks = Vec::new();
    while pos + 8 <= bytes.len() {
        let id: [u8; 4] = bytes[pos..pos + 4].try_into().unwrap();
        let size = u32::from_le_bytes(bytes[pos + 4..pos + 8].try_into().unwrap()) as usize;
        chunks.push((id, bytes[pos + 8..pos + 8 + size].to_vec()));
        pos += 8 + size + (size % 2);
    }
    chunks
}

fn webp_image_chunk(img: &DynamicImage) -> Vec<u8> {
    let mut out = Cursor::new(Vec::new());
    img.write_to(&mut out, ImageFormat::WebP).unwrap();
    let bytes = out.into_inner();
    let (id, data) = riff_chunks(&bytes)
        .into_iter()
        .find(|(id, _)| *id == *b"VP8 " || *id == *b"VP8L")
        .unwrap();
    riff_chunk(&id, &data)
}

fn vp8x_chunk(flags: u8, width: u32, height: u32) -> Vec<u8> {
    let mut data = vec![flags, 0, 0, 0];
    data.extend_from_slice(&(width - 1).to_le_bytes()[..3]);
    data.extend_from_slice(&(height - 1).to_le_bytes()[..3]);
    riff_chunk(b"VP8X", &data)
}

fn anmf_header(duration_ms: u32) -> [u8; 16] {
    let mut header = [0u8; 16];
    header[6..9].copy_from_slice(&1u32.to_le_bytes()[..3]);
    header[9..12].copy_from_slice(&1u32.to_le_bytes()[..3]);
    header[12..15].copy_from_slice(&duration_ms.to_le_bytes()[..3]);
    header[15] = 0x02;
    header
}

fn animated_webp() -> Vec<u8> {
    let red = RgbImage::from_pixel(2, 2, Rgb([255, 0, 0]));
    let blue = RgbImage::from_pixel(2, 2, Rgb([0, 0, 255]));
    let mut frame0 = anmf_header(100).to_vec();
    frame0.extend_from_slice(&webp_image_chunk(&DynamicImage::ImageRgb8(red)));
    let mut frame1 = anmf_header(250).to_vec();
    frame1.extend_from_slice(&webp_image_chunk(&DynamicImage::ImageRgb8(blue)));
    webp_file(&[
        vp8x_chunk(0x02, 2, 2),
        riff_chunk(b"ANIM", &[0, 0, 0, 0, 0, 0]),
        riff_chunk(b"ANMF", &frame0),
        riff_chunk(b"ANMF", &frame1),
    ])
}

fn crc32(data: &[u8]) -> u32 {
    let mut crc = 0xFFFF_FFFFu32;
    for &byte in data {
        crc ^= u32::from(byte);
        for _ in 0..8 {
            let mask = 0u32.wrapping_sub(crc & 1);
            crc = (crc >> 1) ^ (0xEDB8_8320 & mask);
        }
    }
    !crc
}

fn adler32(data: &[u8]) -> u32 {
    let mut a = 1u32;
    let mut b = 0u32;
    for &byte in data {
        a = (a + u32::from(byte)) % 65_521;
        b = (b + a) % 65_521;
    }
    (b << 16) | a
}

fn zlib_stored(data: &[u8]) -> Vec<u8> {
    let len = u16::try_from(data.len()).unwrap();
    let mut out = vec![0x78, 0x01, 0x01];
    out.extend_from_slice(&len.to_le_bytes());
    out.extend_from_slice(&(!len).to_le_bytes());
    out.extend_from_slice(data);
    out.extend_from_slice(&adler32(data).to_be_bytes());
    out
}

fn png_chunk(kind: &[u8; 4], data: &[u8]) -> Vec<u8> {
    let mut chunk = Vec::new();
    chunk.extend_from_slice(&u32::try_from(data.len()).unwrap().to_be_bytes());
    chunk.extend_from_slice(kind);
    chunk.extend_from_slice(data);
    let mut crc_input = kind.to_vec();
    crc_input.extend_from_slice(data);
    chunk.extend_from_slice(&crc32(&crc_input).to_be_bytes());
    chunk
}

fn png_file(chunks: &[([u8; 4], Vec<u8>)]) -> Vec<u8> {
    let mut out = vec![0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A];
    for (kind, data) in chunks {
        out.extend_from_slice(&png_chunk(kind, data));
    }
    out
}

fn fctl(seq: u32, delay_num: u16, delay_den: u16) -> Vec<u8> {
    let mut data = Vec::new();
    data.extend_from_slice(&seq.to_be_bytes());
    data.extend_from_slice(&2u32.to_be_bytes());
    data.extend_from_slice(&2u32.to_be_bytes());
    data.extend_from_slice(&0u32.to_be_bytes());
    data.extend_from_slice(&0u32.to_be_bytes());
    data.extend_from_slice(&delay_num.to_be_bytes());
    data.extend_from_slice(&delay_den.to_be_bytes());
    data.push(0);
    data.push(0);
    data
}

fn rgba_rows(pixels: [[u8; 4]; 4]) -> Vec<u8> {
    let mut raw = vec![0u8];
    for pixel in &pixels[..2] {
        raw.extend_from_slice(pixel);
    }
    raw.push(0);
    for pixel in &pixels[2..] {
        raw.extend_from_slice(pixel);
    }
    raw
}

fn animated_apng() -> Vec<u8> {
    let ihdr = vec![0, 0, 0, 2, 0, 0, 0, 2, 8, 6, 0, 0, 0];
    let actl = vec![0, 0, 0, 2, 0, 0, 0, 0];
    let frame0 = rgba_rows([
        [255, 0, 0, 255],
        [0, 255, 0, 255],
        [0, 0, 255, 255],
        [255, 255, 0, 255],
    ]);
    let frame1 = rgba_rows([
        [0, 0, 255, 255],
        [255, 255, 0, 255],
        [255, 0, 0, 255],
        [0, 255, 0, 255],
    ]);
    let mut fdat = vec![0, 0, 0, 2];
    fdat.extend_from_slice(&zlib_stored(&frame1));
    png_file(&[
        (*b"IHDR", ihdr),
        (*b"acTL", actl),
        (*b"fcTL", fctl(0, 1, 10)),
        (*b"IDAT", zlib_stored(&frame0)),
        (*b"fcTL", fctl(1, 2, 10)),
        (*b"fdAT", fdat),
        (*b"IEND", Vec::new()),
    ])
}

fn animated_gif() -> Vec<u8> {
    let mut out = Vec::new();
    {
        let mut encoder = GifEncoder::new(&mut out);
        encoder.set_repeat(Repeat::Infinite).unwrap();
        encoder
            .encode_frames([
                Frame::from_parts(
                    RgbaImage::from_pixel(12, 8, Rgba([255, 0, 0, 255])),
                    0,
                    0,
                    image::Delay::from_numer_denom_ms(60, 1),
                ),
                Frame::from_parts(
                    RgbaImage::from_pixel(12, 8, Rgba([0, 0, 255, 255])),
                    0,
                    0,
                    image::Delay::from_numer_denom_ms(120, 1),
                ),
            ])
            .unwrap();
    }
    out
}

fn large_noisy_jpeg() -> &'static [u8] {
    static LARGE: OnceLock<Vec<u8>> = OnceLock::new();
    LARGE.get_or_init(|| encode_jpeg(&noisy_rgb(6000, 4000), 85))
}

// --- tests -----------------------------------------------------------------

#[sqlx::test(migrations = "../data/migrations")]
async fn image_within_limits_is_sent_as_stored(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);

    let jpeg = encode_jpeg(&noisy_rgb(40, 30), 85);
    let stored = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(jpeg.clone())),
            limits(1_000_000, Some(1_000_000)),
        )
        .await
        .unwrap();
    assert_eq!(stored.bytes, Bytes::from(jpeg));
    assert_eq!(stored.mime, "image/jpeg");
    assert_eq!((stored.width, stored.height), (Some(40), Some(30)));

    let gif = animated_gif();
    let animated = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(gif.clone())),
            limits(1_000_000, Some(1_000_000)),
        )
        .await
        .unwrap();
    assert_eq!(animated.bytes, Bytes::from(gif));
    assert_eq!(animated.mime, "image/gif");
    assert_eq!((animated.width, animated.height), (Some(12), Some(8)));

    let owner = seed_user(&pool, "active").await;
    let stored_input = encode_jpeg(&noisy_rgb(30, 20), 85);
    let (asset, _path) = put(&pool, &fx, owner, "image/jpeg", 30, 20, &stored_input).await;
    let stored = shrinker
        .shrink(
            postit_core::ImageSource::Asset(&asset),
            limits(1_000_000, Some(1_000_000)),
        )
        .await
        .unwrap();
    assert_eq!(stored.bytes, Bytes::from(stored_input));
    assert_eq!(stored.mime, "image/jpeg");
    assert_eq!((stored.width, stored.height), (Some(30), Some(20)));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn within_limits_oriented_images_keep_displayed_dims(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let base = encode_jpeg(&noisy_rgb(80, 40), 90);
    let source = with_jpeg_segments(&base, &exif_segment(6));
    let bytes = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(source.clone())),
            limits(1_000_000, Some(1_000_000)),
        )
        .await
        .unwrap();
    assert_eq!(bytes.bytes, Bytes::from(source.clone()));
    assert_eq!((bytes.width, bytes.height), (Some(40), Some(80)));

    let owner = seed_user(&pool, "active").await;
    let (mut asset, _path) = put(&pool, &fx, owner, "image/jpeg", 80, 40, &source).await;
    asset.width = None;
    asset.height = None;
    let from_asset = shrinker
        .shrink(
            postit_core::ImageSource::Asset(&asset),
            limits(1_000_000, Some(1_000_000)),
        )
        .await
        .unwrap();
    assert_eq!(from_asset.bytes, Bytes::from(source));
    assert_eq!((from_asset.width, from_asset.height), (Some(40), Some(80)));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn large_jpeg_fits_both_limits(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let source = large_noisy_jpeg();
    assert!(source.len() > 2_000_000);
    let source_w = 6000u32;
    let source_h = 4000u32;
    let result = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from_static(source)),
            limits(2_000_000, Some(10_000_000)),
        )
        .await
        .unwrap();
    assert_eq!(result.mime, "image/jpeg");
    assert!(result.bytes.len() as u64 <= 2_000_000);
    let decoded = decode_jpeg(&result.bytes);
    let (w, h) = (decoded.width(), decoded.height());
    assert!(u64::from(w) * u64::from(h) <= 10_000_000);
    assert_eq!((result.width, result.height), (Some(w), Some(h)));
    let want = f64::from(source_w) / f64::from(source_h);
    let got = f64::from(w) / f64::from(h);
    assert!(
        (got - want).abs() / want < 0.01,
        "aspect {got} differs from {want}"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn quality_goes_before_size(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let (w, h) = (600u32, 400u32);
    let pixels = noisy_rgb(w, h);
    let source = encode_jpeg(&pixels, 95);
    let at_low_quality = encode_jpeg(&pixels, 55);
    let max_bytes = at_low_quality.len() as u64 + 100;
    assert!(source.len() as u64 > max_bytes);
    let result = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(source)),
            limits(max_bytes, None),
        )
        .await
        .unwrap();
    assert_eq!(result.mime, "image/jpeg");
    assert!(result.bytes.len() as u64 <= max_bytes);
    assert_eq!((result.width, result.height), (Some(w), Some(h)));
    let decoded = decode_jpeg(&result.bytes);
    assert_eq!((decoded.width(), decoded.height()), (w, h));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn rotation_is_applied(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let img = RgbImage::from_fn(80, 40, |x, y| {
        let right = x >= 40;
        let bottom = y >= 20;
        match (right, bottom) {
            (false, false) => Rgb([255, 0, 0]),
            (true, false) => Rgb([0, 255, 0]),
            (false, true) => Rgb([0, 0, 255]),
            (true, true) => Rgb([255, 255, 255]),
        }
    });
    let base = encode_jpeg(&img, 95);
    let source = with_jpeg_segments(&base, &exif_segment(6));
    let result = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(source.clone())),
            limits(source.len() as u64 - 1, None),
        )
        .await
        .unwrap();
    assert_eq!(result.mime, "image/jpeg");
    assert_eq!((result.width, result.height), (Some(40), Some(80)));
    let decoded = decode_jpeg(&result.bytes);
    assert_eq!((decoded.width(), decoded.height()), (40, 80));
    let top_left = decoded.get_pixel(2, 2);
    let top_right = decoded.get_pixel(37, 2);
    assert!(
        top_left[2] > 200 && top_left[0] < 60 && top_left[1] < 60,
        "top-left should be blue after rotation: {top_left:?}"
    );
    assert!(
        top_right[0] > 200 && top_right[1] < 60 && top_right[2] < 60,
        "top-right should be red after rotation: {top_right:?}"
    );
    let segments = jpeg_segments(&result.bytes);
    assert!(
        !segments
            .iter()
            .any(|(marker, contents)| *marker == 0xE1 && contents.starts_with(b"Exif\0\0")),
        "orientation metadata survived"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn rgb_profile_stays_and_a_cmyk_one_goes(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let base = encode_jpeg(&noisy_rgb(200, 150), 90);
    let rgb = icc_profile(*b"RGB ");
    let cmyk = icc_profile(*b"CMYK");
    let gray = icc_profile(*b"GRAY");
    let metadata = [
        exif_segment(1),
        jpeg_segment(
            0xE1,
            b"http://ns.adobe.com/xap/1.0/\0<x:xmpmeta>XMPSEKRET</x:xmpmeta>",
        ),
        jpeg_segment(0xED, b"Photoshop 3.0\0IPTCSEKRET"),
        jpeg_segment(0xFE, b"COMSEKRET"),
    ]
    .concat();

    let with_rgb = with_jpeg_segments(&base, &[icc_segment(&rgb), metadata.clone()].concat());
    let kept = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(with_rgb.clone())),
            limits(base.len() as u64, None),
        )
        .await
        .unwrap();
    let segments = jpeg_segments(&kept.bytes);
    assert_eq!(jpeg_profile(&segments), Some(rgb.clone()));
    for secret in [
        b"Exif\0\0".as_slice(),
        b"CamX",
        b"48.8577",
        b"XMPSEKRET",
        b"IPTCSEKRET",
        b"COMSEKRET",
    ] {
        assert!(
            !kept
                .bytes
                .windows(secret.len())
                .any(|window| window == secret),
            "{secret:?} survived"
        );
    }
    assert!(
        !segments
            .iter()
            .any(|(marker, _)| *marker == 0xFE || *marker == 0xED || (*marker == 0xE1)),
        "metadata segments survived: {segments:?}"
    );

    let with_cmyk = with_jpeg_segments(&base, &[icc_segment(&cmyk), metadata].concat());
    let dropped = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(with_cmyk)),
            limits(base.len() as u64, None),
        )
        .await
        .unwrap();
    assert_eq!(jpeg_profile(&jpeg_segments(&dropped.bytes)), None);

    // The same rule holds for PNG input and PNG output.
    let mut transparent = noisy_rgba(120, 90);
    for y in 0..30 {
        for x in 0..40 {
            transparent.put_pixel(x, y, Rgba([0, 0, 0, 0]));
        }
    }
    let png = encode_rgba_png(&transparent);
    let png_rgb = png_with_icc(&png, &rgb);
    let kept_png = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(png_rgb.clone())),
            limits(png_rgb.len() as u64 * 3 / 4, None),
        )
        .await
        .unwrap();
    assert_eq!(kept_png.mime, "image/png");
    assert_eq!(png_profile(&kept_png.bytes), Some(rgb));
    let png_cmyk = png_with_icc(&png, &cmyk);
    let dropped_png = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(png_cmyk)),
            limits(png.len() as u64 * 3 / 4, None),
        )
        .await
        .unwrap();
    assert_eq!(dropped_png.mime, "image/png");
    assert_eq!(png_profile(&dropped_png.bytes), None);
    let png_gray = png_with_icc(&png, &gray);
    let dropped_gray = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(png_gray)),
            limits(png.len() as u64 * 3 / 4, None),
        )
        .await
        .unwrap();
    assert_eq!(dropped_gray.mime, "image/png");
    assert_eq!(png_profile(&dropped_gray.bytes), None);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn webp_is_decoded_and_shrunk(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let source = encode_webp(&noisy_rgb(200, 150));
    let max_bytes = source.len() as u64 / 2;
    let result = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(source)),
            limits(max_bytes, None),
        )
        .await
        .unwrap();
    assert_eq!(result.mime, "image/jpeg");
    assert!(result.bytes.len() as u64 <= max_bytes);
    let decoded = decode_jpeg(&result.bytes);
    assert_eq!(
        (result.width, result.height),
        (Some(decoded.width()), Some(decoded.height()))
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn webp_orientation_is_applied(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let base = encode_webp(&noisy_quadrants(80, 40));
    let source = webp_with_metadata(&base, None, Some(6));
    let result = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(source.clone())),
            limits(source.len() as u64 - 1, None),
        )
        .await
        .unwrap();
    assert_eq!(result.mime, "image/jpeg");
    assert_eq!((result.width, result.height), (Some(40), Some(80)));
    let decoded = decode_jpeg(&result.bytes);
    assert_eq!((decoded.width(), decoded.height()), (40, 80));
    let top_left = decoded.get_pixel(2, 2);
    let top_right = decoded.get_pixel(37, 2);
    assert!(
        top_left[2] > 180 && top_left[0] < 80 && top_left[1] < 80,
        "top-left should be blue after rotation: {top_left:?}"
    );
    assert!(
        top_right[0] > 180 && top_right[1] < 80 && top_right[2] < 80,
        "top-right should be red after rotation: {top_right:?}"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn rotated_png_is_upright(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let rgb = noisy_quadrants(80, 40);
    let rgba = RgbaImage::from_fn(80, 40, |x, y| {
        let pixel = rgb.get_pixel(x, y);
        Rgba([pixel[0], pixel[1], pixel[2], 255])
    });
    let base = encode_rgba_png(&rgba);
    let source = png_with_exif(&base, 6);
    let result = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(source.clone())),
            limits(source.len() as u64 - 1, None),
        )
        .await
        .unwrap();
    assert_eq!(result.mime, "image/jpeg");
    assert_eq!((result.width, result.height), (Some(40), Some(80)));
    let decoded = decode_jpeg(&result.bytes);
    assert_eq!((decoded.width(), decoded.height()), (40, 80));
    let top_left = decoded.get_pixel(2, 2);
    let top_right = decoded.get_pixel(37, 2);
    assert!(
        top_left[2] > 180 && top_left[0] < 80 && top_left[1] < 80,
        "top-left should be blue after rotation: {top_left:?}"
    );
    assert!(
        top_right[0] > 180 && top_right[1] < 80 && top_right[2] < 80,
        "top-right should be red after rotation: {top_right:?}"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn webp_profiles_are_kept_or_dropped(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let base = encode_webp(&noisy_rgb(200, 150));
    let rgb = icc_profile(*b"RGB ");
    let with_rgb = webp_with_metadata(&base, Some(&rgb), None);
    let kept = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(with_rgb.clone())),
            limits(base.len() as u64, None),
        )
        .await
        .unwrap();
    assert_eq!(kept.mime, "image/jpeg");
    assert_eq!(jpeg_profile(&jpeg_segments(&kept.bytes)), Some(rgb));

    for color_space in [*b"CMYK", *b"GRAY"] {
        let profile = icc_profile(color_space);
        let with_profile = webp_with_metadata(&base, Some(&profile), None);
        let dropped = shrinker
            .shrink(
                postit_core::ImageSource::Bytes(Bytes::from(with_profile)),
                limits(base.len() as u64, None),
            )
            .await
            .unwrap();
        assert_eq!(dropped.mime, "image/jpeg");
        assert_eq!(jpeg_profile(&jpeg_segments(&dropped.bytes)), None);
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn animated_assets_over_limits_are_refused(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let owner = seed_user(&pool, "active").await;
    let webp = animated_webp();
    let (mut webp_asset, _path) = put(&pool, &fx, owner, "image/webp", 2, 2, &webp).await;
    webp_asset.animated = true;
    let err = shrinker
        .shrink(
            postit_core::ImageSource::Asset(&webp_asset),
            limits(1, None),
        )
        .await
        .unwrap_err();
    assert_eq!(err, ShrinkError::Unreadable);

    let apng = animated_apng();
    let (mut png_asset, _path) = put(&pool, &fx, owner, "image/png", 2, 2, &apng).await;
    png_asset.animated = true;
    let err = shrinker
        .shrink(postit_core::ImageSource::Asset(&png_asset), limits(1, None))
        .await
        .unwrap_err();
    assert_eq!(err, ShrinkError::Unreadable);

    for bytes in [webp, apng] {
        let err = shrinker
            .shrink(
                postit_core::ImageSource::Bytes(Bytes::from(bytes)),
                limits(1, None),
            )
            .await
            .unwrap_err();
        assert_eq!(err, ShrinkError::Unreadable);
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn opaque_alpha_becomes_a_jpeg(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let rgba = noisy_rgba(300, 200);
    let png = encode_rgba_png(&rgba);
    let max_bytes = png.len() as u64 / 2;
    let result = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(png)),
            limits(max_bytes, None),
        )
        .await
        .unwrap();
    assert_eq!(result.mime, "image/jpeg");
    assert!(result.bytes.len() as u64 <= max_bytes);
    let decoded = decode_jpeg(&result.bytes);
    assert_eq!(
        (result.width, result.height),
        (Some(decoded.width()), Some(decoded.height()))
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn real_transparency_stays_a_png(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let mut rgba = noisy_rgba(320, 240);
    for y in 0..60 {
        for x in 0..80 {
            rgba.put_pixel(x, y, Rgba([0, 0, 0, 0]));
        }
    }
    let source_corner = rgba.get_pixel(0, 0)[3];
    let png = encode_rgba_png(&rgba);
    let max_bytes = png.len() as u64 * 3 / 4;
    let result = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(png)),
            limits(max_bytes, None),
        )
        .await
        .unwrap();
    assert_eq!(result.mime, "image/png");
    assert!(result.bytes.len() as u64 <= max_bytes);
    let decoded = decode_rgba(&result.bytes, ImageFormat::Png);
    assert_eq!(decoded.get_pixel(0, 0)[3], source_corner);
    assert_eq!(
        decoded.get_pixel(decoded.width() - 1, decoded.height() - 1)[3],
        255
    );
    assert_eq!(
        (result.width, result.height),
        (Some(decoded.width()), Some(decoded.height()))
    );
    assert!(decoded.width() <= 320 && decoded.height() <= 240);
    let want = 320.0f64 / 240.0;
    let got = f64::from(decoded.width()) / f64::from(decoded.height());
    assert!((got - want).abs() / want < 0.01, "aspect {got} vs {want}");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn over_the_setting_is_refused(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let owner = seed_user(&pool, "active").await;
    // Not stored: a refusal after opening the store would be Storage(NotFound), not this.
    let huge = MediaAsset {
        id: MediaAssetId::from_uuid(Uuid::now_v7()),
        owner_id: owner,
        kind: MediaKind::Image,
        mime: "image/jpeg".into(),
        bytes: 10,
        width: Some(10_000),
        height: Some(10_000),
        duration_ms: None,
        sha256: None,
        state: MediaAssetState::Ready,
        animated: false,
        derived_from: None,
    };
    let err = shrinker
        .shrink(postit_core::ImageSource::Asset(&huge), limits(1, None))
        .await
        .unwrap_err();
    assert_eq!(err, ShrinkError::SourceTooLarge);

    let small = encode_jpeg(&noisy_rgb(100, 100), 80);
    let tiny = Shrinker::new(Arc::clone(&fx.store), 9_999);
    let err = tiny
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(small)),
            limits(1, None),
        )
        .await
        .unwrap_err();
    assert_eq!(err, ShrinkError::SourceTooLarge);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn nothing_fits_fails(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let source = encode_jpeg(&noisy_rgb(400, 300), 90);
    let err = shrinker
        .shrink(
            postit_core::ImageSource::Bytes(Bytes::from(source)),
            limits(100, None),
        )
        .await
        .unwrap_err();
    assert_eq!(err, ShrinkError::DoesNotFit);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn stored_file_is_untouched(pool: PgPool) {
    let fx = fixture(&pool);
    let owner = seed_user(&pool, "active").await;
    let source = encode_jpeg(&noisy_rgb(600, 400), 95);
    let (asset, path) = put(&pool, &fx, owner, "image/jpeg", 600, 400, &source).await;
    let before = Sha256::digest(std::fs::read(&path).unwrap());
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let result = shrinker
        .shrink(
            postit_core::ImageSource::Asset(&asset),
            limits(source.len() as u64 / 2, None),
        )
        .await
        .unwrap();
    let after = Sha256::digest(std::fs::read(&path).unwrap());
    assert_eq!(before, after);
    assert!(result.bytes.len() as u64 <= source.len() as u64 / 2);
    assert_eq!(result.mime, "image/jpeg");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn one_at_a_time(pool: PgPool) {
    let fx = fixture(&pool);
    let shrinker = Shrinker::new(Arc::clone(&fx.store), 64_000_000);
    let source = encode_jpeg(&noisy_rgb(1200, 800), 90);
    let bound = limits(source.len() as u64 / 2, None);
    let bytes = Bytes::from(source);
    postit_media::testkit::reset_shrink_decode_peak();
    let (a, b) = tokio::join!(
        shrinker.shrink(postit_core::ImageSource::Bytes(bytes.clone()), bound),
        shrinker.shrink(postit_core::ImageSource::Bytes(bytes), bound)
    );
    assert!(a.is_ok(), "{a:?}");
    assert!(b.is_ok(), "{b:?}");
    assert_eq!(postit_media::testkit::shrink_decode_peak(), 1);
}
