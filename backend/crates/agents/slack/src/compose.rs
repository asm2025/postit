//! What a Slack post sends: escaping, validation only this agent knows, the JSON payload,
//! and the steps a dry run reports.

use std::time::Duration;

use postit_core::{
    MediaAsset, MediaHost, SuggestedFix, TextMeasure, Variant, Violation, ViolationCode, post_text,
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
        '.' | ',' | ';' | ':' | '!' | '?' | '"' | '\'' | '*' | '_' | '~'
    )
}

/// Length of `url_part` after trimming trailing sentence punctuation, Slack mrkdwn delimiters
/// (`*`, `_`, `~`), and unmatched closing brackets (`)`, `]`, `}`). Balanced brackets inside a
/// URL (such as `https://en.wikipedia.org/wiki/Rust_(film)`) stay part of the link.
///
/// The brackets are counted once, so a long run of closing brackets costs linear time.
fn url_core_len(url_part: &str) -> usize {
    // For each kind of bracket, how many closing ones have no opening one.
    let mut unmatched = [('(', ')'), ('[', ']'), ('{', '}')].map(|(open, close)| {
        let opens = url_part.matches(open).count();
        let closes = url_part.matches(close).count();
        (close, closes.saturating_sub(opens))
    });
    let mut len = url_part.len();
    for last in url_part.chars().rev() {
        if !is_url_trailing(last) {
            let Some((_, extra)) = unmatched
                .iter_mut()
                .find(|(close, extra)| *close == last && *extra > 0)
            else {
                break;
            };
            *extra -= 1;
        }
        len -= last.len_utf8();
    }
    len
}

/// Length of the code span or fenced code block `text` starts with, if it starts with one.
fn code_len(text: &str) -> Option<usize> {
    if let Some(inside) = text.strip_prefix("```")
        && let Some(close) = inside.find("```")
    {
        return Some(3 + close + 3);
    }
    let inside = text.strip_prefix('`')?;
    let close = inside.find(['`', '\n'])?;
    (close > 0 && inside[close..].starts_with('`')).then_some(1 + close + 1)
}

/// Escapes `text` and wraps each bare URL as `<url>`, which a `verbatim` section needs to
/// make links clickable. URLs inside backtick code spans or fenced code blocks are left
/// unwrapped; trailing punctuation, mrkdwn formatting delimiters, and unmatched closing
/// brackets stay outside the link.
#[must_use]
pub fn section_text(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    // `plain` starts the text not written yet; `at` is where the scan stands. Every step moves
    // `at` past what it read, so the whole scan is linear.
    let (mut plain, mut at) = (0, 0);
    while let Some(found) = text[at..].find(['`', 'h']) {
        at += found;
        let tail = &text[at..];
        if let Some(code) = code_len(tail) {
            at += code;
            continue;
        }
        if !tail.starts_with("http://") && !tail.starts_with("https://") {
            at += 1;
            continue;
        }
        let end = tail
            .find(|c: char| c.is_whitespace() || matches!(c, '<' | '>' | '|' | '`'))
            .unwrap_or(tail.len());
        let core = url_core_len(&tail[..end]);
        out.push_str(&escape(&text[plain..at]));
        out.push('<');
        out.push_str(&escape(&tail[..core]));
        out.push('>');
        plain = at + core;
        at += end;
    }
    out.push_str(&escape(&text[plain..]));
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

/// `text_too_long` for a post whose text is `actual` units as sent. The suggested fix leaves
/// room for what sending adds to the post's own text (escaping, link brackets, the link, and
/// the tags); when that fills the limit by itself, no fix is suggested, as in core.
fn text_violation(variant: &Variant, max: u32, actual: u32) -> Violation {
    let violation = Violation::new(ViolationCode::TextTooLong)
        .at("text")
        .param("max", max)
        .param("actual", actual)
        .param(
            "measure",
            serde_json::to_value(TextMeasure::Utf16Units).unwrap_or_default(),
        );
    let added = actual.saturating_sub(utf16_len(&variant.text));
    if added < max {
        violation.fix(SuggestedFix::ShortenText { max: max - added })
    } else {
        violation
    }
}

/// The first image's alt text is the notification text of a post without text, and is escaped
/// there: a violation when that passes Slack's limit. One over [`ALT_MAX`] is already reported.
fn alt_fallback_violation(variant: &Variant) -> Option<Violation> {
    let alt = variant.media.first()?.alt_text.as_deref()?;
    let actual = utf16_len(&escape(alt));
    let reported = alt.chars().count() > ALT_MAX;
    (!alt.trim().is_empty() && !reported && actual > TEXT_MAX).then(|| {
        Violation::agent_rule(message(
            "alt_text_too_long_escaped",
            "The alt text is too long for Slack, which counts each &, <, and > as several \
             characters. Shorten it, or add text to the post.",
        ))
        .at("media[0].alt_text")
        .param("max_chars", TEXT_MAX)
        .param("actual_chars", actual)
    })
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
    let has_text = !raw.trim().is_empty();
    if has_images {
        if has_text {
            let actual = utf16_len(&section_text(&raw));
            if actual > IMAGE_TEXT_MAX {
                found.push(text_violation(variant, IMAGE_TEXT_MAX, actual));
            }
        } else {
            found.extend(alt_fallback_violation(variant));
        }
    } else {
        let actual = utf16_len(&escape(&raw));
        if actual > TEXT_MAX {
            found.push(text_violation(variant, TEXT_MAX, actual));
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
        let has_text = !raw.trim().is_empty();
        let fallback = if has_text {
            raw.clone()
        } else {
            variant
                .media
                .first()
                .and_then(|item| item.alt_text.clone())
                .filter(|alt| !alt.trim().is_empty())
                .unwrap_or_else(|| "Image".to_owned())
        };
        payload.insert("text".to_owned(), json!(escape(&fallback)));
        let mut blocks = Vec::new();
        if has_text {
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
                .filter(|alt| !alt.trim().is_empty())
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
            animated: false,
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
        // Balanced brackets inside a URL stay part of the link; unmatched outer brackets do not.
        assert_eq!(
            section_text("https://en.wikipedia.org/wiki/Rust_(film)"),
            "<https://en.wikipedia.org/wiki/Rust_(film)>"
        );
        assert_eq!(
            section_text("(see https://en.wikipedia.org/wiki/Rust_(film))."),
            "(see <https://en.wikipedia.org/wiki/Rust_(film)>)."
        );
        assert_eq!(
            section_text("(https://example.com/x)"),
            "(<https://example.com/x>)"
        );
        // Slack mrkdwn formatting delimiters stay outside the link.
        assert_eq!(
            section_text("*https://example.com* _https://example.com_ ~https://example.com~"),
            "*<https://example.com>* _<https://example.com>_ ~<https://example.com>~"
        );
        assert_eq!(
            section_text("*see https://example.com.*"),
            "*see <https://example.com>.*"
        );
        // Code spans and fenced code blocks are left unwrapped.
        assert_eq!(
            section_text("run `https://example.com?a=1&b=2` now"),
            "run `https://example.com?a=1&amp;b=2` now"
        );
        assert_eq!(
            section_text("```\nhttps://example.com\n``` and https://example.com"),
            "```\nhttps://example.com\n``` and <https://example.com>"
        );
        assert_eq!(
            section_text("`a https://example.com\n``https://example.com``"),
            "`a <https://example.com>\n``https://example.com``"
        );
        assert_eq!(
            section_text("[https://example.com/a[1]] https://example.com/a)b)"),
            "[<https://example.com/a[1]>] <https://example.com/a)b>)"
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
    fn long_hostile_text_is_wrapped_in_linear_time() {
        // Quadratic work on a body this size takes minutes; linear work, milliseconds.
        const SIZE: usize = 1_000_000;
        let started = std::time::Instant::now();
        let brackets = ")".repeat(SIZE);
        assert_eq!(
            section_text(&format!("https://example.com/{brackets}")),
            format!("<https://example.com/>{brackets}")
        );
        let ticks = "` \n".repeat(SIZE / 3);
        assert_eq!(section_text(&ticks), ticks);
        let urls = section_text(&"https://a.co ".repeat(SIZE / 13));
        assert_eq!(urls.matches('<').count(), SIZE / 13);
        assert!(
            started.elapsed() < Duration::from_secs(20),
            "{:?}",
            started.elapsed()
        );
    }

    #[test]
    fn overlong_text_suggests_a_length_that_fits_as_sent() {
        let host = MemoryMediaHost::new();
        let image = asset("image/png");
        let fix = |text: &str, media: &[(MediaAsset, Option<&str>)]| {
            let assets: Vec<MediaAsset> = media.iter().map(|(asset, _)| asset.clone()).collect();
            let found = violations(&variant(text, media, json!({})), &assets, &host);
            assert_eq!(found.len(), 1, "{found:?}");
            found[0].fix.clone()
        };
        let text = format!("&{}", "a".repeat(4_000));
        assert_eq!(
            fix(&text, &[]),
            Some(SuggestedFix::ShortenText { max: 3_996 })
        );
        assert_eq!(utf16_len(&escape(&text[..3_996])), 4_000);

        // The brackets around a link count too.
        let text = format!("https://example.com/x {}", "a".repeat(3_000));
        assert_eq!(
            fix(&text, &[(image, None)]),
            Some(SuggestedFix::ShortenText { max: 2_998 })
        );
        assert_eq!(utf16_len(&section_text(&text[..2_998])), 3_000);

        // What sending adds fills the limit by itself: no length to suggest.
        assert_eq!(fix(&"&".repeat(1_001), &[]), None);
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
        assert_eq!(found[0].code, ViolationCode::AgentRule);
        assert_eq!(
            found[0].params["message"]["key"],
            "slack.alt_text_too_long_escaped"
        );
        assert_eq!(found[0].path.as_deref(), Some("media[0].alt_text"));
        assert_eq!(found[0].params["max_chars"], 4_000);
        assert_eq!(found[0].params["actual_chars"], 4_005);

        // Alt text over its own limit is reported once, not twice.
        let both = "&".repeat(2_001);
        let image = asset("image/png");
        let found = violations(
            &variant("", &[(image.clone(), Some(both.as_str()))], json!({})),
            &[image],
            &host,
        );
        assert_eq!(found.len(), 1, "{found:?}");
        assert_eq!(found[0].params["message"]["key"], "slack.alt_text_too_long");
    }

    #[test]
    fn whitespace_only_text_and_alt_are_treated_as_empty_for_image_posts() {
        let image = asset("image/png");
        let imgs = urls(1);
        let p = payload(
            &variant("   \n\t ", &[(image.clone(), Some("a cat"))], json!({})),
            &imgs,
        );
        assert_eq!(p["text"], "a cat");
        assert!(block_text(&p, "section").is_empty());
        assert_eq!(block_text(&p, "image")[0]["alt_text"], "a cat");

        let blank_alt = payload(
            &variant("   ", &[(image.clone(), Some("   "))], json!({})),
            &imgs,
        );
        assert_eq!(blank_alt["text"], "Image");
        assert!(block_text(&blank_alt, "section").is_empty());
        assert_eq!(block_text(&blank_alt, "image")[0]["alt_text"], "Image");

        // Whitespace-only text with an overly-long escaped alt still checks the fallback.
        let host = MemoryMediaHost::new();
        let over_alt = "&".repeat(801);
        let found = violations(
            &variant(
                "   ",
                &[(image.clone(), Some(over_alt.as_str()))],
                json!({}),
            ),
            &[image],
            &host,
        );
        assert_eq!(found.len(), 1, "{found:?}");
        assert_eq!(found[0].path.as_deref(), Some("media[0].alt_text"));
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
