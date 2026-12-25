//! What the Slack agent tells the system about itself: limits, formats, the credentials form,
//! and the per-post options.

use std::collections::BTreeSet;

use postit_agent_kit::{media_format, message, schema, text_rules_composed};
use postit_core::{
    AgentDescriptor, AgentKind, ConnectGuide, ConnectMethod, FormatId, FormatSpec, MediaKind,
    MediaRules, OptionsSchema, PlatformId, TextMeasure, TextRules,
};
use serde_json::{Value, json};

/// The platform ID.
pub const SLACK: &str = "slack";

/// Longest text, in UTF-16 code units, link and tags included.
pub const TEXT_MAX: u32 = 4_000;
/// Longest text when the post carries images.
pub const IMAGE_TEXT_MAX: u32 = 3_000;
/// Largest image, in bytes (10 MB).
pub const IMAGE_MAX_BYTES: u64 = 10_000_000;
/// Most characters in an image block's alt text.
pub const ALT_MAX: usize = 2_000;
/// Most images in one post.
pub const IMAGE_MAX_COUNT: u32 = 10;
/// How long an image URL signed for Slack stays valid, in days.
pub const IMAGE_URL_TTL_DAYS: u64 = 365;

const BRAND_COLOR: &str = "#4A154B";
/// A simple mark drawn for postit; not Slack's logo.
static ICON: &[u8] = include_bytes!("../assets/icon.png");

/// The platform ID as a [`PlatformId`].
pub(crate) fn platform_id() -> PlatformId {
    PlatformId::new(SLACK).unwrap_or_else(|e| unreachable!("the Slack platform ID is valid: {e}"))
}

/// The channel field's help text, both sentences from the design.
pub const CHANNEL_HELP: &str = "When you replace a webhook, type the same channel name to keep \
your scheduled posts. Type the channel this webhook posts to: postit cannot check it, and a \
wrong name sends posts to the wrong channel.";

fn parse(platform: &PlatformId, json: &Value) -> OptionsSchema {
    schema(platform, &json.to_string()).unwrap_or_else(|e| unreachable!("{e}"))
}

/// The credentials form: the webhook URL and the channel name.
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
                        "The URL of an incoming webhook you added to the channel you want to post to.",
                    ),
                },
                "channel": {
                    "type": "string",
                    "minLength": 1,
                    "maxLength": 200,
                    "x-postit-label": m("credentials.channel.label", "Channel name"),
                    "x-postit-help": m("credentials.channel.help", CHANNEL_HELP),
                },
            },
            "required": ["webhook_url", "channel"],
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

fn text(max: u32, required: bool) -> TextRules {
    text_rules_composed(TextMeasure::Utf16Units, max, required)
}

fn images(min: u32, max: u32) -> MediaRules {
    MediaRules {
        min_count: min,
        max_count: max,
        kinds: vec![MediaKind::Image],
        mime_types: ["image/jpeg", "image/png", "image/gif"]
            .iter()
            .map(|&m| m.to_owned())
            .collect(),
        max_bytes: Some(IMAGE_MAX_BYTES),
        ..MediaRules::none()
    }
}

fn formats() -> Vec<FormatSpec> {
    vec![
        media_format(FormatId::Text, text(TEXT_MAX, true), MediaRules::none()),
        media_format(FormatId::Image, text(IMAGE_TEXT_MAX, false), images(1, 1)),
        media_format(
            FormatId::Carousel,
            text(IMAGE_TEXT_MAX, false),
            images(2, IMAGE_MAX_COUNT),
        ),
    ]
}

/// How to connect a Slack webhook.
fn guide(id: &PlatformId) -> ConnectGuide {
    let step = |n: u32, en: &str| message(id, &format!("guide.{n}"), en);
    ConnectGuide {
        steps: vec![
            step(1, "Create an app at api.slack.com/apps."),
            step(2, "Turn on Incoming Webhooks."),
            step(
                3,
                "Choose Add New Webhook to Workspace, pick the channel, and copy the URL \
                 Slack gives you here.",
            ),
            step(
                4,
                "To replace it, add a new webhook for the same channel and type the same \
                 channel name.",
            ),
            step(
                5,
                "To stop postit from posting, remove the webhook in the app's settings.",
            ),
        ],
        url: Some("https://api.slack.com/messaging/webhooks".into()),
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
        display_name: "Slack".to_owned(),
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
        assert_eq!(ids, [FormatId::Text, FormatId::Image, FormatId::Carousel]);
        assert!(
            d.formats
                .iter()
                .all(|f| f.text.measure == TextMeasure::Utf16Units)
        );
        assert!(d.formats.iter().all(|f| f.text.includes_link_and_tags));
        assert_eq!(d.formats[0].text.max, 4_000);
        assert_eq!(d.formats[1].text.max, 3_000);
        assert_eq!(d.formats[2].text.max, 3_000);
        assert_eq!(d.formats[1].media.max_bytes, Some(10_000_000));
        assert_eq!(
            (d.formats[2].media.min_count, d.formats[2].media.max_count),
            (2, 10)
        );
        let mimes: Vec<_> = d.formats[1]
            .media
            .mime_types
            .iter()
            .map(String::as_str)
            .collect();
        assert_eq!(mimes, ["image/jpeg", "image/png", "image/gif"]);

        let options = d.options_schema.fields();
        assert_eq!(options.len(), 1);
        assert_eq!(options[0].name, "no_link_preview");
        assert_eq!(
            options[0].kind,
            FieldKind::Boolean {
                default: Some(false)
            }
        );

        let ConnectMethod::Credentials(credentials) = d.connect else {
            panic!("credentials");
        };
        let fields = credentials.fields();
        let webhook = fields.iter().find(|f| f.name == "webhook_url").unwrap();
        assert!(webhook.secret && webhook.required);
        let channel = fields.iter().find(|f| f.name == "channel").unwrap();
        assert!(!channel.secret && channel.required);
        let help = channel.help.as_ref().unwrap().en.as_ref();
        assert!(
            help.contains(
                "When you replace a webhook, type the same channel name to keep your scheduled posts."
            ),
            "{help}"
        );
        assert!(
            help.contains(
                "Type the channel this webhook posts to: postit cannot check it, and a wrong name sends posts to the wrong channel."
            ),
            "{help}"
        );
    }
}
