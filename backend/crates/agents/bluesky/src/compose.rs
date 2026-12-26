//! Record keys, format limits, validation the descriptor cannot express, and link-card rules.

use postit_agent_kit::shrink;
use postit_core::{
    DeliveryId, FormatId, FormatSpec, ImageShrinker, MediaAsset, MediaKind, SuggestedFix,
    TextMeasure, Variant, Violation, ViolationCode, measure, post_text,
};
use serde_json::{Value, json};
use sha2::{Digest as _, Sha256};
use url::Url;

use crate::descriptor::{ALT_MAX_CHARS, TEXT_MAX, TEXT_MAX_BYTES};
use crate::facets::{FacetKind, RawFacet};

/// The base32-sortable alphabet Bluesky uses for record keys.
const TID_ALPHABET: &[u8; 32] = b"234567abcdefghijklmnopqrstuvwxyz";

/// The record key for a delivery: a TID carrying the delivery ID's `UUIDv7` time and ten
/// random bits derived from the rest of the ID.
///
/// Delivery IDs are created with `Uuid::now_v7`, so the top 48 bits of the UUID are its
/// millisecond timestamp. A non-v7 UUID gets a stable pseudo-timestamp from the hash instead,
/// so it still produces a valid, distinct key.
#[must_use]
pub fn record_key(delivery: DeliveryId) -> String {
    let uuid = delivery.as_uuid();
    let bytes = uuid.as_bytes();
    let digest = Sha256::digest(&bytes[6..]);
    let clock_id = u64::from(u16::from_be_bytes([digest[0], digest[1]])) & 0x3ff;
    let micros = if bytes[6] >> 4 == 7 {
        let millis = bytes[..6]
            .iter()
            .fold(0_u64, |value, &byte| (value << 8) | u64::from(byte));
        // Spread IDs of one millisecond across its 1,000 microseconds too, so a single
        // millisecond has about a million keys rather than 1,024.
        let sub_millis = u64::from(u16::from_be_bytes([digest[2], digest[3]])) % 1_000;
        millis.saturating_mul(1_000).saturating_add(sub_millis) & ((1_u64 << 53) - 1)
    } else {
        let mut value = 0_u64;
        for &byte in &digest[2..9] {
            value = (value << 8) | u64::from(byte);
        }
        value & ((1_u64 << 53) - 1)
    };
    let tid = (micros << 10) | clock_id;
    let mut chars = [0_u8; 13];
    let mut value = tid;
    for slot in chars.iter_mut().rev() {
        *slot = TID_ALPHABET[(value & 31) as usize];
        value >>= 5;
    }
    String::from_utf8(chars.to_vec()).unwrap_or_else(|_| unreachable!("the TID alphabet is ASCII"))
}

/// Whether the post asks for no link preview card.
pub(crate) fn no_link_preview(variant: &Variant) -> bool {
    variant
        .options
        .get("no_link_preview")
        .and_then(Value::as_bool)
        .unwrap_or(false)
}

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

/// Bluesky's `aspectRatio` object for dimensions that are known and non-zero.
pub(crate) fn aspect_ratio(width: Option<u32>, height: Option<u32>) -> Option<Value> {
    match (width, height) {
        (Some(width), Some(height)) if width > 0 && height > 0 => {
            Some(json!({"width": width, "height": height}))
        }
        _ => None,
    }
}

/// The violations only this agent knows: the text byte limit, the alt-text limit, and
/// images too large to shrink.
pub(crate) fn violations(
    variant: &Variant,
    media: &[MediaAsset],
    formats: &[FormatSpec],
    shrinker: &dyn ImageShrinker,
) -> Vec<Violation> {
    let mut found = Vec::new();
    let text = post_text(variant);
    let own_graphemes = measure(&variant.text, TextMeasure::Graphemes);
    let graphemes = measure(&text, TextMeasure::Graphemes);
    if graphemes > TEXT_MAX {
        let mut violation = Violation::new(ViolationCode::TextTooLong)
            .at("text")
            .param("max", TEXT_MAX)
            .param("actual", graphemes)
            .param("measure", "graphemes");
        let overhead = graphemes.saturating_sub(own_graphemes);
        if overhead < TEXT_MAX {
            violation = violation.fix(SuggestedFix::ShortenText {
                max: TEXT_MAX - overhead,
            });
        }
        found.push(violation);
    }
    if text.len() > TEXT_MAX_BYTES {
        found.push(
            Violation::new(ViolationCode::TextTooLong)
                .at("text")
                .param("max", TEXT_MAX_BYTES)
                .param("actual", text.len())
                .param("measure", "bytes"),
        );
    }

    let resolved: Vec<&MediaAsset> = variant
        .media
        .iter()
        .filter_map(|item| media.iter().find(|asset| asset.id == item.asset))
        .collect();
    let rules = format_for(formats, variant, &resolved).map(|format| &format.media);
    for (index, item) in variant.media.iter().enumerate() {
        let path = format!("media[{index}]");
        if let Some(alt) = &item.alt_text {
            let chars = alt.chars().count();
            if chars > ALT_MAX_CHARS {
                found.push(
                    Violation::agent_rule(crate::message(
                        "alt_text_too_long",
                        "Alt text is too long. Bluesky accepts up to 2,000 characters.",
                    ))
                    .at(path.clone())
                    .param("max", ALT_MAX_CHARS)
                    .param("actual", chars),
                );
            }
        }
        if let Some(rules) = rules
            && let Some(asset) = media.iter().find(|asset| asset.id == item.asset)
        {
            for mut violation in shrink::violations(std::slice::from_ref(asset), rules, shrinker) {
                violation.path = Some(path.clone());
                found.push(violation);
            }
        }
    }
    found
}

/// The URL a link card is made for: the post's link field, else the first URL in the text.
pub(crate) fn link_card_url(variant: &Variant, text: &str, raw: &[RawFacet]) -> Option<Url> {
    if let Some(link) = &variant.link {
        return Some(link.clone());
    }
    raw.iter().find_map(|facet| match &facet.kind {
        FacetKind::Link => Url::parse(&text[facet.start..facet.end]).ok(),
        _ => None,
    })
}

/// What a dry run reports it would do.
pub(crate) fn plan(variant: &Variant, assets: &[MediaAsset], key: &str) -> Vec<String> {
    let mut steps = vec![format!(
        "Check whether a post already exists under key {key}"
    )];
    for (index, asset) in assets.iter().enumerate() {
        match asset.kind {
            MediaKind::Image => steps.push(format!(
                "Upload image {} ({}, {} bytes) to Bluesky",
                index + 1,
                asset.mime,
                asset.bytes
            )),
            MediaKind::Video => steps.push(format!(
                "Upload the video ({}, {} bytes) to Bluesky's video service and wait for it to finish",
                asset.mime, asset.bytes
            )),
        }
    }
    if assets.is_empty() && !no_link_preview(variant) {
        let text = post_text(variant);
        let raw = crate::facets::find_facets(&text);
        if let Some(url) = link_card_url(variant, &text, &raw) {
            steps.push(format!("Read the link card for {url}"));
        }
    }
    steps.push(format!("Create the post record under key {key}"));
    steps
}
