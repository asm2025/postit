//! Cleaning images at upload: hidden data is removed, pictures and animations survive.
#![allow(
    clippy::unwrap_used,
    clippy::cast_possible_truncation,
    clippy::panic,
    clippy::trivially_copy_pass_by_ref
)]

use std::io::Cursor;
use std::path::{Path, PathBuf};
use std::time::Duration;

use image::codecs::gif::{GifDecoder, GifEncoder, Repeat};
use image::codecs::png::PngDecoder;
use image::codecs::webp::WebPDecoder;
use image::metadata::LoopCount;
use image::{
    AnimationDecoder, Delay, DynamicImage, Frame, ImageFormat, Rgb, RgbImage, Rgba, RgbaImage,
};
use postit_media::clean::{CleanError, clean_image};

const PNG_SIG: &[u8] = &[0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A];

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("fixtures")
        .join(name)
}

fn encode(img: &DynamicImage, format: ImageFormat) -> Vec<u8> {
    let mut out = Cursor::new(Vec::new());
    img.write_to(&mut out, format).unwrap();
    out.into_inner()
}

fn rgb_gradient(w: u32, h: u32) -> RgbImage {
    RgbImage::from_fn(w, h, |x, y| {
        Rgb([
            u8::try_from((x * 17) % 256).unwrap(),
            u8::try_from((y * 23) % 256).unwrap(),
            u8::try_from((x + y) * 9 % 256).unwrap(),
        ])
    })
}

fn decode(bytes: &[u8], format: ImageFormat) -> RgbaImage {
    image::load_from_memory_with_format(bytes, format)
        .unwrap()
        .to_rgba8()
}

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack
        .windows(needle.len())
        .any(|window| window == needle)
}

// --- EXIF helpers ---------------------------------------------------------

/// A little-endian TIFF EXIF block with an orientation, a GPS pointer, and an ASCII string
/// holding the planted secrets.
fn exif_with_secrets(orientation: u8, extra: &str) -> Vec<u8> {
    let mut tiff = Vec::new();
    tiff.extend_from_slice(b"II*\0");
    tiff.extend_from_slice(&8u32.to_le_bytes());
    tiff.extend_from_slice(&3u16.to_le_bytes());
    // Entry 1: Orientation, SHORT, count 1.
    tiff.extend_from_slice(&0x0112u16.to_le_bytes());
    tiff.extend_from_slice(&3u16.to_le_bytes());
    tiff.extend_from_slice(&1u32.to_le_bytes());
    tiff.extend_from_slice(&u32::from(orientation).to_le_bytes());
    // Layout after the IFD: ASCII string then the GPS IFD.
    let ascii = format!("CameraX GPS 48.8577 {extra}\0").into_bytes();
    let ascii_offset = 50u32;
    let gps_offset = ((ascii_offset as usize + ascii.len() + 1) & !1) as u32;
    // Entry 2: GPSInfo, LONG, count 1.
    tiff.extend_from_slice(&0x8825u16.to_le_bytes());
    tiff.extend_from_slice(&4u16.to_le_bytes());
    tiff.extend_from_slice(&1u32.to_le_bytes());
    tiff.extend_from_slice(&gps_offset.to_le_bytes());
    // Entry 3: Artist, ASCII, count ascii.len().
    tiff.extend_from_slice(&0x013Bu16.to_le_bytes());
    tiff.extend_from_slice(&2u16.to_le_bytes());
    tiff.extend_from_slice(&u32::try_from(ascii.len()).unwrap().to_le_bytes());
    tiff.extend_from_slice(&ascii_offset.to_le_bytes());
    tiff.extend_from_slice(&0u32.to_le_bytes());
    assert_eq!(tiff.len(), ascii_offset as usize);
    tiff.extend_from_slice(&ascii);
    if tiff.len() % 2 != 0 {
        tiff.push(0);
    }
    assert_eq!(tiff.len(), gps_offset as usize);
    // GPS IFD: one entry, GPSLatitudeRef "N".
    tiff.extend_from_slice(&1u16.to_le_bytes());
    tiff.extend_from_slice(&1u16.to_le_bytes());
    tiff.extend_from_slice(&2u16.to_le_bytes());
    tiff.extend_from_slice(&2u32.to_le_bytes());
    tiff.extend_from_slice(b"N\0\0\0");
    tiff.extend_from_slice(&0u32.to_le_bytes());
    tiff
}

/// The IFD0 entry count and orientation value of a TIFF EXIF block.
fn tiff_orientation_and_count(tiff: &[u8]) -> (u8, usize) {
    let (little, offset) = if tiff.starts_with(b"II*\0") {
        (
            true,
            u32::from_le_bytes(tiff[4..8].try_into().unwrap()) as usize,
        )
    } else if tiff.starts_with(b"MM\0*") {
        (
            false,
            u32::from_be_bytes(tiff[4..8].try_into().unwrap()) as usize,
        )
    } else {
        panic!("not a TIFF block");
    };
    let u16_at = |pos: usize| {
        let raw: [u8; 2] = tiff[pos..pos + 2].try_into().unwrap();
        if little {
            u16::from_le_bytes(raw)
        } else {
            u16::from_be_bytes(raw)
        }
    };
    let count = usize::from(u16_at(offset));
    let mut orientation = 1u8;
    for index in 0..count {
        let entry = offset + 2 + index * 12;
        if u16_at(entry) == 0x0112 && u16_at(entry + 2) == 3 && u16_at(entry + 4) >= 1 {
            orientation = u8::try_from(u16_at(entry + 8)).unwrap();
        }
    }
    (orientation, count)
}

// --- JPEG helpers ---------------------------------------------------------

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

fn jpeg_with_hidden_data() -> Vec<u8> {
    let base = encode(
        &DynamicImage::ImageRgb8(rgb_gradient(16, 12)),
        ImageFormat::Jpeg,
    );
    let exif = [b"Exif\0\0".as_slice(), &exif_with_secrets(6, "JPEGSEKRET")].concat();
    let mut out = base[..2].to_vec();
    out.extend_from_slice(&jpeg_segment(0xE1, &exif));
    out.extend_from_slice(&jpeg_segment(
        0xE1,
        b"http://ns.adobe.com/xap/1.0/\0<x:xmpmeta>XMPSEKRET</x:xmpmeta>",
    ));
    out.extend_from_slice(&jpeg_segment(
        0xE2,
        b"ICC_PROFILE\0\x01\x01ICC_DISPLAY_PROFILE",
    ));
    out.extend_from_slice(&jpeg_segment(0xE2, b"MPF\0MPFSEKRET"));
    out.extend_from_slice(&jpeg_segment(0xED, b"Photoshop 3.0\0IPTCSEKRET"));
    out.extend_from_slice(&jpeg_segment(0xEE, b"NOTAdobeAPP14SEKRET"));
    out.extend_from_slice(&jpeg_segment(0xFE, b"COMSEKRET"));
    out.extend_from_slice(&base[2..]);
    out
}

#[test]
fn jpeg_loses_hidden_data() {
    let input = jpeg_with_hidden_data();
    let cleaned = clean_image("image/jpeg", &input).unwrap();
    assert_eq!(cleaned.orientation, 6);
    assert!(!cleaned.animated);
    assert_eq!(
        decode(&input, ImageFormat::Jpeg),
        decode(&cleaned.bytes, ImageFormat::Jpeg)
    );

    for secret in [
        b"CameraX".as_slice(),
        b"48.8577",
        b"JPEGSEKRET",
        b"XMPSEKRET",
        b"MPFSEKRET",
        b"IPTCSEKRET",
        b"APP14SEKRET",
        b"COMSEKRET",
    ] {
        assert!(!contains(&cleaned.bytes, secret), "{secret:?} survived");
    }

    let segments = jpeg_segments(&cleaned.bytes);
    assert!(
        segments
            .iter()
            .any(|(m, c)| *m == 0xE0 && c.starts_with(b"JFIF\0")),
        "JFIF APP0 was lost"
    );
    assert!(
        segments
            .iter()
            .any(|(m, c)| *m == 0xE2 && c == b"ICC_PROFILE\0\x01\x01ICC_DISPLAY_PROFILE"),
        "ICC APP2 was changed"
    );
    let exif: Vec<&Vec<u8>> = segments
        .iter()
        .filter(|(m, c)| *m == 0xE1 && c.starts_with(b"Exif\0\0"))
        .map(|(_, c)| c)
        .collect();
    assert_eq!(exif.len(), 1);
    let tiff = &exif[0][6..];
    assert_eq!(tiff_orientation_and_count(tiff), (6, 1));
}

#[test]
fn jpeg_loses_the_video_after_its_end() {
    let mut input = encode(
        &DynamicImage::ImageRgb8(rgb_gradient(8, 8)),
        ImageFormat::Jpeg,
    );
    input.extend_from_slice(b"ftypmp42\0\0\0\0GPS +48.8577");
    let cleaned = clean_image("image/jpeg", &input).unwrap();
    assert!(!contains(&cleaned.bytes, b"ftypmp42"));
    assert!(!contains(&cleaned.bytes, b"48.8577"));
    assert!(cleaned.bytes.ends_with(&[0xFF, 0xD9]));
    assert_eq!(
        decode(&input, ImageFormat::Jpeg),
        decode(&cleaned.bytes, ImageFormat::Jpeg)
    );
}

fn jpeg_scan_positions(bytes: &[u8]) -> Vec<usize> {
    bytes
        .windows(2)
        .enumerate()
        .filter(|(_, pair)| pair[0] == 0xFF && pair[1] == 0xDA)
        .map(|(pos, _)| pos)
        .collect()
}

#[test]
fn progressive_jpeg_survives() {
    let input = std::fs::read(fixture("progressive.jpg")).unwrap();
    let scans = jpeg_scan_positions(&input);
    assert!(scans.len() > 1, "fixture must be a progressive JPEG");
    let cleaned = clean_image("image/jpeg", &input).unwrap();
    assert_eq!(cleaned.orientation, 1);
    assert!(!cleaned.animated);
    assert_eq!(jpeg_scan_positions(&cleaned.bytes).len(), scans.len());
    assert_eq!(
        decode(&input, ImageFormat::Jpeg),
        decode(&cleaned.bytes, ImageFormat::Jpeg)
    );
}

fn progressive_jpeg_with_between_scan_metadata() -> Vec<u8> {
    let base = std::fs::read(fixture("progressive.jpg")).unwrap();
    let scans = jpeg_scan_positions(&base);
    let insert_at = scans[1];
    let mut out = base[..insert_at].to_vec();
    out.extend_from_slice(&jpeg_segment(0xFE, b"SCANCOMSEKRET"));
    out.extend_from_slice(&jpeg_segment(
        0xE1,
        b"http://ns.adobe.com/xap/1.0/\0<x:xmpmeta>SCANXMPSEKRET</x:xmpmeta>",
    ));
    out.extend_from_slice(&jpeg_segment(0xEE, b"NOTAdobeSCANAPP14"));
    out.extend_from_slice(&base[insert_at..]);
    out
}

#[test]
fn progressive_jpeg_loses_metadata_between_scans() {
    let input = progressive_jpeg_with_between_scan_metadata();
    assert!(contains(&input, b"SCANCOMSEKRET"));
    assert!(contains(&input, b"SCANXMPSEKRET"));
    let scans = jpeg_scan_positions(&input);
    let cleaned = clean_image("image/jpeg", &input).unwrap();
    for secret in [
        b"SCANCOMSEKRET".as_slice(),
        b"SCANXMPSEKRET",
        b"NOTAdobeSCANAPP14",
    ] {
        assert!(!contains(&cleaned.bytes, secret), "{secret:?} survived");
    }
    assert_eq!(jpeg_scan_positions(&cleaned.bytes).len(), scans.len());
    assert_eq!(
        decode(&input, ImageFormat::Jpeg),
        decode(&cleaned.bytes, ImageFormat::Jpeg)
    );
}

#[test]
fn cmyk_jpeg_keeps_its_adobe_marker() {
    let input = std::fs::read(fixture("cmyk.jpg")).unwrap();
    assert!(contains(&input, b"CameraX"));
    assert!(contains(&input, b"CMYKSECRET"));
    let input_adobe: Vec<Vec<u8>> = jpeg_segments(&input)
        .into_iter()
        .filter(|(marker, contents)| *marker == 0xEE && contents.starts_with(b"Adobe"))
        .map(|(_, contents)| contents)
        .collect();
    assert_eq!(input_adobe.len(), 1);
    let cleaned = clean_image("image/jpeg", &input).unwrap();
    assert_eq!(cleaned.orientation, 1);
    assert_eq!(
        decode(&input, ImageFormat::Jpeg),
        decode(&cleaned.bytes, ImageFormat::Jpeg)
    );
    let output_adobe: Vec<Vec<u8>> = jpeg_segments(&cleaned.bytes)
        .into_iter()
        .filter(|(marker, contents)| *marker == 0xEE && contents.starts_with(b"Adobe"))
        .map(|(_, contents)| contents)
        .collect();
    assert_eq!(output_adobe, input_adobe);
    assert!(!contains(&cleaned.bytes, b"CameraX"));
    assert!(!contains(&cleaned.bytes, b"CMYKSECRET"));
    assert!(!contains(&cleaned.bytes, b"Exif\0\0"));
}

// --- PNG helpers ----------------------------------------------------------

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

fn png_chunks(bytes: &[u8]) -> Vec<([u8; 4], Vec<u8>)> {
    assert!(bytes.starts_with(PNG_SIG));
    let mut pos = PNG_SIG.len();
    let mut chunks = Vec::new();
    while pos + 12 <= bytes.len() {
        let len = u32::from_be_bytes(bytes[pos..pos + 4].try_into().unwrap()) as usize;
        let kind: [u8; 4] = bytes[pos + 4..pos + 8].try_into().unwrap();
        let data = bytes[pos + 8..pos + 8 + len].to_vec();
        chunks.push((kind, data));
        pos += 12 + len;
        if kind == *b"IEND" {
            break;
        }
    }
    chunks
}

fn png_file(chunks: &[([u8; 4], Vec<u8>)]) -> Vec<u8> {
    let mut out = PNG_SIG.to_vec();
    for (kind, data) in chunks {
        out.extend_from_slice(&png_chunk(kind, data));
    }
    out
}

fn png_with_hidden_data() -> Vec<u8> {
    let base = encode(
        &DynamicImage::ImageRgb8(rgb_gradient(4, 3)),
        ImageFormat::Png,
    );
    let base_chunks = png_chunks(&base);
    assert_eq!(base_chunks[0].0, *b"IHDR");
    let mut chunks = vec![base_chunks[0].clone()];
    let iccp = [b"test\0\0".as_slice(), &zlib_stored(b"ICC_DISPLAY_PROFILE")].concat();
    chunks.push((*b"iCCP", iccp));
    chunks.push((*b"tEXt", b"Comment\0HIDDEN text".to_vec()));
    chunks.push((
        *b"iTXt",
        b"XML:com.adobe.xmp\0\0\0\0\0<x:xmpmeta>XMPSEKRET</x:xmpmeta>".to_vec(),
    ));
    chunks.push((
        *b"zTXt",
        [b"Description\0\0".as_slice(), &zlib_stored(b"HIDDEN zTXt")].concat(),
    ));
    chunks.push((*b"tIME", vec![0x07, 0xEA, 12, 25, 12, 0, 0]));
    chunks.push((*b"eXIf", exif_with_secrets(6, "PNGSEKRET")));
    chunks.push((*b"prVt", b"HIDDEN private".to_vec()));
    chunks.extend_from_slice(&base_chunks[1..]);
    png_file(&chunks)
}

#[test]
fn png_loses_text_and_time() {
    let input = png_with_hidden_data();
    let cleaned = clean_image("image/png", &input).unwrap();
    assert_eq!(cleaned.orientation, 6);
    assert!(!cleaned.animated);
    assert_eq!(
        decode(&input, ImageFormat::Png),
        decode(&cleaned.bytes, ImageFormat::Png)
    );

    for secret in [
        b"HIDDEN".as_slice(),
        b"CameraX",
        b"48.8577",
        b"PNGSEKRET",
        b"XMPSEKRET",
        b"Description",
    ] {
        assert!(!contains(&cleaned.bytes, secret), "{secret:?} survived");
    }

    let input_chunks = png_chunks(&input);
    let input_iccp = input_chunks
        .iter()
        .find(|(kind, _)| *kind == *b"iCCP")
        .unwrap()
        .1
        .clone();
    let output_chunks = png_chunks(&cleaned.bytes);
    for kind in [*b"tEXt", *b"iTXt", *b"zTXt", *b"tIME", *b"prVt"] {
        assert!(
            !output_chunks.iter().any(|(k, _)| *k == kind),
            "{kind:?} survived"
        );
    }
    assert_eq!(
        output_chunks
            .iter()
            .find(|(kind, _)| *kind == *b"iCCP")
            .unwrap()
            .1,
        input_iccp
    );
    let exif = &output_chunks
        .iter()
        .find(|(kind, _)| *kind == *b"eXIf")
        .unwrap()
        .1;
    assert_eq!(tiff_orientation_and_count(exif), (6, 1));
}

// --- APNG helpers ---------------------------------------------------------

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

fn apng_with_hidden_data() -> Vec<u8> {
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
    let chunks = vec![
        (*b"IHDR", ihdr),
        (*b"acTL", actl),
        (*b"fcTL", fctl(0, 1, 10)),
        (*b"IDAT", zlib_stored(&frame0)),
        (*b"fcTL", fctl(1, 2, 10)),
        (*b"fdAT", fdat),
        (*b"IEND", Vec::new()),
    ];
    png_file(&chunks)
}

fn png_frames(bytes: &[u8]) -> Vec<(RgbaImage, Duration)> {
    let decoder = PngDecoder::new(Cursor::new(bytes.to_vec()))
        .unwrap()
        .apng()
        .unwrap();
    decoder
        .into_frames()
        .collect_frames()
        .unwrap()
        .into_iter()
        .map(|frame| {
            let delay: Duration = frame.delay().into();
            (frame.into_buffer(), delay)
        })
        .collect()
}

#[test]
fn apng_keeps_its_frames() {
    let input = apng_with_hidden_data();
    let input_frames = png_frames(&input);
    assert_eq!(input_frames.len(), 2);
    let cleaned = clean_image("image/png", &input).unwrap();
    assert!(cleaned.animated);
    assert_eq!(cleaned.orientation, 1);
    assert_eq!(
        decode(&input, ImageFormat::Png),
        decode(&cleaned.bytes, ImageFormat::Png)
    );
    let output_frames = png_frames(&cleaned.bytes);
    assert_eq!(output_frames, input_frames);

    let input_chunks = png_chunks(&input);
    let output_chunks = png_chunks(&cleaned.bytes);
    for kind in [*b"acTL", *b"fcTL", *b"fdAT"] {
        let expected: Vec<&Vec<u8>> = input_chunks
            .iter()
            .filter(|(k, _)| *k == kind)
            .map(|(_, d)| d)
            .collect();
        let actual: Vec<&Vec<u8>> = output_chunks
            .iter()
            .filter(|(k, _)| *k == kind)
            .map(|(_, d)| d)
            .collect();
        assert_eq!(actual, expected, "{kind:?} changed");
    }
}

// --- WebP helpers ---------------------------------------------------------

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
    assert_eq!(pos, bytes.len());
    chunks
}

fn webp_image_chunk_from(img: &DynamicImage) -> Vec<u8> {
    let bytes = encode(img, ImageFormat::WebP);
    let chunks = riff_chunks(&bytes);
    let (id, data) = chunks
        .into_iter()
        .find(|(id, _)| *id == *b"VP8 " || *id == *b"VP8L")
        .unwrap();
    riff_chunk(&id, &data)
}

fn webp_image_chunk(img: &RgbImage) -> Vec<u8> {
    webp_image_chunk_from(&DynamicImage::ImageRgb8(img.clone()))
}

fn webp_rgba_image_chunk(img: &RgbaImage) -> Vec<u8> {
    webp_image_chunk_from(&DynamicImage::ImageRgba8(img.clone()))
}

fn vp8x_chunk(flags: u8, width: u32, height: u32) -> Vec<u8> {
    let mut data = vec![flags, 0, 0, 0];
    data.extend_from_slice(&(width - 1).to_le_bytes()[..3]);
    data.extend_from_slice(&(height - 1).to_le_bytes()[..3]);
    riff_chunk(b"VP8X", &data)
}

fn webp_frames(bytes: &[u8]) -> Vec<(RgbaImage, Duration)> {
    let decoder = WebPDecoder::new(Cursor::new(bytes.to_vec())).unwrap();
    decoder
        .into_frames()
        .collect_frames()
        .unwrap()
        .into_iter()
        .map(|frame| {
            let delay: Duration = frame.delay().into();
            (frame.into_buffer(), delay)
        })
        .collect()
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
    let frame0 = webp_image_chunk(&red);
    let frame1 = webp_image_chunk(&blue);
    let unknown = riff_chunk(b"JUNK", b"ANMFSECRET");

    let mut anmf0 = anmf_header(100).to_vec();
    anmf0.extend_from_slice(&frame0);
    anmf0.extend_from_slice(&unknown);
    let mut anmf1 = anmf_header(250).to_vec();
    anmf1.extend_from_slice(&frame1);

    webp_file(&[
        vp8x_chunk(0x02, 2, 2),
        riff_chunk(b"ANIM", &[0, 0, 0, 0, 0, 0]),
        riff_chunk(b"ANMF", &anmf0),
        riff_chunk(b"ANMF", &anmf1),
    ])
}

#[test]
fn webp_keeps_its_animation() {
    let input = animated_webp();
    let input_frames = webp_frames(&input);
    assert_eq!(input_frames.len(), 2);
    let cleaned = clean_image("image/webp", &input).unwrap();
    assert!(cleaned.animated);
    assert_eq!(cleaned.orientation, 1);
    assert!(!contains(&cleaned.bytes, b"ANMFSECRET"));
    assert!(!contains(&cleaned.bytes, b"JUNK"));

    let output_chunks = riff_chunks(&cleaned.bytes);
    let output_frames = webp_frames(&cleaned.bytes);
    assert_eq!(output_frames, input_frames);

    let first = &output_chunks[0];
    assert_eq!(first.0, *b"VP8X");
    assert_eq!(first.1[0], 0x02, "the animation flag must stay set");
    let anmfs: Vec<Vec<u8>> = output_chunks
        .iter()
        .filter(|(kind, _)| *kind == *b"ANMF")
        .map(|(_, data)| data.clone())
        .collect();
    assert_eq!(anmfs.len(), 2);
    let red = RgbImage::from_pixel(2, 2, Rgb([255, 0, 0]));
    let blue = RgbImage::from_pixel(2, 2, Rgb([0, 0, 255]));
    let mut expected0 = anmf_header(100).to_vec();
    expected0.extend_from_slice(&webp_image_chunk(&red));
    let mut expected1 = anmf_header(250).to_vec();
    expected1.extend_from_slice(&webp_image_chunk(&blue));
    assert_eq!(anmfs, vec![expected0, expected1]);
}

fn animated_transparent_webp() -> Vec<u8> {
    let frame0_img = RgbaImage::from_fn(2, 2, |x, y| {
        if x == 0 && y == 0 {
            Rgba([255, 0, 0, 128])
        } else {
            Rgba([0, 255, 0, 255])
        }
    });
    let frame1_img = RgbaImage::from_pixel(2, 2, Rgba([0, 0, 255, 255]));
    let frame0 = webp_rgba_image_chunk(&frame0_img);
    let frame1 = webp_rgba_image_chunk(&frame1_img);
    let mut anmf0 = anmf_header(100).to_vec();
    anmf0.extend_from_slice(&frame0);
    let mut anmf1 = anmf_header(250).to_vec();
    anmf1.extend_from_slice(&frame1);
    webp_file(&[
        vp8x_chunk(0x12, 2, 2),
        riff_chunk(b"ANIM", &[0, 0, 0, 0, 0, 0]),
        riff_chunk(b"ANMF", &anmf0),
        riff_chunk(b"ANMF", &anmf1),
    ])
}

#[test]
fn animated_transparent_webp_keeps_its_alpha_flag() {
    let input = animated_transparent_webp();
    let input_frames = webp_frames(&input);
    assert_eq!(input_frames.len(), 2);
    assert!(
        input_frames[0].0.get_pixel(0, 0)[3] < 255,
        "the test frame must contain transparency"
    );
    let cleaned = clean_image("image/webp", &input).unwrap();
    assert!(cleaned.animated);
    let output_chunks = riff_chunks(&cleaned.bytes);
    assert_eq!(output_chunks[0].0, *b"VP8X");
    assert_eq!(
        output_chunks[0].1[0], 0x12,
        "the alpha and animation flags must be kept"
    );
    assert_eq!(webp_frames(&cleaned.bytes), input_frames);
}

fn still_webp_with_metadata() -> Vec<u8> {
    let img = rgb_gradient(4, 3);
    let image = webp_image_chunk(&img);
    let icc = riff_chunk(b"ICCP", b"WEBP_ICC_PROFILE");
    let exif = riff_chunk(b"EXIF", &exif_with_secrets(1, "WEBPEXIFSEKRET"));
    let xmp = riff_chunk(b"XMP ", b"<x:xmpmeta>WEBPXMPSEKRET</x:xmpmeta>");
    webp_file(&[vp8x_chunk(0x2C, 4, 3), image, icc, exif, xmp])
}

#[test]
fn still_webp_loses_exif_and_xmp() {
    let input = still_webp_with_metadata();
    let cleaned = clean_image("image/webp", &input).unwrap();
    assert!(!cleaned.animated);
    assert_eq!(cleaned.orientation, 1);
    assert_eq!(
        decode(&input, ImageFormat::WebP),
        decode(&cleaned.bytes, ImageFormat::WebP)
    );
    for secret in [
        b"CameraX".as_slice(),
        b"48.8577",
        b"WEBPEXIFSEKRET",
        b"WEBPXMPSEKRET",
    ] {
        assert!(!contains(&cleaned.bytes, secret), "{secret:?} survived");
    }

    let input_chunks = riff_chunks(&input);
    let input_icc = input_chunks
        .iter()
        .find(|(kind, _)| *kind == *b"ICCP")
        .unwrap()
        .1
        .clone();
    let output_chunks = riff_chunks(&cleaned.bytes);
    assert_eq!(output_chunks[0].0, *b"VP8X");
    assert_eq!(
        output_chunks[0].1[0], 0x20,
        "only the ICC flag must remain set"
    );
    assert_eq!(output_chunks[0].1[0] & 0x0C, 0, "EXIF and XMP flags remain");
    assert!(
        !output_chunks
            .iter()
            .any(|(kind, _)| *kind == *b"EXIF" || *kind == *b"XMP ")
    );
    assert_eq!(
        output_chunks
            .iter()
            .find(|(kind, _)| *kind == *b"ICCP")
            .unwrap()
            .1,
        input_icc
    );
}

// --- GIF helpers ----------------------------------------------------------

fn extension(label: u8, blocks: &[&[u8]]) -> Vec<u8> {
    let mut out = vec![0x21, label];
    for block in blocks {
        out.push(u8::try_from(block.len()).unwrap());
        out.extend_from_slice(block);
    }
    out.push(0);
    out
}

fn gif_gct_end(gif: &[u8]) -> usize {
    let packed = gif[10];
    let mut pos = 13;
    if packed & 0x80 != 0 {
        pos += 3 * (1usize << ((packed & 0x07) + 1));
    }
    pos
}

fn base_gif() -> Vec<u8> {
    let mut base = Vec::new();
    {
        let mut encoder = GifEncoder::new(&mut base);
        encoder.set_repeat(Repeat::Finite(3)).unwrap();
        encoder
            .encode_frames([
                Frame::from_parts(
                    RgbaImage::from_pixel(4, 4, Rgba([255, 0, 0, 255])),
                    0,
                    0,
                    Delay::from_numer_denom_ms(60, 1),
                ),
                Frame::from_parts(
                    RgbaImage::from_pixel(4, 4, Rgba([0, 0, 255, 255])),
                    0,
                    0,
                    Delay::from_numer_denom_ms(120, 1),
                ),
            ])
            .unwrap();
    }
    base
}

fn gif_with_hidden_data() -> Vec<u8> {
    let base = base_gif();
    let insert_at = gif_gct_end(&base);
    let mut extras = Vec::new();
    extras.extend_from_slice(&extension(0xFE, &[b"GIFCOMMENTSEKRET"]));
    extras.extend_from_slice(&extension(
        0x01,
        &[&[0, 0, 0, 0, 0, 16, 0, 16, 8, 8, 0, 0], b"PLAINTEXTSEKRET"],
    ));
    extras.extend_from_slice(&extension(
        0xFF,
        &[b"XMP DataXMP", b"<x:xmpmeta>GIFXMPSEKRET</x:xmpmeta>"],
    ));
    let mut out = base[..insert_at].to_vec();
    out.extend_from_slice(&extras);
    out.extend_from_slice(&base[insert_at..]);
    out.extend_from_slice(b"TRAILINGSEKRET");
    out
}

fn gif_frames(bytes: &[u8]) -> (u32, Vec<(RgbaImage, Duration)>) {
    let decoder = GifDecoder::new(Cursor::new(bytes.to_vec())).unwrap();
    let loops = match decoder.loop_count() {
        LoopCount::Finite(count) => count.get(),
        LoopCount::Infinite => 0,
    };
    let frames = decoder
        .into_frames()
        .collect_frames()
        .unwrap()
        .into_iter()
        .map(|frame| {
            let delay: Duration = frame.delay().into();
            (frame.into_buffer(), delay)
        })
        .collect();
    (loops, frames)
}

#[test]
fn gif_keeps_frames_and_loop_count() {
    let input = gif_with_hidden_data();
    let (input_loops, input_frames) = gif_frames(&input);
    assert_eq!(input_loops, 3);
    assert_eq!(input_frames.len(), 2);
    let cleaned = clean_image("image/gif", &input).unwrap();
    assert!(cleaned.animated);
    assert_eq!(cleaned.orientation, 1);
    let (output_loops, output_frames) = gif_frames(&cleaned.bytes);
    assert_eq!(output_loops, 3);
    assert_eq!(output_frames, input_frames);

    for secret in [
        b"GIFCOMMENTSEKRET".as_slice(),
        b"PLAINTEXTSEKRET",
        b"GIFXMPSEKRET",
        b"XMP DataXMP",
        b"TRAILINGSEKRET",
    ] {
        assert!(!contains(&cleaned.bytes, secret), "{secret:?} survived");
    }
    assert!(cleaned.bytes.ends_with(&[0x3B]));
    assert!(
        contains(&cleaned.bytes, b"NETSCAPE2.0\x03\x01\x03\x00"),
        "loop count 3 was not kept"
    );

    let mut still = Vec::new();
    {
        let mut encoder = GifEncoder::new(&mut still);
        encoder
            .encode_frame(Frame::new(RgbaImage::from_pixel(
                2,
                2,
                Rgba([10, 20, 30, 255]),
            )))
            .unwrap();
    }
    let cleaned_still = clean_image("image/gif", &still).unwrap();
    assert!(cleaned_still.animated, "every GIF counts as animated");
}

// --- damaged files and idempotence ---------------------------------------

#[test]
fn trailing_bytes_after_png_and_webp_are_dropped() {
    let png = png_with_hidden_data();
    let png_clean = clean_image("image/png", &png).unwrap();
    let mut png_trailing = png;
    png_trailing.extend_from_slice(b"PNGTRAILSEKRET");
    let png_cleaned = clean_image("image/png", &png_trailing).unwrap();
    assert!(!contains(&png_cleaned.bytes, b"PNGTRAILSEKRET"));
    assert_eq!(png_cleaned.bytes, png_clean.bytes);
    assert_eq!(
        decode(&png_trailing, ImageFormat::Png),
        decode(&png_cleaned.bytes, ImageFormat::Png)
    );

    let webp = still_webp_with_metadata();
    let webp_clean = clean_image("image/webp", &webp).unwrap();
    let mut webp_trailing = webp;
    webp_trailing.extend_from_slice(b"WEBPTRAILSEKRET");
    let webp_cleaned = clean_image("image/webp", &webp_trailing).unwrap();
    assert!(!contains(&webp_cleaned.bytes, b"WEBPTRAILSEKRET"));
    assert_eq!(webp_cleaned.bytes, webp_clean.bytes);
    assert_eq!(
        decode(&webp_trailing, ImageFormat::WebP),
        decode(&webp_cleaned.bytes, ImageFormat::WebP)
    );
}

#[test]
fn damaged_files_are_refused() {
    let cases = [
        (
            "image/jpeg",
            encode(
                &DynamicImage::ImageRgb8(rgb_gradient(4, 4)),
                ImageFormat::Jpeg,
            ),
        ),
        ("image/png", png_with_hidden_data()),
        ("image/gif", base_gif()),
        ("image/webp", still_webp_with_metadata()),
    ];
    for (mime, bytes) in cases {
        for cut in 0..bytes.len() {
            let result = clean_image(mime, &bytes[..cut]);
            assert!(
                matches!(result, Err(CleanError::NotCleanable)),
                "{mime} truncated to {cut} was not refused: {result:?}"
            );
        }
    }
}

#[test]
fn clean_twice_is_the_same() {
    let mut webp_rotated = {
        let img = rgb_gradient(4, 3);
        let image = webp_image_chunk(&img);
        let icc = riff_chunk(b"ICCP", b"WEBP_ICC_PROFILE");
        let exif = riff_chunk(b"EXIF", &exif_with_secrets(6, "TWICESEKRET"));
        let xmp = riff_chunk(b"XMP ", b"<x:xmpmeta>TWICEXMP</x:xmpmeta>");
        webp_file(&[vp8x_chunk(0x2C, 4, 3), image, icc, exif, xmp])
    };
    // A rotated WebP also keeps its orientation.
    let rotated = clean_image("image/webp", &webp_rotated).unwrap();
    assert_eq!(rotated.orientation, 6);
    webp_rotated = rotated.bytes;

    let cases = [
        ("image/jpeg", jpeg_with_hidden_data()),
        ("image/jpeg", progressive_jpeg_with_between_scan_metadata()),
        ("image/png", png_with_hidden_data()),
        ("image/png", apng_with_hidden_data()),
        ("image/webp", still_webp_with_metadata()),
        ("image/webp", animated_webp()),
        ("image/webp", animated_transparent_webp()),
        ("image/webp", webp_rotated),
        ("image/gif", gif_with_hidden_data()),
    ];
    for (mime, input) in cases {
        let first = clean_image(mime, &input).unwrap();
        let second = clean_image(mime, &first.bytes).unwrap();
        assert_eq!(second.bytes, first.bytes, "{mime} is not idempotent");
        assert_eq!(second.animated, first.animated, "{mime}");
        assert_eq!(second.orientation, first.orientation, "{mime}");
    }
}
