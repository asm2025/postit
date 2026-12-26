//! What a Discord post sends: validation only this agent knows, the JSON payload, and the
//! steps a dry run reports.

use postit_agent_kit::files;
use postit_core::{MediaAsset, Variant, Violation, post_text};
use serde_json::{Map, Value, json};

use crate::client::message;
use crate::descriptor::{ALT_MAX, TOTAL_MAX_BYTES};

/// Discord message flags.
const SUPPRESS_EMBEDS: u64 = 4;
const SUPPRESS_NOTIFICATIONS: u64 = 4_096;

fn flag(variant: &Variant, name: &str) -> bool {
    variant
        .options
        .get(name)
        .and_then(Value::as_bool)
        .unwrap_or(false)
}

/// The rules only this agent knows: the sum of all files, and the alt-text length. Text
/// length, file count, file types, and per-file size are the descriptor's, checked by core
/// validation.
pub(crate) fn violations(variant: &Variant, assets: &[MediaAsset]) -> Vec<Violation> {
    let mut found = Vec::new();
    let total: u64 = variant
        .media
        .iter()
        .filter_map(|item| assets.iter().find(|asset| asset.id == item.asset))
        .map(|asset| asset.bytes)
        .sum();
    if total > TOTAL_MAX_BYTES {
        found.push(
            Violation::agent_rule(message(
                "files_too_large",
                "The files in this post add up to more than Discord takes in one post. Send \
                 fewer files, or smaller ones, and split the rest into another post.",
            ))
            .at("media")
            .param("max_bytes", TOTAL_MAX_BYTES)
            .param("actual_bytes", total),
        );
    }
    for (i, item) in variant.media.iter().enumerate() {
        if let Some(alt) = &item.alt_text {
            let len = u64::try_from(alt.chars().count()).unwrap_or(u64::MAX);
            if len > u64::try_from(ALT_MAX).unwrap_or(u64::MAX) {
                found.push(
                    Violation::agent_rule(message(
                        "alt_text_too_long",
                        "The alt text is longer than Discord accepts. Shorten it to at most \
                         1,024 characters.",
                    ))
                    .at(format!("media[{i}].alt_text"))
                    .param("max_chars", u64::try_from(ALT_MAX).unwrap_or(u64::MAX))
                    .param("actual_chars", len),
                );
            }
        }
    }
    found
}

/// The JSON body sent with a text post or beside the uploaded files. `allowed_mentions` is
/// always empty so the text can never ping a whole channel.
pub(crate) fn payload(variant: &Variant, assets: &[MediaAsset]) -> Value {
    let text = post_text(variant);
    let mut payload = Map::new();
    if !text.trim().is_empty() {
        payload.insert("content".to_owned(), json!(text));
    }
    payload.insert("allowed_mentions".to_owned(), json!({"parse": []}));
    let mut flags = 0_u64;
    if flag(variant, "silent") {
        flags |= SUPPRESS_NOTIFICATIONS;
    }
    if flag(variant, "no_link_preview") {
        flags |= SUPPRESS_EMBEDS;
    }
    payload.insert("flags".to_owned(), json!(flags));
    if !variant.media.is_empty() {
        let attachments: Vec<Value> = variant
            .media
            .iter()
            .enumerate()
            .filter_map(|(i, item)| {
                let asset = assets.iter().find(|asset| asset.id == item.asset)?;
                let mut attachment = Map::new();
                attachment.insert("id".to_owned(), json!(i));
                attachment.insert("filename".to_owned(), json!(files::file_name(asset, i)));
                if let Some(alt) = item
                    .alt_text
                    .as_deref()
                    .filter(|alt| !alt.trim().is_empty())
                {
                    attachment.insert("description".to_owned(), json!(alt));
                }
                Some(Value::Object(attachment))
            })
            .collect();
        if !attachments.is_empty() {
            payload.insert("attachments".to_owned(), Value::Array(attachments));
        }
    }
    Value::Object(payload)
}

/// What a dry run reports it would do.
pub(crate) fn plan(variant: &Variant, assets: &[MediaAsset]) -> Vec<String> {
    let mut steps = Vec::new();
    for (i, asset) in assets.iter().enumerate() {
        let alt = variant
            .media
            .get(i)
            .and_then(|item| item.alt_text.as_ref())
            .map_or("", String::as_str);
        steps.push(format!(
            "Upload file{} ({}, {} bytes){}",
            i + 1,
            asset.mime,
            asset.bytes,
            if alt.is_empty() {
                String::new()
            } else {
                format!(" with alt text \"{alt}\"")
            }
        ));
    }
    steps.push("Send the post to the Discord channel with the webhook".to_owned());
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
    use postit_core::{
        AccountId, AccountRef, AgentDescriptor, MediaAssetId, MediaAssetState, MediaItem,
        MediaKind, PlatformId, PostKind, Schedule, UserId, Variant, ViolationCode, validate_target,
    };
    use serde_json::json;
    use uuid::Uuid;

    use super::*;
    use crate::descriptor::descriptor;

    fn asset(mime: &str, bytes: u64) -> MediaAsset {
        MediaAsset {
            id: MediaAssetId::from_uuid(Uuid::now_v7()),
            owner_id: UserId::from_uuid(Uuid::now_v7()),
            kind: if mime.starts_with("video/") {
                MediaKind::Video
            } else {
                MediaKind::Image
            },
            mime: mime.to_owned(),
            bytes,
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
                platform: PlatformId::new("discord").unwrap(),
                account: AccountId::from_uuid(Uuid::now_v7()),
                remote_id: "987654321098765432".to_owned(),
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

    #[test]
    fn total_size_and_alt_text_are_checked() {
        let files: Vec<MediaAsset> = (0..4).map(|_| asset("image/png", 6_291_456)).collect();
        let items: Vec<_> = files.iter().cloned().map(|a| (a, None)).collect();
        assert_eq!(files.iter().map(|a| a.bytes).sum::<u64>(), TOTAL_MAX_BYTES);
        assert!(violations(&variant("", &items, json!({})), &files).is_empty());

        let mut bigger = files.clone();
        bigger[0].bytes += 1;
        let items: Vec<_> = bigger.iter().cloned().map(|a| (a, None)).collect();
        let found = violations(&variant("", &items, json!({})), &bigger);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].code, ViolationCode::AgentRule);
        assert_eq!(found[0].path.as_deref(), Some("media"));

        let first = asset("image/png", 10);
        let second = asset("image/png", 10);
        let ok_alt = "a".repeat(1_024);
        let items = [
            (first.clone(), Some("fine")),
            (second.clone(), Some(ok_alt.as_str())),
        ];
        assert!(
            violations(
                &variant("", &items, json!({})),
                &[first.clone(), second.clone()]
            )
            .is_empty()
        );
        let too_long = "a".repeat(1_025);
        let items = [
            (first.clone(), None),
            (second.clone(), Some(too_long.as_str())),
        ];
        let found = violations(&variant("", &items, json!({})), &[first, second]);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].code, ViolationCode::AgentRule);
        assert_eq!(found[0].path.as_deref(), Some("media[1].alt_text"));
    }

    fn validated(v: &Variant, assets: &[MediaAsset]) -> Vec<Violation> {
        let d: AgentDescriptor = descriptor();
        let mut found = validate_target(&postit_core::ValidationInput {
            descriptor: &d,
            options_schema: &d.options_schema,
            variant: v,
            media: assets,
            schedule: Schedule::Now,
            now: chrono::Utc::now(),
        });
        found.extend(violations(v, assets));
        found
    }

    #[test]
    fn shared_validation_counts_utf16_with_emoji_links_and_tags() {
        let under = "a".repeat(1_997) + "😀"; // 1,997 + 2 = 1,999? with tag below
        let v = variant(&under, &[], json!({}));
        assert!(
            validated(&v, &[])
                .iter()
                .all(|v| v.code != ViolationCode::TextTooLong)
        );
        let mut with_tag = v.clone();
        with_tag.tags = vec!["a".to_owned()]; // "\n\n#a" adds 4 units
        assert!(
            validated(&with_tag, &[])
                .iter()
                .any(|v| v.code == ViolationCode::TextTooLong)
        );

        // 2,000 UTF-16 units pass exactly; one more fails.
        let exact = variant(&"a".repeat(2_000), &[], json!({}));
        assert!(validated(&exact, &[]).is_empty());
        let over = variant(&"a".repeat(2_001), &[], json!({}));
        let found = validated(&over, &[]);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].code, ViolationCode::TextTooLong);
        assert_eq!(found[0].params["max"], 2_000);

        // An emoji is two UTF-16 units: 1,999 ASCII letters plus one emoji is 2,001.
        let emoji = variant(&format!("{}😀", "a".repeat(1_999)), &[], json!({}));
        assert!(
            validated(&emoji, &[])
                .iter()
                .any(|v| v.code == ViolationCode::TextTooLong)
        );
        // With a link and a tag, the composed length is what counts.
        let mut with_link = variant(&"a".repeat(1_976), &[], json!({}));
        with_link.link = Some(url::Url::parse("https://example.com/x").unwrap());
        with_link.tags = vec!["tag".to_owned()];
        assert!(
            validated(&with_link, &[])
                .iter()
                .any(|v| v.code == ViolationCode::TextTooLong)
        );
    }

    #[test]
    fn payload_shape() {
        let image = asset("image/jpeg", 100);
        let second = asset("image/png", 200);
        let text = payload(&variant("hello", &[], json!({})), &[]);
        assert_eq!(text["content"], "hello");
        assert_eq!(text["allowed_mentions"], json!({"parse": []}));
        assert_eq!(text["flags"], 0);
        assert!(text.get("attachments").is_none());
        assert_eq!(
            payload(&variant("@everyone hi", &[], json!({})), &[])["content"],
            "@everyone hi"
        );

        for (options, flags) in [
            (json!({}), 0),
            (json!({"no_link_preview": true}), 4),
            (json!({"silent": true}), 4096),
            (json!({"silent": true, "no_link_preview": true}), 4100),
        ] {
            assert_eq!(payload(&variant("x", &[], options), &[])["flags"], flags);
        }

        let items = [(image.clone(), Some("a cat"))];
        let with_media = payload(&variant("see", &items, json!({})), &[image.clone()]);
        assert_eq!(
            with_media["attachments"],
            json!([{"id": 0, "filename": "file0.jpg", "description": "a cat"}])
        );
        let no_alt = payload(
            &variant("", &[(image.clone(), None)], json!({})),
            &[image.clone()],
        );
        assert!(no_alt.get("content").is_none());
        assert_eq!(
            no_alt["attachments"],
            json!([{"id": 0, "filename": "file0.jpg"}])
        );
        let blank = payload(
            &variant("   ", &[(image.clone(), Some("   "))], json!({})),
            &[image.clone()],
        );
        assert!(blank.get("content").is_none());
        assert_eq!(
            blank["attachments"],
            json!([{"id": 0, "filename": "file0.jpg"}])
        );

        let items = [(image.clone(), None), (second.clone(), None)];
        let p = payload(&variant("", &items, json!({})), &[image, second]);
        assert_eq!(p["attachments"][1]["filename"], "file1.png");
    }
}
