//! Resolving a variant's assets and streaming them as multipart parts, shared by agents that
//! upload files.

use postit_core::{
    AgentError, MediaAsset, MediaAssetId, MediaError, MediaStore, Variant, Violation, ViolationCode,
};
use postit_http::stream_body;
use reqwest::multipart::Part;

/// A violation at `media[index]` that stops the post.
fn media_error(index: usize, code: ViolationCode, id: MediaAssetId) -> AgentError {
    AgentError::Validation(vec![
        Violation::new(code)
            .at(format!("media[{index}]"))
            .param("id", id.to_string()),
    ])
}

/// The variant's assets in `variant.media` order.
///
/// # Errors
/// A permanent violation at `media[i]` for an item the caller holds no asset for.
pub fn resolve(variant: &Variant, assets: &[MediaAsset]) -> Result<Vec<MediaAsset>, AgentError> {
    variant
        .media
        .iter()
        .enumerate()
        .map(|(i, item)| {
            assets
                .iter()
                .find(|asset| asset.id == item.asset)
                .cloned()
                .ok_or_else(|| media_error(i, ViolationCode::MediaMissing, item.asset))
        })
        .collect()
}

/// A part streaming the asset's bytes, with the asset's stored type and a generated name.
///
/// # Errors
/// A permanent violation at `media[index]` for a file that is missing or not ready.
pub async fn part(
    store: &dyn MediaStore,
    asset: &MediaAsset,
    index: usize,
) -> Result<Part, AgentError> {
    let stream = store.open(asset).await.map_err(|err| match err {
        MediaError::NotFound => media_error(index, ViolationCode::MediaMissing, asset.id),
        MediaError::NotReady => media_error(index, ViolationCode::MediaNotReady, asset.id),
        _ => AgentError::Transport {
            message: "a media file could not be read".to_owned(),
        },
    })?;
    Part::stream_with_length(stream_body(stream), asset.bytes)
        .file_name(file_name(asset, index))
        .mime_str(&asset.mime)
        .map_err(|_| {
            AgentError::Validation(vec![
                Violation::new(ViolationCode::MediaTypeNotAllowed)
                    .at(format!("media[{index}]"))
                    .param("content_type", asset.mime.clone()),
            ])
        })
}

/// The generated upload name for the asset at `index`: `file0.jpg`.
#[must_use]
pub fn file_name(asset: &MediaAsset, index: usize) -> String {
    format!("file{index}.{}", extension(&asset.mime))
}

/// The extension for an upload's generated name. A name the user chose never reaches the
/// platform.
fn extension(mime: &str) -> &'static str {
    match mime {
        "image/jpeg" => "jpg",
        "image/png" => "png",
        "image/webp" => "webp",
        "image/gif" => "gif",
        "video/mp4" => "mp4",
        "video/quicktime" => "mov",
        _ => "bin",
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use async_trait::async_trait;
    use postit_core::{
        AccountId, AccountRef, AgentError, ByteStream, MediaAsset, MediaAssetId, MediaAssetState,
        MediaError, MediaItem, MediaKind, MediaStore, PlatformId, PostKind, UserId, Variant,
        ViolationCode,
    };
    use uuid::Uuid;

    use super::{part, resolve};

    fn asset(mime: &str) -> MediaAsset {
        MediaAsset {
            id: MediaAssetId::from_uuid(Uuid::now_v7()),
            owner_id: UserId::from_uuid(Uuid::nil()),
            kind: MediaKind::Image,
            mime: mime.to_owned(),
            bytes: 2_048,
            width: Some(64),
            height: Some(64),
            duration_ms: None,
            sha256: None,
            state: MediaAssetState::Ready,
            derived_from: None,
        }
    }

    fn variant(media: &[MediaAssetId]) -> Variant {
        Variant {
            target: AccountRef {
                platform: PlatformId::new("mock").unwrap(),
                account: AccountId::from_uuid(Uuid::nil()),
                remote_id: "remote".to_owned(),
            },
            kind: PostKind::Post,
            text: "hello".to_owned(),
            media: media
                .iter()
                .map(|asset| MediaItem {
                    asset: *asset,
                    alt_text: None,
                })
                .collect(),
            link: None,
            tags: Vec::new(),
            disclose_ai_generated: false,
            reply_to: None,
            email: None,
            options: serde_json::Map::new(),
        }
    }

    struct Missing;

    #[async_trait]
    impl MediaStore for Missing {
        async fn open(&self, _asset: &MediaAsset) -> Result<ByteStream, MediaError> {
            Err(MediaError::NotFound)
        }
    }

    struct NotReady;

    #[async_trait]
    impl MediaStore for NotReady {
        async fn open(&self, _asset: &MediaAsset) -> Result<ByteStream, MediaError> {
            Err(MediaError::NotReady)
        }
    }

    fn violation(err: AgentError) -> (ViolationCode, Option<String>) {
        match err {
            AgentError::Validation(violations) if violations.len() == 1 => {
                let v = &violations[0];
                (v.code, v.path.clone())
            }
            other => panic!("unexpected error: {other:?}"),
        }
    }

    #[test]
    fn resolve_keeps_the_variant_order() {
        let first = asset("image/png");
        let second = asset("image/jpeg");
        let missing = MediaAssetId::from_uuid(Uuid::now_v7());
        let assets = [first.clone(), second.clone()];

        let resolved = resolve(&variant(&[first.id, second.id]), &assets).unwrap();
        assert_eq!(
            resolved.iter().map(|a| a.id).collect::<Vec<_>>(),
            [first.id, second.id]
        );
        let blank = resolve(&variant(&[second.id]), &assets).unwrap();
        assert_eq!(blank[0].id, second.id);
    }

    #[test]
    fn resolve_reports_a_missing_asset_at_its_index() {
        let first = asset("image/png");
        let missing = MediaAssetId::from_uuid(Uuid::now_v7());
        let err = resolve(&variant(&[first.id, missing]), &[first]).unwrap_err();
        assert_eq!(
            violation(err),
            (ViolationCode::MediaMissing, Some("media[1]".to_owned()))
        );
    }

    #[tokio::test]
    async fn part_reports_not_found_and_not_ready() {
        let asset = asset("image/png");
        let err = part(&Missing, &asset, 0).await.unwrap_err();
        assert_eq!(
            violation(err),
            (ViolationCode::MediaMissing, Some("media[0]".to_owned()))
        );
        let err = part(&NotReady, &asset, 1).await.unwrap_err();
        assert_eq!(
            violation(err),
            (ViolationCode::MediaNotReady, Some("media[1]".to_owned()))
        );
    }

    #[test]
    fn file_name_uses_the_extension_table() {
        for (mime, name) in [
            ("image/jpeg", "file0.jpg"),
            ("image/png", "file0.png"),
            ("image/webp", "file0.webp"),
            ("image/gif", "file0.gif"),
            ("video/mp4", "file0.mp4"),
            ("video/quicktime", "file0.mov"),
        ] {
            assert_eq!(super::file_name(&asset(mime), 0), name, "{mime}");
        }
    }
}
