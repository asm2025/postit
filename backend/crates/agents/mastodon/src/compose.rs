//! Format limits, the agent's own validation, the status form, and the dry-run plan.

use postit_agent_kit::shrink;
use postit_core::{
    EarlierAttempt, FormatId, FormatSpec, ImageShrinker, MediaAsset, MediaKind, SuggestedFix,
    TextMeasure, Variant, Violation, ViolationCode, measure, pixel_count, post_text,
};
use serde_json::Value;

use crate::descriptor::{ALT_MAX_CHARS, GIF_MAX_PIXELS};

/// The format a variant and its resolved media publish as, among `formats`.
pub(crate) fn format_for<'a>(
    formats: &'a [FormatSpec],
    variant: &Variant,
    assets: &[&MediaAsset],
) -> Option<&'a FormatSpec> {
    for format in formats {
        if let Some(selector) = &format.selected_by
            && variant
                .options
                .get(&selector.option)
                .and_then(Value::as_str)
                == Some(selector.value.as_str())
        {
            return Some(format);
        }
    }
    let id = if assets.is_empty() {
        FormatId::Text
    } else if assets.len() == 1 && assets[0].kind == MediaKind::Video {
        FormatId::Video
    } else if assets.len() == 1 && assets[0].kind == MediaKind::Image {
        FormatId::Image
    } else if assets.len() >= 2 && assets.iter().all(|asset| asset.kind == MediaKind::Image) {
        FormatId::Carousel
    } else {
        return None;
    };
    formats.iter().find(|format| format.id == id)
}

/// The text a post sends: its text, link, and tags as one Mastodon status string.
pub(crate) fn status_text(variant: &Variant) -> String {
    post_text(variant)
}

/// The content warning, trimmed; empty counts as none.
pub(crate) fn content_warning(variant: &Variant) -> Option<String> {
    variant
        .options
        .get("content_warning")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|warning| !warning.is_empty())
        .map(str::to_owned)
}

/// Whether the media is hidden behind a tap.
pub(crate) fn sensitive(variant: &Variant) -> bool {
    variant
        .options
        .get("sensitive")
        .and_then(Value::as_bool)
        .unwrap_or(false)
}

/// Who can see the post. Absent means public; validation refuses any other unrecognized value.
pub(crate) fn visibility(variant: &Variant) -> &'static str {
    match variant.options.get("visibility").and_then(Value::as_str) {
        Some("unlisted") => "unlisted",
        Some("private") => "private",
        _ => "public",
    }
}

/// Whether the visibility option is a value Mastodon accepts.
fn visibility_violation(variant: &Variant) -> Option<Violation> {
    match variant.options.get("visibility") {
        None => None,
        Some(Value::String(value))
            if matches!(value.as_str(), "public" | "unlisted" | "private") =>
        {
            None
        }
        Some(Value::String(_)) => Some(
            Violation::new(ViolationCode::OptionNotAllowed)
                .at("options.visibility")
                .param("name", "visibility")
                .param("allowed", vec!["public", "unlisted", "private"]),
        ),
        Some(_) => Some(
            Violation::new(ViolationCode::OptionType)
                .at("options.visibility")
                .param("name", "visibility")
                .param("expected", "string"),
        ),
    }
}

/// The form fields of `POST /api/v1/statuses`.
pub(crate) fn status_form(variant: &Variant, media_ids: &[String]) -> Vec<(String, String)> {
    let mut pairs = vec![
        ("status".to_owned(), status_text(variant)),
        ("sensitive".to_owned(), sensitive(variant).to_string()),
        ("visibility".to_owned(), visibility(variant).to_owned()),
    ];
    if let Some(warning) = content_warning(variant) {
        pairs.push(("spoiler_text".to_owned(), warning));
    }
    for id in media_ids {
        pairs.push(("media_ids[]".to_owned(), id.clone()));
    }
    pairs
}

fn text_violation(path: &str, max: u32, actual: u32, measure: TextMeasure) -> Violation {
    Violation::new(ViolationCode::TextTooLong)
        .at(path)
        .param("max", max)
        .param("actual", actual)
        .param("measure", serde_json::to_value(measure).unwrap_or_default())
}

/// The violations only this agent knows: the content warning counting toward the text limit,
/// the GIF pixel limit, the alt-text limit, and images too large to shrink.
pub(crate) fn violations(
    variant: &Variant,
    media: &[MediaAsset],
    formats: &[FormatSpec],
    shrinker: &dyn ImageShrinker,
) -> Vec<Violation> {
    let mut found = Vec::new();
    if let Some(violation) = visibility_violation(variant) {
        found.push(violation);
    }
    let resolved: Vec<&MediaAsset> = variant
        .media
        .iter()
        .filter_map(|item| media.iter().find(|asset| asset.id == item.asset))
        .collect();
    let format = format_for(formats, variant, &resolved);
    let text = status_text(variant);
    let warning = content_warning(variant);
    if let Some(format) = format {
        let rules = &format.text;
        let text_len = measure(&text, rules.measure);
        let warning_len = warning
            .as_deref()
            .map_or(0, |warning| measure(warning, rules.measure));
        if text.trim().is_empty() {
            // A status with no text takes its content warning as its text.
            if warning_len > rules.max {
                found.push(text_violation(
                    "options.content_warning",
                    rules.max,
                    warning_len,
                    rules.measure,
                ));
            }
        } else if text_len > rules.max {
            let mut violation = text_violation("text", rules.max, text_len, rules.measure);
            let own = measure(&variant.text, rules.measure);
            let overhead = text_len.saturating_sub(own);
            if overhead < rules.max {
                violation = violation.fix(SuggestedFix::ShortenText {
                    max: rules.max - overhead,
                });
            }
            found.push(violation);
        } else if warning_len > 0 && text_len.saturating_add(warning_len) > rules.max {
            found.push(text_violation(
                "options.content_warning",
                rules.max,
                text_len.saturating_add(warning_len),
                rules.measure,
            ));
        }
    }
    let rules = format.map(|format| &format.media);
    for (index, item) in variant.media.iter().enumerate() {
        let path = format!("media[{index}]");
        if let Some(alt) = &item.alt_text {
            let chars = alt.chars().count();
            if chars > ALT_MAX_CHARS {
                found.push(
                    Violation::agent_rule(crate::message(
                        "alt_text_too_long",
                        "Alt text is too long. Mastodon accepts up to 1,500 characters.",
                    ))
                    .at(path.clone())
                    .param("max", ALT_MAX_CHARS)
                    .param("actual", chars),
                );
            }
        }
        if let Some(asset) = media.iter().find(|asset| asset.id == item.asset) {
            if asset.mime.eq_ignore_ascii_case("image/gif")
                && let Some(pixels) = pixel_count(asset)
                && pixels > GIF_MAX_PIXELS
            {
                found.push(
                    Violation::agent_rule(crate::message(
                        "gif_too_large",
                        "This GIF is too large. Mastodon accepts GIFs up to 921,600 pixels (1280 by 720).",
                    ))
                    .at(path.clone())
                    .param("max_pixels", GIF_MAX_PIXELS)
                    .param("actual_pixels", pixels),
                );
            }
            if let Some(rules) = rules {
                for mut violation in
                    shrink::violations(std::slice::from_ref(asset), rules, shrinker)
                {
                    violation.path = Some(path.clone());
                    found.push(violation);
                }
            }
        }
    }
    found
}

/// What a dry run reports it would do.
pub(crate) fn plan(
    variant: &Variant,
    assets: &[MediaAsset],
    earlier_attempt: Option<EarlierAttempt>,
) -> Vec<String> {
    let mut steps = Vec::new();
    if let Some(attempt) = earlier_attempt {
        steps.push(format!(
            "Look for an earlier post since {}",
            attempt.started_at.to_rfc3339()
        ));
    }
    for (index, asset) in assets.iter().enumerate() {
        match asset.kind {
            MediaKind::Image => steps.push(format!(
                "Upload image {} ({}, {} bytes) to Mastodon",
                index + 1,
                asset.mime,
                asset.bytes
            )),
            MediaKind::Video => steps.push(format!(
                "Upload the video ({}, {} bytes) to Mastodon and wait for it to finish processing",
                asset.mime, asset.bytes
            )),
        }
    }
    let audience = match visibility(variant) {
        "unlisted" => "quiet public",
        "private" => "followers",
        _ => "public",
    };
    steps.push(format!("Post to Mastodon with {audience} visibility"));
    steps
}
