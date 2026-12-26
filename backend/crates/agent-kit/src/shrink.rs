//! Helping platforms report images that are too large to shrink and map shrink failures.

use postit_core::{
    AgentError, ImageShrinker, MediaAsset, MediaAssetState, MediaRules, Message, ShrinkError,
    Violation, pixel_count, shrinkable_image,
};

const TOO_LARGE_KEY: &str = "agent_kit.image_too_large";
const TOO_LARGE_EN: &str = "This image is too large to shrink. Upload a smaller version.";
const UNREADABLE_KEY: &str = "agent_kit.image_unreadable";
const UNREADABLE_EN: &str = "This image could not be read. Upload a different file.";
const DOES_NOT_FIT_KEY: &str = "agent_kit.image_does_not_fit";
const DOES_NOT_FIT_EN: &str =
    "This image could not be made small enough to send. Upload a smaller version.";

fn rule(key: &'static str, en: &'static str) -> AgentError {
    AgentError::Validation(vec![Violation::agent_rule(Message::new_static(key, en))])
}

fn over_limits(asset: &MediaAsset, rules: &MediaRules) -> bool {
    let bytes_over = rules.max_bytes.is_some_and(|max| asset.bytes > max);
    let pixels_over = rules
        .max_pixels
        .is_some_and(|max| pixel_count(asset).is_some_and(|count| count > max));
    bytes_over || pixels_over
}

/// Violations for still images over `rules` that cannot be shrunk because they exceed the
/// shrinker's source pixel limit. Each is an `agent_rule` at `media[index]`.
#[must_use]
pub fn violations(
    assets: &[MediaAsset],
    rules: &MediaRules,
    shrinker: &dyn ImageShrinker,
) -> Vec<Violation> {
    if !rules.shrink_images {
        return Vec::new();
    }
    let max_source_pixels = shrinker.max_source_pixels();
    assets
        .iter()
        .enumerate()
        .filter_map(|(index, asset)| {
            if asset.state != MediaAssetState::Ready
                || !rules.kinds.contains(&asset.kind)
                || !shrinkable_image(asset)
                || !over_limits(asset, rules)
            {
                return None;
            }
            let count = pixel_count(asset)?;
            (count > max_source_pixels).then(|| {
                Violation::agent_rule(Message::new_static(TOO_LARGE_KEY, TOO_LARGE_EN))
                    .at(format!("media[{index}]"))
            })
        })
        .collect()
}

/// Maps a failed shrink to the error the engine reacts to. A storage failure is retryable;
/// every other failure is permanent and carries a message for the user.
#[must_use]
pub fn error(err: ShrinkError) -> AgentError {
    match err {
        ShrinkError::Storage(error) => {
            tracing::warn!(error = %error, "a stored media file could not be read");
            AgentError::Transport {
                message: "a media file could not be read".to_owned(),
            }
        }
        ShrinkError::SourceTooLarge => rule(TOO_LARGE_KEY, TOO_LARGE_EN),
        ShrinkError::Unreadable => rule(UNREADABLE_KEY, UNREADABLE_EN),
        ShrinkError::DoesNotFit => rule(DOES_NOT_FIT_KEY, DOES_NOT_FIT_EN),
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use async_trait::async_trait;
    use postit_core::{
        ImageLimits, ImageShrinker, ImageSource, MediaAssetId, MediaAssetState, MediaError,
        MediaKind, PreparedImage, RetryClass, ShrinkError, UserId, ViolationCode,
    };
    use uuid::Uuid;

    use super::*;

    struct FixedShrinker(u64);

    #[async_trait]
    impl ImageShrinker for FixedShrinker {
        fn max_source_pixels(&self) -> u64 {
            self.0
        }

        async fn shrink(
            &self,
            _source: ImageSource<'_>,
            _limits: ImageLimits,
        ) -> Result<PreparedImage, ShrinkError> {
            Err(ShrinkError::DoesNotFit)
        }
    }

    fn asset(mime: &str, width: Option<u32>, height: Option<u32>, bytes: u64) -> MediaAsset {
        MediaAsset {
            id: MediaAssetId::from_uuid(Uuid::nil()),
            owner_id: UserId::from_uuid(Uuid::nil()),
            kind: if mime.starts_with("video/") {
                MediaKind::Video
            } else {
                MediaKind::Image
            },
            mime: mime.to_owned(),
            bytes,
            width,
            height,
            duration_ms: None,
            sha256: None,
            state: MediaAssetState::Ready,
            animated: false,
            derived_from: None,
        }
    }

    fn rules(max_bytes: u64, max_pixels: Option<u64>) -> MediaRules {
        MediaRules {
            kinds: vec![MediaKind::Image, MediaKind::Video],
            max_bytes: Some(max_bytes),
            max_pixels,
            shrink_images: true,
            ..MediaRules::none()
        }
    }

    #[test]
    fn within_limits_has_no_violation() {
        let shrinker = FixedShrinker(64_000_000);
        let assets = [asset("image/jpeg", Some(100), Some(100), 500)];
        assert_eq!(
            violations(&assets, &rules(1_000, Some(20_000)), &shrinker),
            Vec::new()
        );
    }

    #[test]
    fn over_the_setting_is_a_violation_at_its_media_path() {
        let shrinker = FixedShrinker(1_000);
        let assets = [
            asset("image/jpeg", Some(100), Some(100), 500),
            asset("image/png", Some(100), Some(100), 500),
        ];
        let found = violations(&assets, &rules(100, None), &shrinker);
        assert_eq!(found.len(), 2);
        assert_eq!(found[0].code, ViolationCode::AgentRule);
        assert_eq!(found[0].path.as_deref(), Some("media[0]"));
        assert_eq!(found[1].path.as_deref(), Some("media[1]"));
        assert_eq!(
            found[0].params["message"]["en"],
            "This image is too large to shrink. Upload a smaller version."
        );
    }

    #[test]
    fn animated_non_shrinkable_and_off_rules_are_left_alone() {
        let shrinker = FixedShrinker(1_000);
        let mut gif = asset("image/gif", Some(100), Some(100), 500);
        gif.animated = true;
        let mut animated_png = asset("image/png", Some(100), Some(100), 500);
        animated_png.animated = true;
        let video = asset("video/mp4", Some(100), Some(100), 500);
        let assets = [gif, animated_png, video];
        assert_eq!(
            violations(&assets, &rules(100, None), &shrinker),
            Vec::new()
        );

        let mut off = rules(100, None);
        off.shrink_images = false;
        let jpeg = [asset("image/jpeg", Some(100), Some(100), 500)];
        assert_eq!(violations(&jpeg, &off, &shrinker), Vec::new());
    }

    #[test]
    fn not_ready_or_disallowed_kinds_are_left_alone() {
        let shrinker = FixedShrinker(1_000);
        let mut uploading = asset("image/jpeg", Some(100), Some(100), 500);
        uploading.state = MediaAssetState::Uploading;
        assert_eq!(
            violations(&[uploading], &rules(100, None), &shrinker),
            Vec::new()
        );

        let image = [asset("image/jpeg", Some(100), Some(100), 500)];
        let mut images_only = rules(100, None);
        images_only.kinds = vec![MediaKind::Video];
        assert_eq!(violations(&image, &images_only, &shrinker), Vec::new());

        let mut no_kinds = rules(100, None);
        no_kinds.kinds.clear();
        assert_eq!(violations(&image, &no_kinds, &shrinker), Vec::new());
    }

    #[test]
    fn pixel_limit_alone_triggers_the_check() {
        let shrinker = FixedShrinker(50_000);
        let assets = [asset("image/jpeg", Some(300), Some(300), 10)];
        let found = violations(&assets, &rules(1_000, Some(50_000)), &shrinker);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].path.as_deref(), Some("media[0]"));
    }

    #[test]
    fn error_classes_and_messages() {
        let storage = error(ShrinkError::Storage(MediaError::Io("disk".into())));
        assert_eq!(storage.retry_class(), RetryClass::Retryable);
        assert!(matches!(storage, AgentError::Transport { .. }));

        for (err, message) in [
            (
                ShrinkError::SourceTooLarge,
                "This image is too large to shrink. Upload a smaller version.",
            ),
            (
                ShrinkError::Unreadable,
                "This image could not be read. Upload a different file.",
            ),
            (
                ShrinkError::DoesNotFit,
                "This image could not be made small enough to send. Upload a smaller version.",
            ),
        ] {
            let mapped = error(err);
            assert_eq!(mapped.retry_class(), RetryClass::Permanent);
            assert_eq!(mapped.reason().map(|m| m.en.as_ref()), Some(message));
        }
    }
}
