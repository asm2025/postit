//! Making a smaller copy of a still image for a platform that asks for one.

use async_trait::async_trait;
use bytes::Bytes;

use crate::{MediaAsset, MediaError, MediaKind};

/// Whether `asset` is a still JPEG, PNG, or WebP that shrinking can handle. GIFs are always
/// animated here, and animated images and videos would lose their motion.
#[must_use]
pub fn shrinkable_image(asset: &MediaAsset) -> bool {
    asset.kind == MediaKind::Image
        && !asset.animated
        && matches!(
            asset.mime.to_ascii_lowercase().as_str(),
            "image/jpeg" | "image/png" | "image/webp"
        )
}

/// The width times the height of `asset`, when both are known.
#[must_use]
pub fn pixel_count(asset: &MediaAsset) -> Option<u64> {
    asset
        .width
        .zip(asset.height)
        .map(|(width, height)| u64::from(width) * u64::from(height))
}

/// Where the image to shrink comes from: a stored asset or bytes held in memory.
#[derive(Debug)]
pub enum ImageSource<'a> {
    /// A stored asset, read through the media store the shrinker was built with.
    Asset(&'a MediaAsset),
    /// Image bytes already in memory.
    Bytes(Bytes),
}

/// The limits a smaller copy must meet.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ImageLimits {
    /// Largest file size allowed, in bytes.
    pub max_bytes: u64,
    /// Largest pixel count (width times height) allowed, when the platform limits pixels.
    pub max_pixels: Option<u64>,
}

/// An image ready to send: either the original bytes or a smaller copy made from them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PreparedImage {
    /// The file bytes.
    pub bytes: Bytes,
    /// The MIME type of `bytes`.
    pub mime: String,
    /// Displayed width in pixels, after rotation, when known.
    pub width: Option<u32>,
    /// Displayed height in pixels, after rotation, when known.
    pub height: Option<u32>,
}

/// Why a smaller copy could not be made.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ShrinkError {
    /// The source image has more pixels than the shrinker allows it to decode.
    #[error("the image has too many pixels to shrink")]
    SourceTooLarge,
    /// The source image could not be read or is not a still image format that can be shrunk.
    #[error("the image could not be read")]
    Unreadable,
    /// No reasonable smaller copy fits the limits.
    #[error("the image could not be made to fit the limits")]
    DoesNotFit,
    /// Reading the stored file failed.
    #[error("the stored image could not be read: {0}")]
    Storage(MediaError),
}

/// Makes a smaller copy of a still image so it fits a platform's byte and pixel limits.
///
/// An image already within the limits is returned as stored. An image over a limit is
/// decoded, rotated upright, and re-encoded: opaque images become JPEG (lowering quality
/// before dimensions) and images with real transparency become PNG (lowering dimensions
/// only). An RGB color profile is kept; other profiles and all other metadata are dropped.
#[async_trait]
pub trait ImageShrinker: Send + Sync {
    /// The largest source image, in pixels, the shrinker will decode.
    fn max_source_pixels(&self) -> u64;

    /// Returns `source` as stored when it is within `limits`, or a smaller copy that fits.
    ///
    /// # Errors
    ///
    /// [`ShrinkError::SourceTooLarge`] when shrinking is needed and the source exceeds
    /// [`ImageShrinker::max_source_pixels`] (checked before decoding);
    /// [`ShrinkError::Unreadable`] when the source cannot be decoded;
    /// [`ShrinkError::DoesNotFit`] when no reasonable smaller copy fits; or
    /// [`ShrinkError::Storage`] when a stored asset cannot be read.
    async fn shrink(
        &self,
        source: ImageSource<'_>,
        limits: ImageLimits,
    ) -> Result<PreparedImage, ShrinkError>;
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    #[test]
    fn shrink_error_display_names_the_cause() {
        assert!(
            ShrinkError::SourceTooLarge
                .to_string()
                .contains("too many pixels")
        );
        assert!(
            ShrinkError::Unreadable
                .to_string()
                .contains("could not be read")
        );
        assert!(ShrinkError::DoesNotFit.to_string().contains("fit"));
        let storage = ShrinkError::Storage(MediaError::NotFound);
        assert!(storage.to_string().contains("not found"));
    }
}
