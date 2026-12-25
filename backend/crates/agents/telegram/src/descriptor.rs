//! What the Telegram agent tells the system about itself: limits, formats, the credentials
//! form, and the per-post options.

use std::collections::BTreeSet;

use postit_agent_kit::{media_format, message, schema, text_rules_composed};
use postit_core::{
    AgentDescriptor, AgentKind, ConnectGuide, ConnectMethod, FormatId, FormatSpec, MediaKind,
    MediaRules, OptionsSchema, PlatformId, TextMeasure, TextRules,
};
use serde_json::{Value, json};

/// The platform ID.
pub const TELEGRAM: &str = "telegram";

/// Largest photo sent as a photo, in decimal bytes.
pub const PHOTO_MAX_BYTES: u64 = 10_000_000;
/// Largest file of any other kind, in decimal bytes.
pub const FILE_MAX_BYTES: u64 = 50_000_000;
/// Most an album's files may add up to, in decimal bytes. The Bot API's docs set no limit on
/// one request, but a live check refused two 49 MB videos (`413`) and accepted two of 24 MB;
/// the real limit lies between 48 and 72 MB, so the file limit is used as the safe one.
pub const ALBUM_MAX_BYTES: u64 = 50_000_000;
/// Most a photo's width plus height may be, in pixels.
pub const PHOTO_MAX_SIDES: u64 = 10_000;
/// Most a photo's longer side may be over its shorter.
pub const PHOTO_MAX_RATIO: u64 = 20;
/// Longest message text, in code points.
pub const TEXT_MAX: u32 = 4_096;
/// Longest caption, in UTF-16 code units.
pub const CAPTION_MAX: u32 = 1_024;
/// Fewest items in an album.
pub const ALBUM_MIN: u32 = 2;
/// Most items in an album.
pub const ALBUM_MAX: u32 = 10;

const BRAND_COLOR: &str = "#26A5E4";
/// A small paper plane drawn for postit; not Telegram's logo.
static ICON: &[u8] = include_bytes!("../assets/icon.png");

/// The platform ID as a [`PlatformId`].
pub(crate) fn platform_id() -> PlatformId {
    PlatformId::new(TELEGRAM)
        .unwrap_or_else(|e| unreachable!("the Telegram platform ID is valid: {e}"))
}

fn parse(platform: &PlatformId, json: &Value) -> OptionsSchema {
    schema(platform, &json.to_string()).unwrap_or_else(|e| unreachable!("{e}"))
}

/// The credentials form: the bot token, and chats to add by hand.
#[must_use]
pub fn credentials_schema(platform: &PlatformId) -> OptionsSchema {
    let m = |key: &str, en: &str| message(platform, key, en);
    parse(
        platform,
        &json!({
            "type": "object",
            "properties": {
                "bot_token": {
                    "type": "string",
                    "minLength": 1,
                    "maxLength": 200,
                    "x-postit-secret": true,
                    "x-postit-label": m("credentials.bot_token.label", "Bot token"),
                    "x-postit-help": m(
                        "credentials.bot_token.help",
                        "The token BotFather gave you for a bot made only for postit.",
                    ),
                },
                "chats": {
                    "type": "string",
                    "maxLength": 2000,
                    "x-postit-label": m("credentials.chats.label", "Channels and groups"),
                    "x-postit-help": m(
                        "credentials.chats.help",
                        "Optional. Add chats by hand, separated by commas: @name, a t.me/name link, or a numeric chat ID. A private invite link (t.me/+...) cannot be used; use the numeric ID instead. When you replace a token, name your chats here again.",
                    ),
                },
            },
            "required": ["bot_token"],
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
                    "People get the post without a notification sound.",
                ),
                "protect_content": flag(
                    "protect_content",
                    "Protect content",
                    "Stops people from forwarding or saving the post.",
                ),
                "no_link_preview": flag(
                    "no_link_preview",
                    "No link preview",
                    "Does not show a preview card for links in the text.",
                ),
                "as_file": flag(
                    "as_file",
                    "Send images and videos as files",
                    "Sends the original file without compression. Allows larger images.",
                ),
            },
            "additionalProperties": false,
        }),
    )
}

fn text(measure: TextMeasure, max: u32, required: bool) -> TextRules {
    text_rules_composed(measure, max, required)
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

fn formats() -> Vec<FormatSpec> {
    vec![
        media_format(
            FormatId::Text,
            text(TextMeasure::CodePoints, TEXT_MAX, true),
            MediaRules::none(),
        ),
        media_format(
            FormatId::Image,
            text(TextMeasure::Utf16Units, CAPTION_MAX, false),
            media(
                &[MediaKind::Image],
                1,
                1,
                &["image/jpeg", "image/png", "image/webp", "image/gif"],
            ),
        ),
        media_format(
            FormatId::Video,
            text(TextMeasure::Utf16Units, CAPTION_MAX, false),
            media(&[MediaKind::Video], 1, 1, &["video/mp4", "video/quicktime"]),
        ),
        media_format(
            FormatId::Carousel,
            text(TextMeasure::Utf16Units, CAPTION_MAX, false),
            media(
                &[MediaKind::Image, MediaKind::Video],
                ALBUM_MIN,
                ALBUM_MAX,
                &["image/jpeg", "image/png", "image/webp", "video/mp4"],
            ),
        ),
    ]
}

/// How to connect a bot, from the C3 plan: what Telegram needs that the form cannot say.
fn guide(id: &PlatformId) -> ConnectGuide {
    let step = |n: u32, en: &str| message(id, &format!("guide.{n}"), en);
    ConnectGuide {
        steps: vec![
            step(
                1,
                "Create a bot just for postit: open a chat with BotFather in Telegram, send /newbot, \
                 and paste the token it gives you.",
            ),
            step(
                2,
                "Add the bot as an administrator of each channel or group you want to post to, \
                 and allow it to Post messages.",
            ),
            step(
                3,
                "To add a private channel, enter its numeric ID. An invite link does not work.",
            ),
            step(
                4,
                "When you replace a revoked token, name your chats again: postit can only find \
                 chats that had activity in the last 24 hours.",
            ),
            step(
                5,
                "To disconnect for good, also revoke the token in BotFather (send /revoke).",
            ),
        ],
        url: Some("https://core.telegram.org/bots/features#botfather".into()),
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
        display_name: "Telegram".to_owned(),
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
    use postit_core::FieldKind;

    use super::*;

    #[test]
    fn descriptor_is_valid() {
        let d = descriptor();
        d.validate().unwrap();
        assert_eq!(d.kind, AgentKind::Broadcast);
        assert!(d.capabilities.is_empty());
        assert_eq!(d.quota_buckets.len(), 0);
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
        let carousel = &d.formats[3];
        assert_eq!(
            (carousel.media.min_count, carousel.media.max_count),
            (2, 10)
        );
        assert_eq!(d.formats[0].text.max, 4_096);
        assert_eq!(d.formats[1].text.max, 1_024);
        assert_eq!(d.formats[0].text.measure, TextMeasure::CodePoints);
        assert!(
            d.formats[1..]
                .iter()
                .all(|f| f.text.measure == TextMeasure::Utf16Units)
        );
        // Telegram publishes one string, so core validation measures the composed text.
        assert!(d.formats.iter().all(|f| f.text.includes_link_and_tags));
    }

    #[test]
    fn guide_covers_the_c3_steps() {
        let guide = descriptor().guide;
        let keys: Vec<_> = guide.steps.iter().map(|m| m.key.as_ref()).collect();
        assert_eq!(
            keys,
            [
                "telegram.guide.1",
                "telegram.guide.2",
                "telegram.guide.3",
                "telegram.guide.4",
                "telegram.guide.5"
            ]
        );
        let text: Vec<_> = guide.steps.iter().map(|m| m.en.as_ref()).collect();
        assert!(text[0].contains("BotFather"), "{}", text[0]);
        assert!(text[1].contains("administrator") && text[1].contains("Post messages"));
        assert!(text[2].contains("numeric ID") && text[2].contains("invite link"));
        assert!(text[3].contains("24 hours"), "{}", text[3]);
        assert!(text[4].contains("revoke") && text[4].contains("BotFather"));
        assert_eq!(
            guide.url.as_deref(),
            Some("https://core.telegram.org/bots/features#botfather")
        );
    }

    #[test]
    fn options_are_four_boolean_flags_defaulting_to_false() {
        let d = descriptor();
        let fields = d.options_schema.fields();
        let mut names: Vec<_> = fields.iter().map(|f| f.name.as_str()).collect();
        names.sort_unstable();
        assert_eq!(
            names,
            ["as_file", "no_link_preview", "protect_content", "silent"]
        );
        for field in fields {
            assert_eq!(
                field.kind,
                FieldKind::Boolean {
                    default: Some(false)
                },
                "{}",
                field.name
            );
        }
    }

    #[test]
    fn formats_match_the_table() {
        let d = descriptor();
        let row = |i: usize| {
            let f = &d.formats[i];
            let mimes: Vec<_> = f.media.mime_types.iter().map(String::as_str).collect();
            (
                f.text.max,
                f.text.required,
                f.media.min_count,
                f.media.max_count,
                f.media.max_bytes,
                mimes,
            )
        };
        assert_eq!(row(0), (4_096, true, 0, 0, None, vec![]));
        assert_eq!(
            row(1),
            (
                1_024,
                false,
                1,
                1,
                Some(50_000_000),
                vec!["image/jpeg", "image/png", "image/webp", "image/gif"]
            )
        );
        assert_eq!(
            row(2),
            (
                1_024,
                false,
                1,
                1,
                Some(50_000_000),
                vec!["video/mp4", "video/quicktime"]
            )
        );
        assert_eq!(
            row(3),
            (
                1_024,
                false,
                2,
                10,
                Some(50_000_000),
                vec!["image/jpeg", "image/png", "image/webp", "video/mp4"]
            )
        );
    }
}
