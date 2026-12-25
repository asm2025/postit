//! What the Discord agent tells the system about itself: limits, formats, the credentials
//! form, and the per-post options.

use std::collections::BTreeSet;

use postit_agent_kit::{media_format, message, schema, text_rules_composed};
use postit_core::{
    AgentDescriptor, AgentKind, ConnectGuide, ConnectMethod, FormatId, FormatSpec, MediaKind,
    MediaRules, OptionsSchema, PlatformId, TextMeasure, TextRules,
};
use serde_json::{Value, json};

/// The platform ID.
pub const DISCORD: &str = "discord";

/// Longest text, in UTF-16 code units, link and tags included.
pub const TEXT_MAX: u32 = 2_000;
/// Largest file, in bytes (20 MiB).
pub const FILE_MAX_BYTES: u64 = 20_971_520;
/// Largest sum of a post's files, in bytes (24 MiB).
pub const TOTAL_MAX_BYTES: u64 = 25_165_824;
/// Longest alt text, in characters.
pub const ALT_MAX: usize = 1_024;
/// Fewest files in a carousel.
pub const CAROUSEL_MIN: u32 = 2;
/// Most files in a post.
pub const CAROUSEL_MAX: u32 = 10;

const BRAND_COLOR: &str = "#5865F2";
/// A simple speech bubble drawn for postit; not Discord's logo.
static ICON: &[u8] = include_bytes!("../assets/icon.png");

/// The platform ID as a [`PlatformId`].
pub(crate) fn platform_id() -> PlatformId {
    PlatformId::new(DISCORD)
        .unwrap_or_else(|e| unreachable!("the Discord platform ID is valid: {e}"))
}

fn parse(platform: &PlatformId, json: &Value) -> OptionsSchema {
    schema(platform, &json.to_string()).unwrap_or_else(|e| unreachable!("{e}"))
}

/// The credentials form: the webhook URL.
#[must_use]
pub fn credentials_schema(platform: &PlatformId) -> OptionsSchema {
    let m = |key: &str, en: &str| message(platform, key, en);
    parse(
        platform,
        &json!({
            "type": "object",
            "properties": {
                "webhook_url": {
                    "type": "string",
                    "minLength": 1,
                    "maxLength": 2048,
                    "x-postit-secret": true,
                    "x-postit-label": m("credentials.webhook_url.label", "Webhook URL"),
                    "x-postit-help": m(
                        "credentials.webhook_url.help",
                        "The URL of a webhook you created in the Discord channel you want to post to.",
                    ),
                },
            },
            "required": ["webhook_url"],
            "additionalProperties": false,
        }),
    )
}

/// The per-post options.
#[must_use]
pub fn options_schema(platform: &PlatformId) -> OptionsSchema {
    let m = |key: &str, en: &str| message(platform, key, en);
    let flag = |name: &str, label: &str, help: &str| {
        json!({
            "type": "boolean",
            "default": false,
            "x-postit-label": m(&format!("options.{name}.label"), label),
            "x-postit-help": m(&format!("options.{name}.help"), help),
        })
    };
    parse(
        platform,
        &json!({
            "type": "object",
            "properties": {
                "silent": flag(
                    "silent",
                    "Send silently",
                    "People get the post without a notification.",
                ),
                "no_link_preview": flag(
                    "no_link_preview",
                    "No link preview",
                    "Does not show a preview card for links in the text.",
                ),
            },
            "additionalProperties": false,
        }),
    )
}

fn text(required: bool) -> TextRules {
    text_rules_composed(TextMeasure::Utf16Units, TEXT_MAX, required)
}

fn media(kinds: &[MediaKind], min: u32, max: u32, mimes: &[&str]) -> MediaRules {
    MediaRules {
        min_count: min,
        max_count: max,
        kinds: kinds.to_vec(),
        mime_types: mimes.iter().map(|&m| m.to_owned()).collect(),
        max_bytes: Some(FILE_MAX_BYTES),
        ..MediaRules::none()
    }
}

const IMAGE_MIMES: &[&str] = &["image/jpeg", "image/png", "image/webp", "image/gif"];
const VIDEO_MIMES: &[&str] = &["video/mp4", "video/quicktime"];
const ALL_MIMES: &[&str] = &[
    "image/jpeg",
    "image/png",
    "image/webp",
    "image/gif",
    "video/mp4",
    "video/quicktime",
];

fn formats() -> Vec<FormatSpec> {
    vec![
        media_format(FormatId::Text, text(true), MediaRules::none()),
        media_format(
            FormatId::Image,
            text(false),
            media(&[MediaKind::Image], 1, 1, IMAGE_MIMES),
        ),
        media_format(
            FormatId::Video,
            text(false),
            media(&[MediaKind::Video], 1, 1, VIDEO_MIMES),
        ),
        media_format(
            FormatId::Carousel,
            text(false),
            media(
                &[MediaKind::Image, MediaKind::Video],
                CAROUSEL_MIN,
                CAROUSEL_MAX,
                ALL_MIMES,
            ),
        ),
    ]
}

/// How to connect a Discord webhook.
fn guide(id: &PlatformId) -> ConnectGuide {
    let step = |n: u32, en: &str| message(id, &format!("guide.{n}"), en);
    ConnectGuide {
        steps: vec![
            step(
                1,
                "Open the channel's settings, choose Integrations, then Webhooks.",
            ),
            step(
                2,
                "Create a webhook and name it after the channel. That name is what postit shows.",
            ),
            step(3, "Copy the webhook's URL and paste it here."),
            step(
                4,
                "To replace it, create another webhook in the same channel and paste its URL \
                 here.",
            ),
            step(
                5,
                "To stop postit from posting, delete the webhook in Discord.",
            ),
        ],
        url: Some(
            "https://support.discord.com/hc/en-us/articles/228383668-Intro-to-Webhooks".into(),
        ),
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
        display_name: "Discord".to_owned(),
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
#[allow(clippy::unwrap_used, clippy::panic)]
mod tests {
    use postit_core::FieldKind;

    use super::*;

    #[test]
    fn descriptor_is_valid() {
        let d = descriptor();
        d.validate().unwrap();
        assert_eq!(d.kind, AgentKind::Broadcast);
        assert!(d.capabilities.is_empty());
        let ids: Vec<_> = d.formats.iter().map(|f| f.id).collect();
        assert_eq!(
            ids,
            [
                FormatId::Text,
                FormatId::Image,
                FormatId::Video,
                FormatId::Carousel
            ]
        );
        assert!(
            d.formats
                .iter()
                .all(|f| f.text.measure == TextMeasure::Utf16Units)
        );
        assert!(d.formats.iter().all(|f| f.text.includes_link_and_tags));
        assert_eq!(d.formats[0].text.max, 2_000);
        assert_eq!(d.formats[1].text.max, 2_000);
        assert_eq!(
            (d.formats[3].media.min_count, d.formats[3].media.max_count),
            (2, 10)
        );
        let formats = &d.formats;
        let mimes = |i: usize| formats[i].media.mime_types.clone();
        assert!(formats[0].text.required);
        assert_eq!(
            (
                formats[1].text.required,
                formats[2].text.required,
                formats[3].text.required
            ),
            (false, false, false)
        );
        assert_eq!(mimes(1), IMAGE_MIMES);
        assert_eq!(mimes(2), VIDEO_MIMES);
        assert_eq!(mimes(3), ALL_MIMES);
        assert!(
            formats
                .iter()
                .skip(1)
                .all(|f| f.media.max_bytes == Some(FILE_MAX_BYTES))
        );

        let options = d.options_schema.fields();
        let mut names: Vec<_> = options.iter().map(|f| f.name.as_str()).collect();
        names.sort_unstable();
        assert_eq!(names, ["no_link_preview", "silent"]);
        for field in options {
            assert_eq!(
                field.kind,
                FieldKind::Boolean {
                    default: Some(false)
                }
            );
        }
        let ConnectMethod::Credentials(credentials) = d.connect else {
            panic!("credentials");
        };
        let webhook = credentials
            .fields()
            .iter()
            .find(|f| f.name == "webhook_url")
            .unwrap();
        assert!(webhook.secret);
        assert!(webhook.required);
    }
}
