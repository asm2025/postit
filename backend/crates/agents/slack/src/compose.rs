//! What a Slack post sends: escaping, validation only this agent knows, the JSON payload,
//! and the steps a dry run reports.

use std::time::Duration;

use postit_core::{
    MediaAsset, MediaHost, TextMeasure, Variant, Violation, ViolationCode, post_text,
};
use serde_json::{Map, Value, json};
use url::{Host, Url};

use crate::client::message;
use crate::descriptor::{ALT_MAX, IMAGE_TEXT_MAX, IMAGE_URL_TTL_DAYS, TEXT_MAX};

/// The TTL of the URLs Slack downloads images from: one year.
pub(crate) const IMAGE_URL_TTL: Duration = Duration::from_secs(IMAGE_URL_TTL_DAYS * 24 * 60 * 60);

/// Escapes the three characters Slack treats as markup: `&`, `<`, and `>`.
#[must_use]
pub fn escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            _ => out.push(c),
        }
    }
    out
}

fn is_url_trailing(c: char) -> bool {
    matches!(
        c,
        '.' | ',' | ';' | ':' | '!' | '?' | ')' | ']' | '}' | '"' | '\''
    )
}

/// Escapes `text` and wraps each bare URL as `<url>`, which a `verbatim` section needs to
/// make links clickable.
#[must_use]
pub fn section_text(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while !rest.is_empty() {
        let next = ["http://", "https://"]
            .iter()
            .filter_map(|scheme| rest.find(scheme))
            .min();
        let Some(at) = next else {
            out.push_str(&escape(rest));
            break;
        };
        out.push_str(&escape(&rest[..at]));
        let tail = &rest[at..];
        let end = tail
            .find(|c: char| c.is_whitespace() || matches!(c, '<' | '>' | '|'))
            .unwrap_or(tail.len());
        let url_part = &tail[..end];
        let keep = url_part.trim_end_matches(is_url_trailing).len();
        let (core, trailing) = url_part.split_at(keep);
        out.push('<');
        out.push_str(&escape(core));
        out.push('>');
        out.push_str(&escape(trailing));
        rest = &tail[end..];
    }
    out
}

/// Whether Slack can fetch an image from `url`: `https` on a public host name. An IP literal,
/// a host without a dot, or one ending in `.local`, `.localhost`, or `.internal` is refused.
#[must_use]
pub fn reachable(url: &Url) -> bool {
    if url.scheme() != "https" {
        return false;
    }
    if matches!(url.host(), Some(Host::Ipv4(_) | Host::Ipv6(_))) {
        return false;
    }
    let Some(host) = url.host_str() else {
        return false;
    };
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    if !host.contains('.') {
        return false;
    }
    ![".local", ".localhost", ".internal"]
        .iter()
        .any(|suffix| host.ends_with(suffix))
}

fn utf16_len(text: &str) -> u32 {
    u32::try_from(text.encode_utf16().count()).unwrap_or(u32::MAX)
}

fn text_violation(max: u32, actual: u32) -> Violation {
    Violation::new(ViolationCode::TextTooLong)
        .at("text")
        .param("max", max)
        .param("actual", actual)
        .param(
            "measure",
            serde_json::to_value(TextMeasure::Utf16Units).unwrap_or_default(),
        )
}

/// The rules only this agent knows: the text as sent after escaping (and section brackets),
/// the alt-text length, and whether Slack can reach the media host. Text length before
/// escaping, file count, types, and size are the descriptor's, checked by core validation.
pub(crate) fn violations(
    variant: &Variant,
    assets: &[MediaAsset],
    media_host: &dyn MediaHost,
) -> Vec<Violation> {
    let mut found = Vec::new();
    let raw = post_text(variant);
    let has_images = !variant.media.is_empty();
    let (max, actual) = if has_images {
        (IMAGE_TEXT_MAX, utf16_len(&section_text(&raw)))
    } else {
        (TEXT_MAX, utf16_len(&escape(&raw)))
    };
    if actual > max {
        found.push(text_violation(max, actual));
    }
    if has_images && raw.is_empty() {
        let fallback = variant
            .media
            .first()
            .and_then(|item| item.alt_text.as_deref())
            .filter(|alt| !alt.is_empty())
            .unwrap_or("Image");
        let fallback_actual = utf16_len(&escape(fallback));
        if fallback_actual > TEXT_MAX {
            found.push(text_violation(TEXT_MAX, fallback_actual));
        }
    }
    for (i, item) in variant.media.iter().enumerate() {
        if let Some(alt) = &item.alt_text {
            let len = u64::try_from(alt.chars().count()).unwrap_or(u64::MAX);
            let max = u64::try_from(ALT_MAX).unwrap_or(u64::MAX);
            if len > max {
                found.push(
                    Violation::agent_rule(message(
                        "alt_text_too_long",
                        "The alt text is longer than Slack accepts. Shorten it to at most 2,000 characters.",
                    ))
                    .at(format!("media[{i}].alt_text"))
                    .param("max_chars", max)
                    .param("actual_chars", len),
                );
            }
        }
    }
    if has_images
        && let Some(asset) = assets
            .iter()
            .find(|asset| asset.id == variant.media[0].asset)
        && let Ok(url) = media_host.public_url(asset, IMAGE_URL_TTL)
        && !reachable(&url)
    {
        found.push(
            Violation::agent_rule(message(
                "media_unreachable",
                "Slack cannot reach this server's media. Use a public https media host, or post \
                 without images.",
            ))
            .at("media"),
        );
    }
    found
}

fn flag(variant: &Variant, name: &str) -> bool {
    variant
        .options
        .get(name)
        .and_then(Value::as_bool)
        .unwrap_or(false)
}

/// The JSON payload sent to Slack. A text post is top-level `text` only; one with images adds
/// a `mrkdwn` section (when there is text) and one image block per image, in order.
pub(crate) fn payload(variant: &Variant, images: &[Url]) -> Value {
    let raw = post_text(variant);
    let no_preview = flag(variant, "no_link_preview");
    let unfurl = !no_preview;
    let mut payload = Map::new();
    if variant.media.is_empty() {
        payload.insert("text".to_owned(), json!(escape(&raw)));
    } else {
        let fallback = if raw.is_empty() {
            variant
                .media
                .first()
                .and_then(|item| item.alt_text.clone())
                .filter(|alt| !alt.is_empty())
                .unwrap_or_else(|| "Image".to_owned())
        } else {
            raw.clone()
        };
        payload.insert("text".to_owned(), json!(escape(&fallback)));
        let mut blocks = Vec::new();
        if !raw.is_empty() {
            blocks.push(json!({
                "type": "section",
                "text": {
                    "type": "mrkdwn",
                    "text": section_text(&raw),
                    "verbatim": true,
                }
            }));
        }
        for (i, url) in images.iter().enumerate() {
            let alt = variant
                .media
                .get(i)
                .and_then(|item| item.alt_text.clone())
                .filter(|alt| !alt.is_empty())
                .unwrap_or_else(|| "Image".to_owned());
            blocks.push(json!({
                "type": "image",
                "image_url": url.as_str(),
                "alt_text": alt,
            }));
        }
        payload.insert("blocks".to_owned(), Value::Array(blocks));
    }
    payload.insert("unfurl_links".to_owned(), json!(unfurl));
    payload.insert("unfurl_media".to_owned(), json!(unfurl));
    Value::Object(payload)
}

/// What a dry run reports it would do.
pub(crate) fn plan(variant: &Variant, images: usize) -> Vec<String> {
    let mut steps = vec!["Send the post to the Slack channel with the webhook".to_owned()];
    if images > 0 {
        steps.push(format!(
            "Slack downloads {images} image(s) from the signed media links"
        ));
    }
    if variant.media.iter().any(|item| item.alt_text.is_some()) {
        steps.push("Alt text is sent with each image block".to_owned());
    }
    steps
}

#[cfg(test)]
#[allow(
    clippy::unwrap_used,
    clippy::panic,
    clippy::needless_pass_by_value,
    clippy::assert_is_empty,
    clippy::cloned_ref_to_slice_refs
)]
mod tests {
    use postit_agent_kit::testkit::MemoryMediaHost;
    use postit_core::{
        AccountId, AccountRef, MediaAssetId, MediaAssetState, MediaError, MediaItem, MediaKind,
        PlatformId, PostKind, UserId,
    };
    use uuid::Uuid;

    use super::*;

    fn asset(mime: &str) -> MediaAsset {
        MediaAsset {
            id: MediaAssetId::from_uuid(Uuid::now_v7()),
            owner_id: UserId::from_uuid(Uuid::now_v7()),
            kind: MediaKind::Image,
            mime: mime.to_owned(),
            bytes: 100,
            width: Some(64),
            height: Some(64),
            duration_ms: None,
            sha256: None,
            state: MediaAssetState::Ready,
            derived_from: None,
        }
    }

    fn variant(text: &str, items: &[(MediaAsset, Option<&str>)], options: Value) -> Variant {
        Variant {
            target: AccountRef {
                platform: PlatformId::new("slack").unwrap(),
                account: AccountId::from_uuid(Uuid::now_v7()),
                remote_id: "T123/general".to_owned(),
            },
            kind: PostKind::Post,
            text: text.to_owned(),
            media: items
                .iter()
                .map(|(asset, alt)| MediaItem {
                    asset: asset.id,
                    alt_text: alt.map(str::to_owned),
                })
                .collect(),
            link: None,
            tags: Vec::new(),
            disclose_ai_generated: false,
            reply_to: None,
            email: None,
            options: options.as_object().cloned().unwrap_or_default(),
        }
    }

    struct LocalHost;

    impl MediaHost for LocalHost {
        fn public_url(&self, asset: &MediaAsset, ttl: Duration) -> Result<Url, MediaError> {
            let _ = ttl;
            Url::parse(&format!("https://postit.local/{}", asset.id))
                .map_err(|e| MediaError::Io(e.to_string()))
        }
    }

    fn urls(images: usize) -> Vec<Url> {
        (0..images)
            .map(|i| Url::parse(&format!("https://media.example.com/{i}")).unwrap())
            .collect()
    }

    #[test]
    fn escape_leaves_slack_markup_alone() {
        assert_eq!(
            escape("<!channel> & <@U1>"),
            "&lt;!channel&gt; &amp; &lt;@U1&gt;"
        );
        assert_eq!(escape("*bold*"), "*bold*");
        assert_eq!(
            escape("see https://example.com/a?b=1&c=2"),
            "see https://example.com/a?b=1&amp;c=2"
        );
    }

    #[test]
    fn section_text_wraps_bare_urls() {
        assert_eq!(
            section_text("see https://example.com/a?b=1&c=2."),
            "see <https://example.com/a?b=1&amp;c=2>."
        );
        assert_eq!(
            section_text("a https://example.com/x, b"),
            "a <https://example.com/x>, b"
        );
        for stop in [" ", "<", ">", "|"] {
            let text = format!("https://example.com/x{stop}tail");
            assert_eq!(
                section_text(&text),
                format!("<https://example.com/x>{}tail", escape(stop))
            );
        }
        assert_eq!(
            section_text("@here #general <!channel>"),
            escape("@here #general <!channel>")
        );
    }

    #[test]
    fn text_and_alt_limits_are_measured_as_sent() {
        let host = MemoryMediaHost::new();
        let over = "&".repeat(801);
        let found = violations(&variant(&over, &[], json!({})), &[], &host);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].code, ViolationCode::TextTooLong);
        assert_eq!(found[0].params["max"], 4_000);
        assert_eq!(found[0].params["actual"], 4_005);
        assert!(violations(&variant(&"&".repeat(800), &[], json!({})), &[], &host).is_empty());

        let image = asset("image/png");
        let text = format!("{} https://example.com/x", "a".repeat(2_977));
        assert_eq!(text.len(), 2_999);
        let found = violations(
            &variant(&text, &[(image.clone(), None)], json!({})),
            &[image.clone()],
            &host,
        );
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].code, ViolationCode::TextTooLong);
        assert_eq!(found[0].params["max"], 3_000);

        let alt = "a".repeat(2_001);
        let found = violations(
            &variant("", &[(image.clone(), Some(alt.as_str()))], json!({})),
            &[image],
            &host,
        );
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].code, ViolationCode::AgentRule);
        assert_eq!(found[0].path.as_deref(), Some("media[0].alt_text"));
    }

    #[test]
    fn escaped_alt_fallback_is_measured_against_top_level_limit() {
        let host = MemoryMediaHost::new();
        let image = asset("image/png");
        let ok_alt = "&".repeat(800);
        let found = violations(
            &variant("", &[(image.clone(), Some(ok_alt.as_str()))], json!({})),
            &[image.clone()],
            &host,
        );
        assert!(found.is_empty(), "{found:?}");
        let over_alt = "&".repeat(801);
        let found = violations(
            &variant("", &[(image.clone(), Some(over_alt.as_str()))], json!({})),
            &[image],
            &host,
        );
        assert_eq!(found.len(), 1, "{found:?}");
        assert_eq!(found[0].code, ViolationCode::TextTooLong);
        assert_eq!(found[0].path.as_deref(), Some("text"));
        assert_eq!(found[0].params["max"], 4_000);
        assert_eq!(found[0].params["actual"], 4_005);
    }

    #[test]
    fn reachable_hosts() {
        let ok = |u: &str| reachable(&Url::parse(u).unwrap());
        assert!(ok("https://media.example.com"));
        for bad in [
            "http://media.example.com",
            "https://10.0.0.5",
            "https://[::1]",
            "https://media",
            "https://postit.local",
            "https://x.localhost",
            "https://x.internal",
        ] {
            assert!(!ok(bad), "{bad}");
        }
        let host = LocalHost;
        let image = asset("image/png");
        let found = violations(
            &variant("hi", &[(image.clone(), None)], json!({})),
            &[image],
            &host,
        );
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].code, ViolationCode::AgentRule);
        assert_eq!(found[0].path.as_deref(), Some("media"));
        assert!(
            violations(&variant("hi", &[], json!({})), &[], &host).is_empty(),
            "text posts are unaffected"
        );
    }

    fn block_text<'a>(payload: &'a Value, ty: &str) -> Vec<&'a Value> {
        let Some(blocks) = payload.get("blocks").and_then(Value::as_array) else {
            return Vec::new();
        };
        blocks.iter().filter(|b| b["type"] == ty).collect()
    }

    #[test]
    fn payload_shape() {
        let text = payload(&variant("hello", &[], json!({})), &[]);
        assert_eq!(text["text"], "hello");
        assert_eq!(text["unfurl_links"], true);
        assert_eq!(text["unfurl_media"], true);
        assert!(text.get("blocks").is_none());
        assert!(text.get("link_names").is_none());
        assert!(text.get("parse").is_none());
        let hidden = payload(
            &variant("hello", &[], json!({"no_link_preview": true})),
            &[],
        );
        assert_eq!(hidden["unfurl_links"], false);
        assert_eq!(hidden["unfurl_media"], false);

        let image = asset("image/png");
        let items = [(image.clone(), Some("a picture"))];
        let imgs = urls(1);
        let p = payload(&variant("hi", &items, json!({})), &imgs);
        assert_eq!(p["text"], "hi");
        let sections = block_text(&p, "section");
        assert_eq!(sections.len(), 1);
        assert_eq!(sections[0]["text"]["type"], "mrkdwn");
        assert_eq!(sections[0]["text"]["verbatim"], true);
        assert_eq!(sections[0]["text"]["text"], "hi");
        let images = block_text(&p, "image");
        assert_eq!(images.len(), 1);
        assert_eq!(images[0]["image_url"], imgs[0].as_str());
        assert_eq!(images[0]["alt_text"], "a picture");
        assert!(p.get("link_names").is_none());
        assert!(p.get("parse").is_none());

        let no_text = payload(&variant("", &items, json!({})), &imgs);
        assert_eq!(no_text["text"], "a picture");
        assert!(block_text(&no_text, "section").is_empty());
        assert_eq!(block_text(&no_text, "image").len(), 1);

        let missing = [(image.clone(), None)];
        let p = payload(&variant("", &missing, json!({})), &imgs);
        assert_eq!(p["text"], "Image");
        assert_eq!(block_text(&p, "image")[0]["alt_text"], "Image");
    }

    #[test]
    fn nothing_pings() {
        let mentions = "@here @channel @everyone <!channel>";
        let host = MemoryMediaHost::new();
        let image = asset("image/png");
        let cases = [
            (variant(mentions, &[], json!({})), vec![]),
            (
                variant(mentions, &[(image.clone(), None)], json!({})),
                vec![image.clone()],
            ),
            (
                variant("", &[(image.clone(), Some(mentions))], json!({})),
                vec![image],
            ),
            (
                variant("hi", &[(asset("image/png"), Some(mentions))], json!({})),
                vec![asset("image/png")],
            ),
        ];
        for (v, assets) in cases {
            assert!(violations(&v, &assets, &host).is_empty());
            let count = if v.media.is_empty() { 0 } else { v.media.len() };
            let p = payload(&v, &urls(count));
            let text = p["text"].as_str().unwrap();
            assert!(!text.contains("<!"), "{text}");
            for section in block_text(&p, "section") {
                let body = section["text"]["text"].as_str().unwrap();
                assert!(!body.contains("<!"), "{body}");
                assert_eq!(section["text"]["verbatim"], true);
            }
        }
    }
}
