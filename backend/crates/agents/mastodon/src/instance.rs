//! Mastodon's `/api/v2/instance` answer: the server's domain, version, and the limits an
//! account's formats use.
//!
//! Mastodon servers set their own limits, so each account keeps the formats built here from
//! its server's answer. Every value is read leniently: a missing, zero, negative, non-numeric,
//! or absurd value falls back to the descriptor's standard limit. The text length is capped
//! at 100,000.

use postit_agent_kit::{media_format, shrink_images, text_rules_composed};
use postit_core::{FormatId, FormatSpec, MediaKind, MediaRules, TextMeasure, TextRules};
use serde::Deserialize;
use serde_json::Value;

use crate::descriptor::{
    ATTACHMENTS_MAX, CAROUSEL_MAX, CAROUSEL_MIMES, CAROUSEL_MIN, IMAGE_MAX_BYTES, IMAGE_MAX_PIXELS,
    IMAGE_MIMES, TEXT_MAX, TEXT_MAX_LIMIT, VIDEO_MAX_BYTES, VIDEO_MAX_PIXELS, VIDEO_MIMES,
};

/// The largest image size a server may report, in bytes (1 GiB). Anything over is absurd.
const REPORTED_IMAGE_MAX_BYTES: u64 = 1_073_741_824;
/// The largest video size a server may report, in bytes (4 GiB). Anything over is absurd.
const REPORTED_VIDEO_MAX_BYTES: u64 = 4_294_967_296;
/// The largest pixel count a server may report (one billion pixels). Anything over is absurd.
const REPORTED_MAX_PIXELS: u64 = 1_000_000_000;

/// The `/api/v2/instance` answer, with the fields the agent reads kept as raw JSON.
///
/// Values are kept untyped so a server's odd answer falls back per field instead of failing
/// to parse the whole answer.
#[derive(Debug, Clone, Default, Deserialize)]
pub struct Instance {
    /// The server's canonical domain.
    #[serde(default)]
    pub domain: Option<Value>,
    /// The server's version string.
    #[serde(default)]
    pub version: Option<Value>,
    /// The server's configuration object.
    #[serde(default)]
    pub configuration: Option<Value>,
}

impl Instance {
    /// The server's canonical domain, when it gave a non-empty string.
    #[must_use]
    pub fn domain(&self) -> Option<&str> {
        self.domain
            .as_ref()
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|domain| !domain.is_empty())
    }

    /// The server's version, when it gave a non-empty string.
    #[must_use]
    pub fn version(&self) -> Option<&str> {
        self.version
            .as_ref()
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|version| !version.is_empty())
    }

    /// Whether the version is Mastodon 4.0 or later. A missing or unreadable version is
    /// accepted when the v2 instance answer itself exists.
    pub(crate) fn supports_v4(&self) -> bool {
        self.version()
            .and_then(major_version)
            .is_none_or(|major| major >= 4)
    }

    fn statuses(&self) -> Option<&Value> {
        self.configuration.as_ref()?.get("statuses")
    }

    fn media(&self) -> Option<&Value> {
        self.configuration.as_ref()?.get("media_attachments")
    }
}

fn major_version(version: &str) -> Option<u32> {
    let trimmed = version.trim().trim_start_matches(['v', 'V']);
    let digits: String = trimmed.chars().take_while(char::is_ascii_digit).collect();
    if digits.is_empty() {
        None
    } else {
        digits.parse().ok()
    }
}

fn positive_u64(object: Option<&Value>, key: &str) -> Option<u64> {
    object?.get(key)?.as_u64().filter(|value| *value > 0)
}

fn bounded_u64(object: Option<&Value>, key: &str, fallback: u64, max: u64) -> u64 {
    positive_u64(object, key)
        .filter(|value| *value <= max)
        .unwrap_or(fallback)
}

fn canonical_mime(mime: &str) -> &str {
    match mime {
        "image/jpg" | "image/pjpeg" => "image/jpeg",
        other => other,
    }
}

fn server_mimes(media: Option<&Value>) -> Option<Vec<String>> {
    let items = media?.get("supported_mime_types")?.as_array()?;
    let mimes: Vec<String> = items
        .iter()
        .filter_map(Value::as_str)
        .map(|mime| mime.trim().to_ascii_lowercase())
        .map(|mime| canonical_mime(&mime).to_owned())
        .filter(|mime| !mime.is_empty())
        .collect();
    (!mimes.is_empty()).then_some(mimes)
}

fn allowed_mimes(standard: &[&str], server: Option<&[String]>) -> Vec<String> {
    let standard_list = || standard.iter().map(|&mime| mime.to_owned()).collect();
    let Some(server) = server else {
        return standard_list();
    };
    let allowed: Vec<String> = standard
        .iter()
        .filter(|mime| server.iter().any(|reported| reported == *mime))
        .map(|&mime| mime.to_owned())
        .collect();
    if allowed.is_empty() {
        standard_list()
    } else {
        allowed
    }
}

fn text(max: u32, required: bool) -> TextRules {
    text_rules_composed(TextMeasure::MastodonWeighted, max, required)
}

fn images(min: u32, max: u32, mimes: Vec<String>, bytes: u64, pixels: u64) -> MediaRules {
    shrink_images(MediaRules {
        min_count: min,
        max_count: max,
        kinds: vec![MediaKind::Image],
        mime_types: mimes,
        max_bytes: Some(bytes),
        max_pixels: Some(pixels),
        ..MediaRules::none()
    })
}

fn video(mimes: Vec<String>, bytes: u64, pixels: u64) -> MediaRules {
    MediaRules {
        min_count: 1,
        max_count: 1,
        kinds: vec![MediaKind::Video],
        mime_types: mimes,
        max_bytes: Some(bytes),
        max_pixels: Some(pixels),
        ..MediaRules::none()
    }
}

/// The formats an account on `instance` publishes, from its server's reported limits.
///
/// Missing or absurd values fall back to the descriptor's standard limits. The text length is
/// capped at 100,000. A server allowing fewer than a carousel's minimum attachments drops the
/// carousel format.
#[must_use]
pub fn formats_from(instance: &Instance) -> Vec<FormatSpec> {
    let statuses = instance.statuses();
    let media = instance.media();

    let text_max = positive_u64(statuses, "max_characters").map_or(TEXT_MAX, |value| {
        u32::try_from(value.min(u64::from(TEXT_MAX_LIMIT))).unwrap_or(TEXT_MAX)
    });
    let attachments = positive_u64(statuses, "max_media_attachments")
        .map_or(ATTACHMENTS_MAX, |value| {
            u32::try_from(value.min(u64::from(ATTACHMENTS_MAX))).unwrap_or(ATTACHMENTS_MAX)
        });

    let image_bytes = bounded_u64(
        media,
        "image_size_limit",
        IMAGE_MAX_BYTES,
        REPORTED_IMAGE_MAX_BYTES,
    );
    let image_pixels = bounded_u64(
        media,
        "image_matrix_limit",
        IMAGE_MAX_PIXELS,
        REPORTED_MAX_PIXELS,
    );
    let video_bytes = bounded_u64(
        media,
        "video_size_limit",
        VIDEO_MAX_BYTES,
        REPORTED_VIDEO_MAX_BYTES,
    );
    let video_pixels = bounded_u64(
        media,
        "video_matrix_limit",
        VIDEO_MAX_PIXELS,
        REPORTED_MAX_PIXELS,
    );

    let reported = server_mimes(media);
    let reported = reported.as_deref();
    let image_mimes = allowed_mimes(IMAGE_MIMES, reported);
    let carousel_mimes = allowed_mimes(CAROUSEL_MIMES, reported);
    let video_mimes = allowed_mimes(VIDEO_MIMES, reported);

    let mut formats = vec![
        media_format(FormatId::Text, text(text_max, true), MediaRules::none()),
        media_format(
            FormatId::Image,
            text(text_max, false),
            images(1, 1, image_mimes, image_bytes, image_pixels),
        ),
    ];
    if attachments >= CAROUSEL_MIN {
        formats.push(media_format(
            FormatId::Carousel,
            text(text_max, false),
            images(
                CAROUSEL_MIN,
                attachments.min(CAROUSEL_MAX),
                carousel_mimes,
                image_bytes,
                image_pixels,
            ),
        ));
    }
    formats.push(media_format(
        FormatId::Video,
        text(text_max, false),
        video(video_mimes, video_bytes, video_pixels),
    ));
    formats
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn version_parsing() {
        let instance = |version: Value| Instance {
            version: Some(version),
            ..Instance::default()
        };
        assert!(instance(json!("4.0.0")).supports_v4());
        assert!(instance(json!("4.2.1+glitch")).supports_v4());
        assert!(instance(json!("v5.0.0")).supports_v4());
        assert!(!instance(json!("3.5.4")).supports_v4());
        assert!(!instance(json!("3")).supports_v4());
        assert!(instance(json!("nightly")).supports_v4());
        assert!(Instance::default().supports_v4());
    }

    #[test]
    fn major_version_reads_leading_digits() {
        assert_eq!(major_version("4.2.1"), Some(4));
        assert_eq!(major_version("v4.0.0"), Some(4));
        assert_eq!(major_version(" 12.0 "), Some(12));
        assert_eq!(major_version("glitch"), None);
        assert_eq!(major_version(""), None);
    }
}
