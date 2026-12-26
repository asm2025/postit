//! Making smaller copies of large photos for platforms with tighter limits.

use std::io::Cursor;
use std::sync::{Arc, OnceLock};

use async_trait::async_trait;
use bytes::Bytes;
use futures::StreamExt;
use image::codecs::jpeg::JpegEncoder;
use image::codecs::png::PngEncoder;
use image::metadata::Orientation;
use image::{
    DynamicImage, ExtendedColorType, ImageEncoder as _, ImageFormat, ImageReader, RgbImage,
    RgbaImage,
};
use img_parts::ImageICC as _;
use img_parts::jpeg::Jpeg as JpegParts;
use img_parts::png::Png as PngParts;
use postit_core::{
    ImageLimits, ImageShrinker, ImageSource, MediaAsset, MediaError, MediaStore as _,
    PreparedImage, ShrinkError,
};
use tokio::sync::Semaphore;

use crate::clean::read_orientation;
use crate::storage::FsMediaStore;
use crate::thumbnail::decode_limits;

/// Default JPEG quality of a smaller copy. Quality is lowered before dimensions.
const JPEG_MAX_QUALITY: u8 = 85;
/// Lowest JPEG quality tried before the dimensions are lowered.
const JPEG_MIN_QUALITY: u8 = 30;
/// Fraction of the byte limit a quality estimate aims for, leaving room for model error.
const SIZE_SAFETY: f64 = 0.95;
/// Shorter than this, a copy is not a reasonable image any more.
const MIN_LONG_SIDE: u32 = 16;

/// One decode at a time per process, so a burst of publishes cannot exhaust the executor.
static DECODE_PERMIT: OnceLock<Arc<Semaphore>> = OnceLock::new();

fn decode_permit() -> Arc<Semaphore> {
    Arc::clone(DECODE_PERMIT.get_or_init(|| Arc::new(Semaphore::new(1))))
}

#[cfg(feature = "testkit")]
mod probe {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::Duration;

    static ACTIVE: AtomicUsize = AtomicUsize::new(0);
    static PEAK: AtomicUsize = AtomicUsize::new(0);

    pub(super) fn enter() {
        let now = ACTIVE.fetch_add(1, Ordering::SeqCst) + 1;
        PEAK.fetch_max(now, Ordering::SeqCst);
        // Widen the overlap window so a missing lock is caught reliably by the concurrency test.
        std::thread::sleep(Duration::from_millis(25));
    }

    pub(super) fn leave() {
        ACTIVE.fetch_sub(1, Ordering::SeqCst);
    }

    pub(super) fn reset() {
        PEAK.store(0, Ordering::SeqCst);
    }

    pub(super) fn peak() -> usize {
        PEAK.load(Ordering::SeqCst)
    }
}

#[cfg(feature = "testkit")]
pub(crate) fn reset_decode_peak() {
    probe::reset();
}

#[cfg(feature = "testkit")]
pub(crate) fn decode_peak() -> usize {
    probe::peak()
}

/// Makes smaller copies of still images. Decoding runs off the async threads, one image at a
/// time per process, under the same decoder limits the thumbnailer uses.
#[derive(Debug, Clone)]
pub struct Shrinker {
    store: Arc<FsMediaStore>,
    max_source_pixels: u64,
}

impl Shrinker {
    /// A shrinker reading stored assets from `store` and refusing to decode any image with
    /// more than `max_source_pixels` pixels when a smaller copy is needed.
    #[must_use]
    pub fn new(store: Arc<FsMediaStore>, max_source_pixels: u64) -> Self {
        Self {
            store,
            max_source_pixels,
        }
    }

    async fn load(&self, asset: &MediaAsset) -> Result<Bytes, ShrinkError> {
        let mut stream = self.store.open(asset).await.map_err(ShrinkError::Storage)?;
        let mut out = Vec::new();
        while let Some(chunk) = stream.next().await {
            let chunk =
                chunk.map_err(|err| ShrinkError::Storage(MediaError::Io(err.to_string())))?;
            out.extend_from_slice(&chunk);
        }
        Ok(Bytes::from(out))
    }

    async fn shrink_asset(
        &self,
        asset: &MediaAsset,
        limits: ImageLimits,
    ) -> Result<PreparedImage, ShrinkError> {
        let known_pixels = asset
            .width
            .zip(asset.height)
            .map(|(w, h)| u64::from(w) * u64::from(h));
        if within(asset.bytes, known_pixels, limits) {
            let bytes = self.load(asset).await?;
            let (width, height) = asset_display_dimensions(asset, &bytes)?;
            return Ok(PreparedImage {
                bytes,
                mime: asset.mime.clone(),
                width,
                height,
            });
        }
        if asset.animated {
            return Err(ShrinkError::Unreadable);
        }
        if known_pixels.is_some_and(|pixels| pixels > self.max_source_pixels) {
            return Err(ShrinkError::SourceTooLarge);
        }
        let bytes = self.load(asset).await?;
        let (width, height) = image_dimensions(&bytes)?;
        let pixels = u64::from(width) * u64::from(height);
        if within(bytes.len() as u64, Some(pixels), limits) {
            let (width, height) = asset_display_dimensions(asset, &bytes)?;
            return Ok(PreparedImage {
                bytes,
                mime: asset.mime.clone(),
                width,
                height,
            });
        }
        if pixels > self.max_source_pixels {
            return Err(ShrinkError::SourceTooLarge);
        }
        self.shrink_loaded(bytes, limits).await
    }

    async fn shrink_bytes(
        &self,
        bytes: Bytes,
        limits: ImageLimits,
    ) -> Result<PreparedImage, ShrinkError> {
        let (width, height) = image_dimensions(&bytes)?;
        let format = image::guess_format(&bytes).map_err(|_| ShrinkError::Unreadable)?;
        let mime = mime_for(format).ok_or(ShrinkError::Unreadable)?;
        let pixels = u64::from(width) * u64::from(height);
        if within(bytes.len() as u64, Some(pixels), limits) {
            let (width, height) = displayed_dimensions(width, height, orientation_of(&bytes));
            return Ok(PreparedImage {
                bytes,
                mime: mime.to_owned(),
                width: Some(width),
                height: Some(height),
            });
        }
        if pixels > self.max_source_pixels {
            return Err(ShrinkError::SourceTooLarge);
        }
        self.shrink_loaded(bytes, limits).await
    }

    async fn shrink_loaded(
        &self,
        bytes: Bytes,
        limits: ImageLimits,
    ) -> Result<PreparedImage, ShrinkError> {
        let permit = decode_permit()
            .acquire_owned()
            .await
            .map_err(|_| ShrinkError::DoesNotFit)?;
        tokio::task::spawn_blocking(move || {
            let _permit = permit;
            shrink_image(bytes, limits)
        })
        .await
        .map_err(|_| ShrinkError::Unreadable)?
    }
}

#[async_trait]
impl ImageShrinker for Shrinker {
    fn max_source_pixels(&self) -> u64 {
        self.max_source_pixels
    }

    async fn shrink(
        &self,
        source: ImageSource<'_>,
        limits: ImageLimits,
    ) -> Result<PreparedImage, ShrinkError> {
        match source {
            ImageSource::Asset(asset) => self.shrink_asset(asset, limits).await,
            ImageSource::Bytes(bytes) => self.shrink_bytes(bytes, limits).await,
        }
    }
}

fn mime_for(format: ImageFormat) -> Option<&'static str> {
    match format {
        ImageFormat::Jpeg => Some("image/jpeg"),
        ImageFormat::Png => Some("image/png"),
        ImageFormat::Gif => Some("image/gif"),
        ImageFormat::WebP => Some("image/webp"),
        _ => None,
    }
}

fn within(bytes: u64, pixels: Option<u64>, limits: ImageLimits) -> bool {
    if bytes > limits.max_bytes {
        return false;
    }
    match limits.max_pixels {
        None => true,
        Some(max) => pixels.is_some_and(|actual| actual <= max),
    }
}

fn image_dimensions(bytes: &[u8]) -> Result<(u32, u32), ShrinkError> {
    let size = imagesize::blob_size(bytes).map_err(|_| ShrinkError::Unreadable)?;
    let width = u32::try_from(size.width).map_err(|_| ShrinkError::Unreadable)?;
    let height = u32::try_from(size.height).map_err(|_| ShrinkError::Unreadable)?;
    if width == 0 || height == 0 {
        return Err(ShrinkError::Unreadable);
    }
    Ok((width, height))
}

fn is_rgb_profile(profile: &[u8]) -> bool {
    profile
        .get(16..20)
        .is_some_and(|space| space == &b"RGB "[..])
}

fn orientation_of(bytes: &Bytes) -> u8 {
    img_parts::DynImage::from_bytes(bytes.clone())
        .ok()
        .flatten()
        .as_ref()
        .and_then(img_parts::ImageEXIF::exif)
        .map_or(1, |tiff| read_orientation(&tiff))
}

fn displayed_dimensions(width: u32, height: u32, orientation: u8) -> (u32, u32) {
    if matches!(orientation, 5..=8) {
        (height, width)
    } else {
        (width, height)
    }
}

fn asset_display_dimensions(
    asset: &MediaAsset,
    bytes: &Bytes,
) -> Result<(Option<u32>, Option<u32>), ShrinkError> {
    if let (Some(width), Some(height)) = (asset.width, asset.height) {
        return Ok((Some(width), Some(height)));
    }
    // The stored pair is used only when both are present: taking one stored value beside one
    // parsed value could mix raw and displayed (rotation-adjusted) dimensions.
    let (width, height) = image_dimensions(bytes)?;
    let (width, height) = displayed_dimensions(width, height, orientation_of(bytes));
    Ok((Some(width), Some(height)))
}

fn shrink_image(bytes: Bytes, limits: ImageLimits) -> Result<PreparedImage, ShrinkError> {
    let format = image::guess_format(&bytes).map_err(|_| ShrinkError::Unreadable)?;
    if !matches!(
        format,
        ImageFormat::Jpeg | ImageFormat::Png | ImageFormat::WebP
    ) {
        return Err(ShrinkError::Unreadable);
    }
    let meta = img_parts::DynImage::from_bytes(bytes.clone())
        .ok()
        .flatten();
    if let Some(meta) = &meta {
        let animated = match meta {
            img_parts::DynImage::Png(png) => png.chunk_by_type(*b"acTL").is_some(),
            img_parts::DynImage::WebP(webp) => {
                webp.has_chunk(img_parts::webp::CHUNK_ANIM)
                    || webp.has_chunk(img_parts::webp::CHUNK_ANMF)
            }
            img_parts::DynImage::Jpeg(_) => false,
        };
        if animated {
            return Err(ShrinkError::Unreadable);
        }
    }
    let orientation = meta
        .as_ref()
        .and_then(img_parts::ImageEXIF::exif)
        .map_or(1, |tiff| read_orientation(&tiff));
    let icc = meta
        .as_ref()
        .and_then(img_parts::ImageICC::icc_profile)
        .filter(|profile| is_rgb_profile(profile))
        .map(|profile| profile.to_vec());

    let mut reader = ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|_| ShrinkError::Unreadable)?;
    reader.limits(decode_limits());
    #[cfg(feature = "testkit")]
    probe::enter();
    let decoded = reader.decode();
    #[cfg(feature = "testkit")]
    probe::leave();
    let mut image = decoded.map_err(|_| ShrinkError::Unreadable)?;
    if let Some(orientation) = Orientation::from_exif(orientation) {
        image.apply_orientation(orientation);
    }

    let rgba = if image.color().has_alpha() {
        Some(image.to_rgba8())
    } else {
        None
    };
    let transparent = rgba
        .as_ref()
        .is_some_and(|image| image.pixels().any(|pixel| pixel[3] < 255));
    match (transparent, rgba) {
        (true, Some(rgba)) => shrink_png(&rgba, limits, icc.as_deref()),
        (_, Some(rgba)) => {
            let rgb = DynamicImage::ImageRgba8(rgba).into_rgb8();
            shrink_jpeg(rgb, limits, icc.as_deref())
        }
        (_, None) => shrink_jpeg(image.into_rgb8(), limits, icc.as_deref()),
    }
}

fn shrink_jpeg(
    original: RgbImage,
    limits: ImageLimits,
    icc: Option<&[u8]>,
) -> Result<PreparedImage, ShrinkError> {
    let original = DynamicImage::ImageRgb8(original);
    let (orig_w, orig_h) = (original.width(), original.height());
    let max_pixels = limits.max_pixels.unwrap_or(u64::MAX);
    let mut dims = fit_pixels(orig_w, orig_h, max_pixels).ok_or(ShrinkError::DoesNotFit)?;
    if dims.0.max(dims.1) < MIN_LONG_SIDE {
        return Err(ShrinkError::DoesNotFit);
    }
    loop {
        let resized = if dims == (orig_w, orig_h) {
            None
        } else {
            Some(original.resize_exact(dims.0, dims.1, image::imageops::FilterType::Triangle))
        };
        let current = match &resized {
            Some(image) => image,
            None => &original,
        };
        match try_jpeg_qualities(current, limits.max_bytes, icc)? {
            QualityFit::Fits(bytes) => {
                return Ok(PreparedImage {
                    bytes: Bytes::from(bytes),
                    mime: "image/jpeg".to_owned(),
                    width: Some(dims.0),
                    height: Some(dims.1),
                });
            }
            QualityFit::TooBig { smallest } => {
                if dims.0.max(dims.1) <= MIN_LONG_SIDE {
                    return Err(ShrinkError::DoesNotFit);
                }
                let factor = reduction_factor(limits.max_bytes, smallest);
                dims =
                    reduce_dimensions(dims, factor, max_pixels).ok_or(ShrinkError::DoesNotFit)?;
                if dims.0.max(dims.1) < MIN_LONG_SIDE {
                    return Err(ShrinkError::DoesNotFit);
                }
            }
        }
    }
}

fn shrink_png(
    original: &RgbaImage,
    limits: ImageLimits,
    icc: Option<&[u8]>,
) -> Result<PreparedImage, ShrinkError> {
    let (orig_w, orig_h) = original.dimensions();
    let max_pixels = limits.max_pixels.unwrap_or(u64::MAX);
    let mut dims = fit_pixels(orig_w, orig_h, max_pixels).ok_or(ShrinkError::DoesNotFit)?;
    if dims.0.max(dims.1) < MIN_LONG_SIDE {
        return Err(ShrinkError::DoesNotFit);
    }
    loop {
        let resized = if dims == (orig_w, orig_h) {
            None
        } else {
            Some(image::imageops::resize(
                original,
                dims.0,
                dims.1,
                image::imageops::FilterType::Triangle,
            ))
        };
        let current = match &resized {
            Some(image) => image,
            None => original,
        };
        let bytes = encode_png(current, icc)?;
        if bytes.len() as u64 <= limits.max_bytes {
            return Ok(PreparedImage {
                bytes: Bytes::from(bytes),
                mime: "image/png".to_owned(),
                width: Some(dims.0),
                height: Some(dims.1),
            });
        }
        if dims.0.max(dims.1) <= MIN_LONG_SIDE {
            return Err(ShrinkError::DoesNotFit);
        }
        let factor = reduction_factor(limits.max_bytes, bytes.len());
        dims = reduce_dimensions(dims, factor, max_pixels).ok_or(ShrinkError::DoesNotFit)?;
        if dims.0.max(dims.1) < MIN_LONG_SIDE {
            return Err(ShrinkError::DoesNotFit);
        }
    }
}

enum QualityFit {
    Fits(Vec<u8>),
    TooBig { smallest: usize },
}

fn try_jpeg_qualities(
    image: &DynamicImage,
    max_bytes: u64,
    icc: Option<&[u8]>,
) -> Result<QualityFit, ShrinkError> {
    let high = encode_jpeg(image, JPEG_MAX_QUALITY, icc)?;
    if high.len() as u64 <= max_bytes {
        return Ok(QualityFit::Fits(high));
    }
    let low = encode_jpeg(image, JPEG_MIN_QUALITY, icc)?;
    if low.len() as u64 > max_bytes {
        return Ok(QualityFit::TooBig {
            smallest: low.len(),
        });
    }
    let guess = estimate_quality(low.len(), high.len(), max_bytes);
    if guess <= JPEG_MIN_QUALITY {
        return Ok(QualityFit::Fits(low));
    }
    let bytes = encode_jpeg(image, guess, icc)?;
    if bytes.len() as u64 <= max_bytes {
        return Ok(QualityFit::Fits(bytes));
    }
    // The estimate overshot; step halfway down once to stay closer to the limit, then fall back
    // to the lowest quality that already fits.
    let lower = JPEG_MIN_QUALITY + (guess - JPEG_MIN_QUALITY) / 2;
    if lower <= JPEG_MIN_QUALITY {
        return Ok(QualityFit::Fits(low));
    }
    let bytes = encode_jpeg(image, lower, icc)?;
    if bytes.len() as u64 <= max_bytes {
        return Ok(QualityFit::Fits(bytes));
    }
    Ok(QualityFit::Fits(low))
}

#[allow(
    clippy::cast_precision_loss,
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss
)]
fn estimate_quality(low_len: usize, high_len: usize, max_bytes: u64) -> u8 {
    if high_len <= low_len {
        return JPEG_MIN_QUALITY;
    }
    let low = (low_len as f64).ln();
    let high = (high_len as f64).ln();
    let wanted = (max_bytes as f64 * SIZE_SAFETY).max(1.0).ln();
    let fraction = ((wanted - low) / (high - low)).clamp(0.0, 1.0);
    let span = f64::from(JPEG_MAX_QUALITY - JPEG_MIN_QUALITY);
    let quality = f64::from(JPEG_MIN_QUALITY) + fraction * span;
    quality
        .round()
        .clamp(f64::from(JPEG_MIN_QUALITY), f64::from(JPEG_MAX_QUALITY)) as u8
}

#[allow(clippy::cast_precision_loss)]
fn reduction_factor(max_bytes: u64, actual: usize) -> f64 {
    let ratio = (max_bytes as f64 / actual as f64) * SIZE_SAFETY;
    ratio.sqrt().clamp(0.01, 0.9)
}

/// An encoder or container failure on bytes this crate just produced is permanent. The
/// [`ShrinkError`] variants have no internal-error case; the image was readable but no fitting
/// copy could be written, so [`ShrinkError::DoesNotFit`] is the closest match.
fn encode_failed() -> ShrinkError {
    ShrinkError::DoesNotFit
}

fn encode_jpeg(
    image: &DynamicImage,
    quality: u8,
    icc: Option<&[u8]>,
) -> Result<Vec<u8>, ShrinkError> {
    let rgb = image.as_rgb8().ok_or_else(encode_failed)?;
    let mut out = Vec::new();
    JpegEncoder::new_with_quality(&mut out, quality)
        .encode(
            rgb.as_raw(),
            rgb.width(),
            rgb.height(),
            ExtendedColorType::Rgb8,
        )
        .map_err(|_| encode_failed())?;
    let Some(icc) = icc else {
        return Ok(out);
    };
    let mut jpeg = JpegParts::from_bytes(Bytes::from(out)).map_err(|_| encode_failed())?;
    jpeg.set_icc_profile(Some(Bytes::copy_from_slice(icc)));
    Ok(jpeg.encoder().bytes().to_vec())
}

fn encode_png(image: &RgbaImage, icc: Option<&[u8]>) -> Result<Vec<u8>, ShrinkError> {
    let mut out = Vec::new();
    PngEncoder::new(&mut out)
        .write_image(
            image.as_raw(),
            image.width(),
            image.height(),
            ExtendedColorType::Rgba8,
        )
        .map_err(|_| encode_failed())?;
    let Some(icc) = icc else {
        return Ok(out);
    };
    let mut png = PngParts::from_bytes(Bytes::from(out)).map_err(|_| encode_failed())?;
    png.set_icc_profile(Some(Bytes::copy_from_slice(icc)));
    Ok(png.encoder().bytes().to_vec())
}

#[allow(
    clippy::cast_precision_loss,
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss
)]
fn scaled_floor(value: u32, factor: f64) -> u32 {
    let scaled = (f64::from(value) * factor).floor();
    if scaled <= 1.0 {
        1
    } else if scaled >= f64::from(u32::MAX) {
        u32::MAX
    } else {
        scaled as u32
    }
}

#[allow(clippy::cast_precision_loss)]
fn fit_pixels(width: u32, height: u32, max_pixels: u64) -> Option<(u32, u32)> {
    let pixels = u64::from(width) * u64::from(height);
    if pixels <= max_pixels {
        return Some((width, height));
    }
    if max_pixels == 0 {
        return None;
    }
    let scale = (max_pixels as f64 / pixels as f64).sqrt();
    let mut new_width = scaled_floor(width, scale);
    let mut new_height = scaled_floor(height, scale);
    while u64::from(new_width) * u64::from(new_height) > max_pixels {
        if new_width >= new_height && new_width > 1 {
            new_width -= 1;
        } else if new_height > 1 {
            new_height -= 1;
        } else {
            return None;
        }
    }
    Some((new_width, new_height))
}

fn reduce_dimensions(
    (width, height): (u32, u32),
    factor: f64,
    max_pixels: u64,
) -> Option<(u32, u32)> {
    let mut new_width = scaled_floor(width, factor);
    let mut new_height = scaled_floor(height, factor);
    if (new_width, new_height) == (width, height) {
        if width >= height && width > 1 {
            new_width = width - 1;
        } else if height > 1 {
            new_height = height - 1;
        } else {
            return None;
        }
    }
    fit_pixels(new_width, new_height, max_pixels)
}
