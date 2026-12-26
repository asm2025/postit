//! What the Mastodon agent tells the system about itself: limits, formats, the credentials
//! form, the per-post options, and the connect guide.
//!
//! Each account holds its own server's formats, found by [`crate::formats_from`] when a
//! check reads `/api/v2/instance`. The formats here are the standard values those fall back
//! to.

use std::collections::BTreeSet;

use postit_agent_kit::{message, schema};
use postit_core::{
    AgentDescriptor, AgentKind, ConnectGuide, ConnectMethod, FormatSpec, OptionsSchema, PlatformId,
};
use serde_json::{Value, json};

use crate::instance::{Instance, formats_from};

/// The platform ID.
pub const MASTODON: &str = "mastodon";

/// Longest post text, in `mastodon_weighted` units.
pub const TEXT_MAX: u32 = 500;
/// Largest text limit a server may report, in `mastodon_weighted` units.
pub const TEXT_MAX_LIMIT: u32 = 100_000;
/// Largest image, in bytes (16 MiB).
pub const IMAGE_MAX_BYTES: u64 = 16 * 1024 * 1024;
/// Most pixels an image may hold.
pub const IMAGE_MAX_PIXELS: u64 = 33_177_600;
/// Largest video, in bytes (99 MiB).
pub const VIDEO_MAX_BYTES: u64 = 99 * 1024 * 1024;
/// Most pixels a video may hold.
pub const VIDEO_MAX_PIXELS: u64 = 8_294_400;
/// Most pixels a GIF may hold (1280 by 720). Every supported server accepts no more.
pub const GIF_MAX_PIXELS: u64 = 921_600;
/// Longest alt text, in characters. Every supported version accepts this much.
pub const ALT_MAX_CHARS: usize = 1_500;
/// Fewest images in a carousel.
pub const CAROUSEL_MIN: u32 = 2;
/// Most images in a carousel.
pub const CAROUSEL_MAX: u32 = 4;
/// Most attachments a post may carry.
pub const ATTACHMENTS_MAX: u32 = 4;

/// Image types the standard image format accepts.
pub const IMAGE_MIMES: &[&str] = &["image/jpeg", "image/png", "image/webp", "image/gif"];
/// Image types the standard carousel format accepts.
pub const CAROUSEL_MIMES: &[&str] = &["image/jpeg", "image/png", "image/webp"];
/// Video types the standard video format accepts.
pub const VIDEO_MIMES: &[&str] = &["video/mp4", "video/quicktime"];

const BRAND_COLOR: &str = "#6364FF";
/// A simple card drawn for postit; not Mastodon's logo.
static ICON: &[u8] = include_bytes!("../assets/icon.png");

/// The platform ID as a [`PlatformId`].
pub(crate) fn platform_id() -> PlatformId {
    PlatformId::new(MASTODON)
        .unwrap_or_else(|e| unreachable!("the Mastodon platform ID is valid: {e}"))
}

fn parse(platform: &PlatformId, json: &Value) -> OptionsSchema {
    schema(platform, &json.to_string()).unwrap_or_else(|e| unreachable!("{e}"))
}

/// The credentials form: the server address and the access token.
#[must_use]
pub fn credentials_schema(platform: &PlatformId) -> OptionsSchema {
    let m = |key: &str, en: &str| message(platform, key, en);
    parse(
        platform,
        &json!({
            "type": "object",
            "properties": {
                "server": {
                    "type": "string",
                    "minLength": 1,
                    "maxLength": 255,
                    "x-postit-label": m("credentials.server.label", "Server"),
                    "x-postit-help": m(
                        "credentials.server.help",
                        "Your Mastodon server's address, such as mastodon.social.",
                    ),
                },
                "access_token": {
                    "type": "string",
                    "minLength": 1,
                    "maxLength": 1000,
                    "x-postit-secret": true,
                    "x-postit-label": m("credentials.access_token.label", "Access token"),
                    "x-postit-help": m(
                        "credentials.access_token.help",
                        "The access token of an application you made for postit under Preferences, Development.",
                    ),
                },
            },
            "required": ["server", "access_token"],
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
                "visibility": {
                    "type": "string",
                    "enum": ["public", "unlisted", "private"],
                    "x-postit-enum-labels": [
                        m("options.visibility.public", "Public"),
                        m("options.visibility.unlisted", "Quiet public"),
                        m("options.visibility.private", "Followers"),
                    ],
                    "default": "public",
                    "x-postit-label": m("options.visibility.label", "Who can see"),
                    "x-postit-help": m(
                        "options.visibility.help",
                        "Who can see this post.",
                    ),
                },
                "content_warning": {
                    "type": "string",
                    "x-postit-multiline": true,
                    "x-postit-label": m("options.content_warning.label", "Content warning"),
                    "x-postit-help": m(
                        "options.content_warning.help",
                        "Text shown before the post. It counts toward the post's length.",
                    ),
                },
                "sensitive": {
                    "type": "boolean",
                    "default": false,
                    "x-postit-label": m("options.sensitive.label", "Sensitive media"),
                    "x-postit-help": m(
                        "options.sensitive.help",
                        "Hides the media behind a tap.",
                    ),
                },
            },
            "additionalProperties": false,
        }),
    )
}

fn formats() -> Vec<FormatSpec> {
    formats_from(&Instance::default())
}

/// How to connect a Mastodon account with an access token.
fn guide(id: &PlatformId) -> ConnectGuide {
    let step = |n: u32, en: &str| message(id, &format!("guide.{n}"), en);
    ConnectGuide {
        steps: vec![
            step(
                1,
                "In your Mastodon server, open Preferences, then Development.",
            ),
            step(
                2,
                "Choose New application. Name it postit and select the scopes read:accounts, read:statuses, write:statuses, and write:media.",
            ),
            step(
                3,
                "Save the application, then copy its access token and enter it here with your server's address.",
            ),
            step(
                4,
                "To disconnect for good, return to Preferences, Development, and delete the application you made for postit.",
            ),
        ],
        url: Some("https://docs.joinmastodon.org/client/token/".into()),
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
        display_name: "Mastodon".to_owned(),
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
