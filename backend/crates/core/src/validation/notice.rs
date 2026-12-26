//! Notices: facts about a post the user should know that do not block publishing.

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use super::engine::ValidationInput;
use super::format_pick::pick_format;
use crate::{
    FormatSpec, MediaAsset, MediaAssetId, MediaAssetState, MediaRules, pixel_count,
    shrinkable_image,
};

/// A fact about a post the user should know that does not block publishing.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[serde(rename_all = "snake_case")]
pub enum NoticeCode {
    /// A still image is over the platform's limit and will be sent as a smaller copy.
    /// Params: `media_id` (string), `bytes` (u64), `pixels` (u64), `max_bytes` (u64, only when
    /// over the byte limit), `max_pixels` (u64, only when over the pixel limit).
    ImageWillShrink,
}

impl NoticeCode {
    /// Every code, in declaration order.
    pub const ALL: &'static [NoticeCode] = &[NoticeCode::ImageWillShrink];

    /// The code's wire name.
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            NoticeCode::ImageWillShrink => "image_will_shrink",
        }
    }
}

/// One fact the user should know about a post's target, with the data a client needs to
/// explain it. A notice never blocks publishing.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
pub struct PostNotice {
    /// Which notice.
    pub code: NoticeCode,
    /// Where in the post, e.g. `media[1]`, `email.blocks[0]`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    /// Code-specific parameters (see [`NoticeCode`]).
    #[serde(default, skip_serializing_if = "Map::is_empty")]
    #[cfg_attr(feature = "openapi", schema(value_type = Object))]
    pub params: Map<String, Value>,
}

impl PostNotice {
    /// A notice with no path or parameters.
    #[must_use]
    pub fn new(code: NoticeCode) -> Self {
        Self {
            code,
            path: None,
            params: Map::new(),
        }
    }

    /// Sets where in the post the notice is.
    #[must_use]
    pub fn at(mut self, path: impl Into<String>) -> Self {
        self.path = Some(path.into());
        self
    }

    /// Adds a parameter.
    #[must_use]
    pub fn param(mut self, key: &str, value: impl Into<Value>) -> Self {
        self.params.insert(key.to_owned(), value.into());
        self
    }
}

/// Whether `rules` replace a size violation for `asset` with an `image_will_shrink` notice.
pub(super) fn will_shrink(asset: &MediaAsset, rules: &MediaRules) -> bool {
    rules.shrink_images && shrinkable_image(asset)
}

/// The notices for one target: every still image that will be sent as a smaller copy because
/// it is over the format's byte or pixel limit. Notices never block publishing.
#[must_use]
pub fn notices_for_target(input: &ValidationInput<'_>) -> Vec<PostNotice> {
    let resolved: Vec<&MediaAsset> = input
        .variant
        .media
        .iter()
        .filter_map(|item| find(input.media, item.asset))
        .collect();
    let Ok(format) = pick_format(input.descriptor, input.variant, &resolved) else {
        return Vec::new();
    };
    notices_for_format(input, format)
}

/// The notices for a target already matched to `format`.
pub(super) fn notices_for_format(
    input: &ValidationInput<'_>,
    format: &FormatSpec,
) -> Vec<PostNotice> {
    let variant = input.variant;
    let rules = &format.media;
    if !rules.shrink_images {
        return Vec::new();
    }
    let mut out = Vec::new();
    for (i, item) in variant.media.iter().enumerate() {
        let path = format!("media[{i}]");
        if let Some(asset) = find(input.media, item.asset)
            && let Some(notice) = notice_for(asset, rules, &path)
        {
            out.push(notice);
        }
    }
    if let Some(email) = &variant.email {
        for (i, block) in email.blocks.iter().enumerate() {
            let crate::EmailBlock::Image { asset, .. } = block else {
                continue;
            };
            let path = format!("email.blocks[{i}]");
            if let Some(found) = find(input.media, *asset)
                && let Some(notice) = notice_for(found, rules, &path)
            {
                out.push(notice);
            }
        }
    }
    out
}

fn find(media: &[MediaAsset], id: MediaAssetId) -> Option<&MediaAsset> {
    media.iter().find(|m| m.id == id)
}

fn notice_for(asset: &MediaAsset, rules: &MediaRules, path: &str) -> Option<PostNotice> {
    if asset.state != MediaAssetState::Ready
        || !rules.kinds.contains(&asset.kind)
        || (!rules.mime_types.is_empty()
            && !rules
                .mime_types
                .iter()
                .any(|mime| mime.eq_ignore_ascii_case(&asset.mime)))
        || !will_shrink(asset, rules)
    {
        return None;
    }
    let bytes_over = rules.max_bytes.filter(|&max| asset.bytes > max);
    let pixels = pixel_count(asset);
    let pixels_over = rules
        .max_pixels
        .filter(|&max| pixels.is_some_and(|actual| actual > max));
    if bytes_over.is_none() && pixels_over.is_none() {
        return None;
    }
    let mut notice = PostNotice::new(NoticeCode::ImageWillShrink)
        .at(path)
        .param("media_id", asset.id.to_string())
        .param("bytes", asset.bytes)
        .param("pixels", pixels.unwrap_or(0));
    if let Some(max) = bytes_over {
        notice = notice.param("max_bytes", max);
    }
    if let Some(max) = pixels_over {
        notice = notice.param("max_pixels", max);
    }
    Some(notice)
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::panic)]
mod tests {
    use std::collections::BTreeSet;

    use chrono::TimeZone;
    use serde_json::json;
    use uuid::Uuid;

    use super::*;
    use crate::{
        AccountId, AccountRef, AgentDescriptor, AgentKind, ConnectMethod, FormatId, FormatSpec,
        MediaItem, MediaKind, OptionsSchema, PlatformId, PostKind, Schedule, TextMeasure,
        TextRules, UserId, Variant, Violation, ViolationCode, validate_target,
    };

    fn descriptor(formats: Vec<FormatSpec>) -> AgentDescriptor {
        AgentDescriptor {
            platform: PlatformId::new("demo").unwrap(),
            display_name: "Demo".into(),
            icon_png: &[1],
            brand_color: "#112233".into(),
            kind: AgentKind::Broadcast,
            connect: ConnectMethod::Credentials(OptionsSchema::empty()),
            formats,
            capabilities: BTreeSet::new(),
            config_schema_version: 1,
            native_schedule: None,
            quota_buckets: Vec::new(),
            options_schema: OptionsSchema::empty(),
            guide: crate::ConnectGuide::default(),
        }
    }

    fn rules(shrink_images: bool) -> MediaRules {
        MediaRules {
            min_count: 1,
            max_count: 4,
            kinds: vec![MediaKind::Image, MediaKind::Video],
            mime_types: Vec::new(),
            max_bytes: Some(2_000_000),
            max_pixels: Some(4_000_000),
            shrink_images,
            ..MediaRules::none()
        }
    }

    fn format(id: FormatId, media: MediaRules) -> FormatSpec {
        FormatSpec {
            id,
            text: TextRules {
                measure: TextMeasure::Graphemes,
                max: 500,
                required: false,
                includes_link_and_tags: false,
            },
            media,
            selected_by: None,
        }
    }

    fn standard(shrink_images: bool) -> AgentDescriptor {
        descriptor(vec![
            format(FormatId::Image, rules(shrink_images)),
            format(FormatId::Video, rules(shrink_images)),
        ])
    }

    fn asset(mime: &str, animated: bool, bytes: u64, width: u32, height: u32) -> MediaAsset {
        MediaAsset {
            id: MediaAssetId::from_uuid(Uuid::from_u128(10)),
            owner_id: UserId::from_uuid(Uuid::from_u128(1)),
            kind: if mime.starts_with("video/") {
                MediaKind::Video
            } else {
                MediaKind::Image
            },
            mime: mime.to_owned(),
            bytes,
            width: Some(width),
            height: Some(height),
            duration_ms: None,
            sha256: None,
            state: MediaAssetState::Ready,
            animated,
            derived_from: None,
        }
    }

    fn variant(asset: &MediaAsset) -> Variant {
        Variant {
            target: AccountRef {
                platform: PlatformId::new("demo").unwrap(),
                account: AccountId::from_uuid(Uuid::from_u128(2)),
                remote_id: "remote".to_owned(),
            },
            kind: PostKind::Post,
            text: "hello".to_owned(),
            media: vec![MediaItem {
                asset: asset.id,
                alt_text: None,
            }],
            link: None,
            tags: Vec::new(),
            disclose_ai_generated: false,
            reply_to: None,
            email: None,
            options: serde_json::Map::new(),
        }
    }

    fn check(d: &AgentDescriptor, asset: &MediaAsset) -> (Vec<Violation>, Vec<PostNotice>) {
        let v = variant(asset);
        let input = ValidationInput {
            descriptor: d,
            options_schema: &d.options_schema,
            variant: &v,
            media: std::slice::from_ref(asset),
            schedule: Schedule::Now,
            now: chrono::Utc
                .with_ymd_and_hms(2026, 10, 18, 12, 0, 0)
                .unwrap(),
        };
        (validate_target(&input), notices_for_target(&input))
    }

    #[test]
    fn still_images_over_the_limit_are_noticed() {
        let d = standard(true);
        for mime in ["image/jpeg", "image/png", "image/webp"] {
            // Over the byte limit only.
            let bytes_only = asset(mime, false, 5_100_000, 100, 100);
            let (violations, notices) = check(&d, &bytes_only);
            assert!(violations.is_empty(), "{mime}: {violations:?}");
            assert_eq!(notices.len(), 1, "{mime}: {notices:?}");
            assert_eq!(notices[0].code, NoticeCode::ImageWillShrink);
            assert_eq!(notices[0].path.as_deref(), Some("media[0]"));
            assert_eq!(
                notices[0].params["media_id"],
                json!(bytes_only.id.to_string())
            );
            assert_eq!(notices[0].params["bytes"], json!(5_100_000));
            assert_eq!(notices[0].params["pixels"], json!(10_000));
            assert_eq!(notices[0].params["max_bytes"], json!(2_000_000));
            assert!(!notices[0].params.contains_key("max_pixels"));

            // Over the pixel limit only.
            let pixels_only = asset(mime, false, 1_000_000, 3_000, 2_000);
            let (violations, notices) = check(&d, &pixels_only);
            assert!(violations.is_empty(), "{mime}: {violations:?}");
            assert_eq!(notices.len(), 1, "{mime}: {notices:?}");
            assert_eq!(notices[0].code, NoticeCode::ImageWillShrink);
            assert_eq!(notices[0].params["pixels"], json!(6_000_000));
            assert_eq!(notices[0].params["max_pixels"], json!(4_000_000));
            assert!(!notices[0].params.contains_key("max_bytes"));

            // Over both: still one notice, naming both limits.
            let both = asset(mime, false, 5_100_000, 3_000, 2_000);
            let (violations, notices) = check(&d, &both);
            assert!(violations.is_empty(), "{mime}: {violations:?}");
            assert_eq!(notices.len(), 1, "{mime}: {notices:?}");
            assert_eq!(notices[0].params["max_bytes"], json!(2_000_000));
            assert_eq!(notices[0].params["max_pixels"], json!(4_000_000));

            // Within both limits: no notice.
            let fits = asset(mime, false, 1_000_000, 1_000, 1_000);
            let (violations, notices) = check(&d, &fits);
            assert!(violations.is_empty(), "{mime}: {violations:?}");
            assert!(notices.is_empty(), "{mime}: {notices:?}");
        }
    }

    #[test]
    fn animated_images_and_videos_stay_violations() {
        let d = standard(true);
        let not_shrunk = [
            ("image/gif", true, "GIF"),
            ("image/webp", true, "animated WebP"),
            ("image/png", true, "animated PNG"),
            ("video/mp4", false, "video"),
        ];
        for (mime, animated, label) in not_shrunk {
            let too_big = asset(mime, animated, 5_100_000, 100, 100);
            let (violations, notices) = check(&d, &too_big);
            assert_eq!(
                violations.iter().map(|v| v.code).collect::<Vec<_>>(),
                vec![ViolationCode::MediaTooLarge],
                "{label}: {violations:?}"
            );
            assert!(notices.is_empty(), "{label}: {notices:?}");

            let too_many_pixels = asset(mime, animated, 1_000_000, 3_000, 2_000);
            let (violations, notices) = check(&d, &too_many_pixels);
            assert_eq!(
                violations.iter().map(|v| v.code).collect::<Vec<_>>(),
                vec![ViolationCode::MediaDimensions],
                "{label}: {violations:?}"
            );
            assert_eq!(violations[0].params["max_pixels"], json!(4_000_000));
            assert_eq!(violations[0].params["width"], json!(3_000));
            assert_eq!(violations[0].params["height"], json!(2_000));
            assert!(notices.is_empty(), "{label}: {notices:?}");
        }
    }

    #[test]
    fn without_shrink_images_nothing_changes() {
        let d = standard(false);
        let too_big = asset("image/jpeg", false, 5_100_000, 100, 100);
        let (violations, notices) = check(&d, &too_big);
        assert_eq!(
            violations.iter().map(|v| v.code).collect::<Vec<_>>(),
            vec![ViolationCode::MediaTooLarge]
        );
        assert!(notices.is_empty(), "{notices:?}");

        let too_many_pixels = asset("image/png", false, 1_000_000, 3_000, 2_000);
        let (violations, notices) = check(&d, &too_many_pixels);
        assert_eq!(
            violations.iter().map(|v| v.code).collect::<Vec<_>>(),
            vec![ViolationCode::MediaDimensions]
        );
        assert_eq!(violations[0].params["max_pixels"], json!(4_000_000));
        assert!(notices.is_empty(), "{notices:?}");
    }

    #[test]
    fn stored_formats_without_the_new_fields_still_parse() {
        let stored = json!({
            "id": "image",
            "text": {
                "measure": "graphemes",
                "max": 500,
                "required": false,
                "includes_link_and_tags": false
            },
            "media": {
                "min_count": 1, "max_count": 4,
                "kinds": ["image"], "mime_types": ["image/jpeg"],
                "max_bytes": 2_000_000,
                "min_width": null, "max_width": null,
                "min_height": null, "max_height": null,
                "aspect_ratios": [],
                "min_duration_ms": null, "max_duration_ms": null,
                "safe_zones": []
            },
            "selected_by": null
        });
        let format: FormatSpec = serde_json::from_value(stored).unwrap();
        assert_eq!(format.media.max_pixels, None);
        assert!(!format.media.shrink_images);

        let newer = serde_json::to_value(&format).unwrap();
        let back: FormatSpec = serde_json::from_value(newer).unwrap();
        assert_eq!(back, format);
    }

    #[test]
    fn other_rules_still_apply() {
        let mut image = format(FormatId::Image, rules(true));
        image.media.mime_types = vec!["image/png".to_owned()];
        let d = descriptor(vec![image]);
        let wrong_type = asset("image/jpeg", false, 5_100_000, 100, 100);
        let (violations, notices) = check(&d, &wrong_type);
        assert_eq!(
            violations.iter().map(|v| v.code).collect::<Vec<_>>(),
            vec![ViolationCode::MediaTypeNotAllowed]
        );
        assert!(
            notices.is_empty(),
            "a disallowed type blocks publishing; do not promise a shrink: {notices:?}"
        );

        let right_type = asset("image/png", false, 5_100_000, 100, 100);
        let (violations, notices) = check(&d, &right_type);
        assert!(violations.is_empty(), "{violations:?}");
        assert_eq!(notices.len(), 1);
        assert_eq!(notices[0].code, NoticeCode::ImageWillShrink);
    }
}
