//! What the Bluesky agent tells the system about itself: limits, formats, the credentials
//! form, the per-post options, and the connect guide.

use std::collections::BTreeSet;

use postit_agent_kit::{media_format, message, schema, shrink_images, text_rules_composed};
use postit_core::{
    AgentDescriptor, AgentKind, ConnectGuide, ConnectMethod, FormatId, FormatSpec, MediaKind,
    MediaRules, OptionsSchema, PlatformId, TextMeasure, TextRules,
};
use serde_json::{Value, json};

/// The platform ID.
pub const BLUESKY: &str = "bluesky";

/// Longest post text, in graphemes.
pub const TEXT_MAX: u32 = 300;
/// Longest post text, in UTF-8 bytes.
pub const TEXT_MAX_BYTES: usize = 3_000;
/// Most characters an image's alt text may have.
pub const ALT_MAX_CHARS: usize = 2_000;
/// Largest image, in decimal bytes.
pub const IMAGE_MAX_BYTES: u64 = 2_000_000;
/// Fewest images in a carousel.
pub const CAROUSEL_MIN: u32 = 2;
/// Most images in a carousel.
pub const CAROUSEL_MAX: u32 = 4;
/// Largest video, in decimal bytes.
pub const VIDEO_MAX_BYTES: u64 = 300_000_000;
/// Longest video, in milliseconds: ten minutes.
pub const VIDEO_MAX_DURATION_MS: u64 = 600_000;

const BRAND_COLOR: &str = "#0085FF";
/// A simple card drawn for postit; not Bluesky's logo.
static ICON: &[u8] = include_bytes!("../assets/icon.png");

/// The platform ID as a [`PlatformId`].
pub(crate) fn platform_id() -> PlatformId {
    PlatformId::new(BLUESKY)
        .unwrap_or_else(|e| unreachable!("the Bluesky platform ID is valid: {e}"))
}

fn parse(platform: &PlatformId, json: &Value) -> OptionsSchema {
    schema(platform, &json.to_string()).unwrap_or_else(|e| unreachable!("{e}"))
}

/// The credentials form: the handle, the app password, and an optional server.
#[must_use]
pub fn credentials_schema(platform: &PlatformId) -> OptionsSchema {
    let m = |key: &str, en: &str| message(platform, key, en);
    parse(
        platform,
        &json!({
            "type": "object",
            "properties": {
                "handle": {
                    "type": "string",
                    "minLength": 1,
                    "maxLength": 253,
                    "x-postit-label": m("credentials.handle.label", "Handle"),
                    "x-postit-help": m(
                        "credentials.handle.help",
                        "Your Bluesky handle, such as ann.bsky.social.",
                    ),
                },
                "app_password": {
                    "type": "string",
                    "minLength": 1,
                    "maxLength": 100,
                    "x-postit-secret": true,
                    "x-postit-label": m("credentials.app_password.label", "App password"),
                    "x-postit-help": m(
                        "credentials.app_password.help",
                        "An app password made for postit, not your account password. Create one under Settings, Privacy and security, App passwords.",
                    ),
                },
                "server": {
                    "type": "string",
                    "maxLength": 255,
                    "default": "bsky.social",
                    "x-postit-label": m("credentials.server.label", "Server"),
                    "x-postit-help": m(
                        "credentials.server.help",
                        "Optional. Leave this as bsky.social unless your account is on another server.",
                    ),
                },
            },
            "required": ["handle", "app_password"],
            "additionalProperties": false,
        }),
    )
}

/// The per-post options.
#[must_use]
pub fn options_schema(platform: &PlatformId) -> OptionsSchema {
    let m = |key: &str, en: &str| message(platform, key, en);
    parse(
        platform,
        &json!({
            "type": "object",
            "properties": {
                "no_link_preview": {
                    "type": "boolean",
                    "default": false,
                    "x-postit-label": m("options.no_link_preview.label", "No link preview"),
                    "x-postit-help": m(
                        "options.no_link_preview.help",
                        "Does not show preview cards for links in the text.",
                    ),
                },
            },
            "additionalProperties": false,
        }),
    )
}

fn text(required: bool) -> TextRules {
    text_rules_composed(TextMeasure::Graphemes, TEXT_MAX, required)
}

fn images(min: u32, max: u32) -> MediaRules {
    shrink_images(MediaRules {
        min_count: min,
        max_count: max,
        kinds: vec![MediaKind::Image],
        mime_types: ["image/jpeg", "image/png", "image/webp", "image/gif"]
            .iter()
            .map(|&mime| mime.to_owned())
            .collect(),
        max_bytes: Some(IMAGE_MAX_BYTES),
        ..MediaRules::none()
    })
}

fn video() -> MediaRules {
    MediaRules {
        min_count: 1,
        max_count: 1,
        kinds: vec![MediaKind::Video],
        mime_types: vec!["video/mp4".to_owned()],
        max_bytes: Some(VIDEO_MAX_BYTES),
        max_duration_ms: Some(VIDEO_MAX_DURATION_MS),
        ..MediaRules::none()
    }
}

fn formats() -> Vec<FormatSpec> {
    vec![
        media_format(FormatId::Text, text(true), MediaRules::none()),
        media_format(FormatId::Image, text(false), images(1, 1)),
        media_format(
            FormatId::Carousel,
            text(false),
            images(CAROUSEL_MIN, CAROUSEL_MAX),
        ),
        media_format(FormatId::Video, text(false), video()),
    ]
}

/// How to connect a Bluesky account with an app password.
fn guide(id: &PlatformId) -> ConnectGuide {
    let step = |n: u32, en: &str| message(id, &format!("guide.{n}"), en);
    ConnectGuide {
        steps: vec![
            step(
                1,
                "In Bluesky, open Settings, then Privacy and security, then App passwords.",
            ),
            step(
                2,
                "Choose Add App Password, name it postit, and copy the password it shows, dashes included.",
            ),
            step(
                3,
                "Enter your handle and that app password here. Do not use your account password.",
            ),
            step(
                4,
                "If your account is on another server, enter its address under Server; otherwise leave bsky.social.",
            ),
            step(
                5,
                "To disconnect for good, return to Settings, Privacy and security, App passwords, and delete the app password you made for postit.",
            ),
        ],
        url: Some("https://bsky.app/settings/app-passwords".into()),
    }
}

/// The agent's descriptor.
#[must_use]
pub fn descriptor() -> AgentDescriptor {
    let id = platform_id();
    AgentDescriptor {
        options_schema: options_schema(&id),
        guide: guide(&id),
        connect: ConnectMethod::Credentials(credentials_schema(&id)),
        platform: id,
        display_name: "Bluesky".to_owned(),
        icon_png: ICON,
        brand_color: BRAND_COLOR.to_owned(),
        kind: AgentKind::Broadcast,
        formats: formats(),
        capabilities: BTreeSet::new(),
        config_schema_version: 1,
        native_schedule: None,
        quota_buckets: Vec::new(),
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    #[test]
    fn descriptor_is_valid() {
        let descriptor = descriptor();
        descriptor.validate().unwrap();
        assert!(descriptor.capabilities.is_empty());
    }
}
