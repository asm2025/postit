//! The per-grant Bluesky client: account checks, validation, publishing, and reconciliation.

use std::collections::HashMap;
use std::marker::PhantomData;
use std::sync::Arc;

use async_trait::async_trait;
use bytes::Bytes;
use chrono::SecondsFormat;
use futures::StreamExt as _;
use postit_agent_kit::{link_card, public, shrink, standard};
use postit_core::{
    AccountInfo, AccountRef, AccountStatus, AgentClient, AgentContext, AgentError, Credentials,
    Discovered, DiscoveredAccount, FormatSpec, ImageLimits, ImageSource, MediaAsset, MediaError,
    MediaKind, MediaRules, OptionsSchema, PublishMode, PublishOutcome, PublishProgress,
    PublishReceipt, PublishRequest, ReconcileOutcome, ReconcileRequest, Variant, Violation,
    ViolationCode, post_text,
};
use secrecy::ExposeSecret as _;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};
use url::Url;

use crate::Shared;
use crate::api::POST_COLLECTION;
use crate::api::{Api, CreateRecordResponse, Profile};
use crate::compose;
use crate::credentials::{self, Parsed};
use crate::facets::{self, FacetKind};
use crate::session::{self, Session, SessionKey};
use crate::video::{self, VideoUpload};

/// The largest picture a link card may carry.
const CARD_IMAGE_MAX_BYTES: u64 = 1_000_000;

/// One authenticated GET: the XRPC method, its query, and the errors treated as "no result".
struct GetSpec<'a> {
    method: &'a str,
    query: &'a [(&'a str, &'a str)],
    allow_missing: fn(&AgentError) -> bool,
}

/// A Bluesky client bound to one grant.
pub struct BlueskyClient {
    pub(crate) shared: Arc<Shared>,
    pub(crate) ctx: AgentContext,
}

/// A message keyed `bluesky.<key>`.
pub(crate) fn message(key: &str, en: &'static str) -> postit_core::Message {
    crate::message(key, en)
}

/// The account an app password reaches, named by `remote_id` (its DID).
pub(crate) fn discovered_account(
    remote_id: &str,
    fallback_handle: &str,
    profile: Option<&Profile>,
) -> DiscoveredAccount {
    let (display_name, handle, avatar_url) = profile_values(profile, fallback_handle);
    DiscoveredAccount {
        remote_id: remote_id.to_owned(),
        display_name,
        handle: Some(format!("@{handle}")),
        avatar_url,
        formats: None,
    }
}

fn profile_values(
    profile: Option<&Profile>,
    fallback_handle: &str,
) -> (String, String, Option<Url>) {
    let handle = profile
        .and_then(|profile| profile.handle.as_deref())
        .map(str::trim)
        .filter(|handle| !handle.is_empty())
        .unwrap_or(fallback_handle);
    let display_name = profile
        .and_then(|profile| profile.display_name.as_deref())
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .unwrap_or(handle);
    let avatar_url = profile
        .and_then(|profile| profile.avatar.as_deref())
        .and_then(|raw| Url::parse(raw.trim()).ok())
        .filter(|url| matches!(url.scheme(), "https" | "http"));
    (display_name.to_owned(), handle.to_owned(), avatar_url)
}

fn authentication_refused() -> AgentError {
    AgentError::Authentication {
        message: "Bluesky did not accept the credentials".to_owned(),
        reason: Some(message(
            "app_password_rejected",
            "Bluesky did not accept this app password.",
        )),
    }
}

fn authentication_expired() -> AgentError {
    AgentError::Authentication {
        message: "the Bluesky session could not be renewed".to_owned(),
        reason: None,
    }
}

fn authentication_failed(err: &AgentError) -> bool {
    matches!(err, AgentError::Authentication { .. })
}

/// A handle lookup that failed is retried before anything is posted, never turned into a
/// permanent refusal of the post. A handle that does not exist is not a failure: it stays plain
/// text (see [`Api::resolve_handle`]).
fn resolve_failure(err: AgentError) -> AgentError {
    match err {
        AgentError::Remote {
            status: Some(400..=499),
            ..
        } => AgentError::Transport {
            message: "Bluesky could not resolve a handle".to_owned(),
        },
        other => other,
    }
}

/// What to sign in with: the account's DID once it is known, so a changed handle still reaches
/// the same account, else the handle the user typed.
fn sign_in_identifier<'a>(parsed: &'a Parsed, account: &'a AccountRef) -> &'a str {
    if account.remote_id.is_empty() {
        parsed.handle.as_str()
    } else {
        account.remote_id.as_str()
    }
}

fn same_session(left: &Session, right: &Session) -> bool {
    left.did == right.did
        && left.host == right.host
        && left.access.expose_secret() == right.access.expose_secret()
}

fn media_violation(index: usize, code: ViolationCode, id: postit_core::MediaAssetId) -> AgentError {
    AgentError::Validation(vec![
        Violation::new(code)
            .at(format!("media[{index}]"))
            .param("id", id.to_string()),
    ])
}

/// One authenticated operation run under the account's session lock.
#[async_trait]
trait SessionOp<T>: Send + Sync {
    async fn run(&self, api: &Api<'_>, session: &Session) -> Result<T, AgentError>;
}

/// A GET that authenticates with the session and may treat some errors as "no result".
struct GetOp<'a, T> {
    method: &'a str,
    query: &'a [(&'a str, &'a str)],
    allow_missing: fn(&AgentError) -> bool,
    output: PhantomData<fn() -> T>,
}

#[async_trait]
impl<T: DeserializeOwned + Send + Sync> SessionOp<Option<T>> for GetOp<'_, T> {
    async fn run(&self, api: &Api<'_>, session: &Session) -> Result<Option<T>, AgentError> {
        match api
            .get::<T>(
                &session.host,
                self.method,
                Some(&session.access),
                self.query,
            )
            .await
        {
            Ok(value) => Ok(Some(value)),
            Err(err) if (self.allow_missing)(&err) => Ok(None),
            Err(err) => Err(err),
        }
    }
}

struct PublishOp<'a, 'b> {
    client: &'a BlueskyClient,
    request: PublishRequest<'b>,
    assets: &'a [MediaAsset],
    formats: &'a [FormatSpec],
    key: &'a str,
    progress: &'a dyn PublishProgress,
}

#[async_trait]
impl SessionOp<PublishOutcome> for PublishOp<'_, '_> {
    async fn run(&self, api: &Api<'_>, session: &Session) -> Result<PublishOutcome, AgentError> {
        self.client
            .publish_session(
                api,
                session,
                self.request,
                self.assets,
                self.formats,
                self.key,
                self.progress,
            )
            .await
    }
}

struct ReconcileOp<'a> {
    key: &'a str,
}

#[async_trait]
impl SessionOp<ReconcileOutcome> for ReconcileOp<'_> {
    async fn run(&self, api: &Api<'_>, session: &Session) -> Result<ReconcileOutcome, AgentError> {
        match api
            .get_record(session, &session.did, POST_COLLECTION, self.key)
            .await
            .map_err(crate::refusal_or)?
        {
            Some(record) => Ok(ReconcileOutcome::Found(receipt(
                session, self.key, record.uri,
            ))),
            None => Ok(ReconcileOutcome::Absent),
        }
    }
}

/// The receipt naming a record at `session.did` under `key`.
fn receipt(session: &Session, key: &str, uri: Option<String>) -> PublishReceipt {
    let remote_id = uri
        .filter(|uri| !uri.is_empty())
        .unwrap_or_else(|| format!("at://{}/app.bsky.feed.post/{key}", session.did));
    let remote_url = Url::parse(&format!(
        "https://bsky.app/profile/{}/post/{key}",
        session.did
    ))
    .ok();
    PublishReceipt {
        remote_id: Some(remote_id),
        remote_url,
        container_ref: None,
        remote_publish_at: None,
    }
}

/// An image ready to upload: bytes, type, and displayed dimensions when known.
struct PreparedAsset {
    bytes: Bytes,
    mime: String,
    width: Option<u32>,
    height: Option<u32>,
}

fn sniff_mime(bytes: &Bytes) -> &'static str {
    if bytes.starts_with(&[0x89, b'P', b'N', b'G']) {
        "image/png"
    } else if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        "image/jpeg"
    } else if bytes.starts_with(b"GIF8") {
        "image/gif"
    } else if bytes.len() >= 12 && &bytes[..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        "image/webp"
    } else {
        "image/jpeg"
    }
}

impl BlueskyClient {
    /// The grant's stored credentials.
    async fn parsed(&self) -> Result<Parsed, AgentError> {
        match self.ctx.credentials.credentials().await? {
            Credentials::Fields(fields) => credentials::parse(&fields),
            Credentials::OAuth(_) => Err(AgentError::Authentication {
                message: "this grant holds no app password".to_owned(),
                reason: None,
            }),
        }
    }

    fn user_hosts(&self) -> Result<&postit_http::PublicClient, AgentError> {
        public(&self.ctx.http)
    }

    fn api<'a>(&'a self, client: &'a postit_http::PublicClient) -> Api<'a> {
        Api::new(client, Arc::clone(&self.shared.clock))
    }

    fn effective_formats<'a>(&'a self, formats: &'a [FormatSpec]) -> &'a [FormatSpec] {
        if formats.is_empty() {
            &self.shared.descriptor.formats
        } else {
            formats
        }
    }

    async fn sign_in(
        &self,
        api: &Api<'_>,
        parsed: &Parsed,
        identifier: &str,
    ) -> Result<Session, AgentError> {
        api.create_session(&parsed.server, identifier, &parsed.app_password)
            .await
            .map_err(|err| {
                if crate::api::sign_in_refused(&err) {
                    authentication_refused()
                } else {
                    err
                }
            })
    }

    async fn sign_in_stored(
        &self,
        api: &Api<'_>,
        parsed: &Parsed,
        slot: &mut Option<Session>,
        identifier: &str,
    ) -> Result<(), AgentError> {
        let new = self.sign_in(api, parsed, identifier).await?;
        *slot = Some(new);
        Ok(())
    }

    /// Refreshes an expired or refused session once, then signs in once more with the DID.
    async fn recover(
        &self,
        api: &Api<'_>,
        parsed: &Parsed,
        slot: &mut Option<Session>,
        current: &Session,
        refreshed: &mut bool,
        signed_in: &mut bool,
    ) -> Result<(), AgentError> {
        if !*refreshed {
            *refreshed = true;
            match api.refresh_session(current).await {
                Ok(new) => {
                    *slot = Some(new);
                    Ok(())
                }
                Err(err) if crate::api::sign_in_refused(&err) => {
                    if *signed_in {
                        return Err(authentication_expired());
                    }
                    *signed_in = true;
                    self.sign_in_stored(api, parsed, slot, &current.did).await
                }
                Err(err) => Err(err),
            }
        } else if !*signed_in {
            *signed_in = true;
            self.sign_in_stored(api, parsed, slot, &current.did).await
        } else {
            Err(authentication_expired())
        }
    }

    /// The current session, signing in or refreshing while the per-key lock is held. The lock
    /// is released before the operation runs, so a long upload does not block other calls.
    async fn session_locked(
        &self,
        api: &Api<'_>,
        parsed: &Parsed,
        key: &SessionKey,
        initial_identifier: &str,
        refreshed: &mut bool,
        signed_in: &mut bool,
    ) -> Result<Session, AgentError> {
        let mut slot = self.shared.sessions.lock(key.clone()).await;
        if slot.is_none() {
            let session = self.sign_in(api, parsed, initial_identifier).await?;
            self.shared.sessions.canonicalize(key, &session.did);
            *slot = Some(session);
        }
        let Some(current) = slot.as_ref().cloned() else {
            return Err(authentication_expired());
        };
        if session::access_expired(&current, self.shared.clock.now()) {
            self.recover(api, parsed, &mut slot, &current, refreshed, signed_in)
                .await?;
            return slot.as_ref().cloned().ok_or_else(authentication_expired);
        }
        Ok(current)
    }

    /// Refreshes or signs in again after `attempted` was refused. If another call already
    /// replaced the session, its newer session is used on the next try. If the cache dropped the
    /// session meanwhile, the next try signs in again, which uses up the one sign-in allowed.
    async fn renew_locked(
        &self,
        api: &Api<'_>,
        parsed: &Parsed,
        key: &SessionKey,
        attempted: &Session,
        refreshed: &mut bool,
        signed_in: &mut bool,
    ) -> Result<(), AgentError> {
        let mut slot = self.shared.sessions.lock(key.clone()).await;
        let Some(current) = slot.as_ref().cloned() else {
            if *signed_in {
                return Err(authentication_expired());
            }
            *signed_in = true;
            return Ok(());
        };
        if !same_session(&current, attempted) {
            return Ok(());
        }
        self.recover(api, parsed, &mut slot, &current, refreshed, signed_in)
            .await
    }

    /// Runs `op` with the account's session. The per-key lock covers only acquiring and
    /// renewing the session, so concurrent calls share one sign-in and one refresh without
    /// holding the account while a long upload runs.
    async fn with_session<T, O>(
        &self,
        api: &Api<'_>,
        parsed: &Parsed,
        initial_identifier: &str,
        op: &O,
    ) -> Result<(Session, T), AgentError>
    where
        O: SessionOp<T>,
    {
        // Always key by the typed handle first; the cache aliases it to the DID after sign-in.
        let key = SessionKey::new(&parsed.server, &parsed.handle, &parsed.app_password);
        let mut refreshed = false;
        let mut signed_in = false;
        loop {
            let current = self
                .session_locked(
                    api,
                    parsed,
                    &key,
                    initial_identifier,
                    &mut refreshed,
                    &mut signed_in,
                )
                .await?;
            match op.run(api, &current).await {
                Ok(value) => return Ok((current, value)),
                Err(err) if authentication_failed(&err) => {
                    self.renew_locked(api, parsed, &key, &current, &mut refreshed, &mut signed_in)
                        .await?;
                }
                Err(err) => return Err(err),
            }
        }
    }

    /// Runs `GET method` with the account's session, refreshing once and signing in once more
    /// when the server refuses the session.
    async fn authed_get_optional<T: DeserializeOwned + Send + Sync>(
        &self,
        api: &Api<'_>,
        parsed: &Parsed,
        initial_identifier: &str,
        request: GetSpec<'_>,
    ) -> Result<(Session, Option<T>), AgentError> {
        let op = GetOp::<T> {
            method: request.method,
            query: request.query,
            allow_missing: request.allow_missing,
            output: PhantomData,
        };
        self.with_session(api, parsed, initial_identifier, &op)
            .await
    }

    /// Reads stored image bytes, mapping a missing or unready file to a media violation.
    async fn read_asset(&self, asset: &MediaAsset, index: usize) -> Result<Bytes, AgentError> {
        let mut stream = self
            .ctx
            .media_store
            .open(asset)
            .await
            .map_err(|err| match err {
                MediaError::NotFound => {
                    media_violation(index, ViolationCode::MediaMissing, asset.id)
                }
                MediaError::NotReady => {
                    media_violation(index, ViolationCode::MediaNotReady, asset.id)
                }
                _ => AgentError::Transport {
                    message: "a media file could not be read".to_owned(),
                },
            })?;
        let mut bytes = Vec::new();
        while let Some(chunk) = stream.next().await {
            let chunk = chunk.map_err(|err| AgentError::Transport {
                message: postit_http::redact_secrets(&err.to_string()),
            })?;
            bytes.extend_from_slice(&chunk);
        }
        Ok(Bytes::from(bytes))
    }

    /// The bytes, type, and displayed dimensions of an image to send: the stored file when
    /// within the limits, else the shrinker's smaller upright copy.
    async fn prepare_image(
        &self,
        asset: &MediaAsset,
        index: usize,
        rules: Option<&MediaRules>,
    ) -> Result<PreparedAsset, AgentError> {
        let max_bytes = rules
            .and_then(|rules| rules.max_bytes)
            .unwrap_or(crate::descriptor::IMAGE_MAX_BYTES);
        let max_pixels = rules.and_then(|rules| rules.max_pixels);
        let shrink_enabled = rules.is_some_and(|rules| rules.shrink_images);
        let over = asset.bytes > max_bytes
            || max_pixels.is_some_and(|max| {
                postit_core::pixel_count(asset).is_some_and(|pixels| pixels > max)
            });
        if shrink_enabled && over && postit_core::shrinkable_image(asset) {
            let prepared = self
                .ctx
                .shrinker
                .shrink(
                    ImageSource::Asset(asset),
                    ImageLimits {
                        max_bytes,
                        max_pixels,
                    },
                )
                .await
                .map_err(shrink::error)?;
            Ok(PreparedAsset {
                bytes: prepared.bytes,
                mime: prepared.mime,
                width: prepared.width,
                height: prepared.height,
            })
        } else {
            let bytes = self.read_asset(asset, index).await?;
            Ok(PreparedAsset {
                bytes,
                mime: asset.mime.clone(),
                width: asset.width,
                height: asset.height,
            })
        }
    }

    /// Makes the card picture at most 1,000,000 bytes, or drops it when it cannot be made to
    /// fit.
    async fn card_picture(&self, bytes: Bytes) -> Option<(Bytes, String)> {
        if u64::try_from(bytes.len()).unwrap_or(u64::MAX) <= CARD_IMAGE_MAX_BYTES {
            let mime = sniff_mime(&bytes).to_owned();
            return Some((bytes, mime));
        }
        match self
            .ctx
            .shrinker
            .shrink(
                ImageSource::Bytes(bytes),
                ImageLimits {
                    max_bytes: CARD_IMAGE_MAX_BYTES,
                    max_pixels: None,
                },
            )
            .await
        {
            Ok(prepared)
                if u64::try_from(prepared.bytes.len()).unwrap_or(u64::MAX)
                    <= CARD_IMAGE_MAX_BYTES =>
            {
                Some((prepared.bytes, prepared.mime))
            }
            Ok(_) => {
                tracing::warn!("the link card picture is still too large");
                None
            }
            Err(err) => {
                tracing::warn!(reason = %err, "the link card picture could not be made smaller");
                None
            }
        }
    }

    /// The `embed.external` for a card, or `None` when the page has no usable card.
    async fn external_embed(
        &self,
        api: &Api<'_>,
        session: &Session,
        url: &Url,
    ) -> Result<Option<Value>, AgentError> {
        let Some(card) = link_card(&self.ctx.http, url).await else {
            return Ok(None);
        };
        let mut external = json!({
            "uri": url.as_str(),
            "title": card.title,
            "description": card.description,
        });
        if let Some(picture) = card.picture
            && let Some((bytes, mime)) = self.card_picture(picture).await
        {
            match api.upload_blob(session, &bytes, &mime).await {
                Ok(blob) => external["thumb"] = blob,
                Err(err) => {
                    tracing::warn!(
                        class = ?err.retry_class(),
                        "the link card picture could not be uploaded"
                    );
                }
            }
        }
        Ok(Some(json!({
            "$type": "app.bsky.embed.external",
            "external": external,
        })))
    }

    async fn images_embed(
        &self,
        api: &Api<'_>,
        session: &Session,
        variant: &Variant,
        assets: &[MediaAsset],
        formats: &[FormatSpec],
    ) -> Result<Value, AgentError> {
        let refs: Vec<&MediaAsset> = assets.iter().collect();
        let rules = compose::format_for(formats, variant, &refs).map(|format| &format.media);
        let mut images = Vec::with_capacity(assets.len());
        for (index, asset) in assets.iter().enumerate() {
            let alt = variant
                .media
                .get(index)
                .and_then(|item| item.alt_text.clone())
                .unwrap_or_default();
            let prepared = self.prepare_image(asset, index, rules).await?;
            let blob = api
                .upload_blob(session, &prepared.bytes, &prepared.mime)
                .await
                .map_err(crate::refusal_or)?;
            let mut entry = json!({"alt": alt, "image": blob});
            if let Some(ratio) = compose::aspect_ratio(prepared.width, prepared.height) {
                entry["aspectRatio"] = ratio;
            }
            images.push(entry);
        }
        Ok(json!({"$type": "app.bsky.embed.images", "images": images}))
    }

    async fn video_embed(
        &self,
        api: &Api<'_>,
        session: &Session,
        request: PublishRequest<'_>,
        asset: &MediaAsset,
        progress: &dyn PublishProgress,
    ) -> Result<Value, AgentError> {
        let standard = standard(&self.ctx.http)?;
        let media_index = request
            .variant
            .media
            .iter()
            .position(|item| item.asset == asset.id)
            .unwrap_or(0);
        let upload = VideoUpload {
            ctx: &self.ctx,
            shared: &self.shared,
            api,
            session,
            standard,
            asset,
            media_index,
            container_ref: request.container_ref,
            progress,
        };
        let blob = video::upload_video(&upload).await?;
        let mut embed = json!({"$type": "app.bsky.embed.video", "video": blob});
        if let Some(alt) = request
            .variant
            .media
            .get(media_index)
            .and_then(|item| item.alt_text.as_deref())
        {
            embed["alt"] = json!(alt);
        }
        if let Some(ratio) = compose::aspect_ratio(asset.width, asset.height) {
            embed["aspectRatio"] = ratio;
        }
        Ok(embed)
    }

    /// What a createRecord answer means once getRecord has had its say.
    async fn decide_after_create(
        &self,
        api: &Api<'_>,
        session: &Session,
        key: &str,
        first: AgentError,
    ) -> Result<PublishOutcome, AgentError> {
        match api
            .get_record(session, &session.did, POST_COLLECTION, key)
            .await
        {
            Ok(Some(record)) => Ok(PublishOutcome::Published(receipt(session, key, record.uri))),
            Ok(None) => match first {
                AgentError::Authentication { .. }
                | AgentError::AccountUnreachable { .. }
                | AgentError::Validation(_) => Err(first),
                AgentError::Remote {
                    status: Some(400..=499),
                    ..
                } => Err(crate::refused_post()),
                _ => Err(AgentError::Transport {
                    message: "Bluesky did not confirm the post".to_owned(),
                }),
            },
            Err(_) => Err(AgentError::OutcomeUnknown {
                message: "Bluesky did not answer whether the post exists".to_owned(),
            }),
        }
    }

    #[allow(clippy::too_many_arguments)]
    async fn publish_session(
        &self,
        api: &Api<'_>,
        session: &Session,
        request: PublishRequest<'_>,
        assets: &[MediaAsset],
        formats: &[FormatSpec],
        key: &str,
        progress: &dyn PublishProgress,
    ) -> Result<PublishOutcome, AgentError> {
        if let Some(record) = api
            .get_record(session, &session.did, POST_COLLECTION, key)
            .await
            .map_err(crate::refusal_or)?
        {
            return Ok(PublishOutcome::Published(receipt(session, key, record.uri)));
        }

        let variant = request.variant;
        let text = post_text(variant);
        let raw_facets = facets::find_facets(&text);
        let mut resolved: HashMap<String, Option<String>> = HashMap::new();
        for facet in &raw_facets {
            if let FacetKind::Mention { handle } = &facet.kind
                && !resolved.contains_key(handle)
            {
                let did = api
                    .resolve_handle(session, handle)
                    .await
                    .map_err(resolve_failure)?;
                resolved.insert(handle.clone(), did);
            }
        }
        let record_facets = facets::render(&text, &raw_facets, &resolved);

        let embed = if assets.is_empty() {
            if compose::no_link_preview(variant) {
                None
            } else if let Some(url) = compose::link_card_url(variant, &text, &raw_facets) {
                self.external_embed(api, session, &url).await?
            } else {
                None
            }
        } else if assets.len() == 1 && assets[0].kind == MediaKind::Video {
            Some(
                self.video_embed(api, session, request, &assets[0], progress)
                    .await?,
            )
        } else {
            Some(
                self.images_embed(api, session, variant, assets, formats)
                    .await?,
            )
        };

        if progress.cancel_requested() {
            return Err(AgentError::Canceled);
        }
        let created_at = self
            .shared
            .clock
            .now()
            .to_rfc3339_opts(SecondsFormat::Secs, true);
        let mut record = json!({
            "$type": "app.bsky.feed.post",
            "text": text,
            "createdAt": created_at,
        });
        if !record_facets.is_empty() {
            record["facets"] = Value::Array(record_facets);
        }
        if let Some(embed) = embed {
            record["embed"] = embed;
        }

        match api.create_record(session, key, &record).await {
            Ok(CreateRecordResponse { uri }) => {
                Ok(PublishOutcome::Published(receipt(session, key, uri)))
            }
            Err(AgentError::RateLimited { retry_after }) => {
                Err(AgentError::RateLimited { retry_after })
            }
            Err(first) => self.decide_after_create(api, session, key, first).await,
        }
    }
}

#[async_trait]
impl AgentClient for BlueskyClient {
    async fn account_info(&self, account: &AccountRef) -> Result<AccountInfo, AgentError> {
        let parsed = self.parsed().await?;
        let user_hosts = self.user_hosts()?;
        let api = self.api(user_hosts);
        let actor = sign_in_identifier(&parsed, account);
        let (session, profile) = self
            .authed_get_optional::<Profile>(
                &api,
                &parsed,
                actor,
                GetSpec {
                    method: "app.bsky.actor.getProfile",
                    query: &[("actor", actor)],
                    allow_missing: crate::api::profile_missing,
                },
            )
            .await?;
        let remote_id = if account.remote_id.is_empty() {
            session.did.clone()
        } else {
            account.remote_id.clone()
        };
        let (display_name, handle, avatar_url) = profile_values(profile.as_ref(), &parsed.handle);
        Ok(AccountInfo {
            remote_id,
            display_name,
            handle: Some(format!("@{handle}")),
            avatar_url,
            status: AccountStatus::Active,
            formats: None,
        })
    }

    async fn discover_accounts(&self) -> Result<Discovered, AgentError> {
        let parsed = self.parsed().await?;
        let user_hosts = self.user_hosts()?;
        let api = self.api(user_hosts);
        let (session, profile) = self
            .authed_get_optional::<Profile>(
                &api,
                &parsed,
                &parsed.handle,
                GetSpec {
                    method: "app.bsky.actor.getProfile",
                    query: &[("actor", &parsed.handle)],
                    allow_missing: crate::api::profile_missing,
                },
            )
            .await?;
        let remote_id = profile
            .as_ref()
            .and_then(|profile| profile.did.as_deref())
            .map(str::trim)
            .filter(|did| !did.is_empty())
            .map_or(session.did, str::to_owned);
        let account = discovered_account(&remote_id, &parsed.handle, profile.as_ref());
        Ok(Discovered {
            accounts: vec![account],
        })
    }

    async fn publish_options(&self, _account: &AccountRef) -> Result<OptionsSchema, AgentError> {
        Ok(self.shared.descriptor.options_schema.clone())
    }

    async fn validate(
        &self,
        variant: &Variant,
        media: &[MediaAsset],
        formats: &[FormatSpec],
    ) -> Result<Vec<Violation>, AgentError> {
        let formats = self.effective_formats(formats);
        Ok(compose::violations(
            variant,
            media,
            formats,
            self.ctx.shrinker.as_ref(),
        ))
    }

    async fn publish(
        &self,
        request: PublishRequest<'_>,
        progress: &dyn PublishProgress,
    ) -> Result<PublishOutcome, AgentError> {
        let variant = request.variant;
        let assets = postit_agent_kit::files::resolve(variant, request.assets)?;
        let formats = self.effective_formats(request.formats);
        let violations = compose::violations(variant, &assets, formats, self.ctx.shrinker.as_ref());
        if !violations.is_empty() {
            return Err(AgentError::Validation(violations));
        }
        let key = compose::record_key(request.idempotency_key);
        if request.mode == PublishMode::DryRun {
            return Ok(PublishOutcome::Simulated {
                planned: compose::plan(variant, &assets, &key),
            });
        }
        if progress.cancel_requested() {
            return Err(AgentError::Canceled);
        }
        let parsed = self.parsed().await?;
        let user_hosts = self.user_hosts()?;
        let api = self.api(user_hosts);
        let identifier = sign_in_identifier(&parsed, &variant.target);
        let op = PublishOp {
            client: self,
            request,
            assets: &assets,
            formats,
            key: &key,
            progress,
        };
        let (_, outcome) = self.with_session(&api, &parsed, identifier, &op).await?;
        Ok(outcome)
    }

    async fn status(
        &self,
        _account: &AccountRef,
        receipt: &PublishReceipt,
    ) -> Result<PublishOutcome, AgentError> {
        if receipt.remote_id.is_some() || receipt.remote_url.is_some() {
            Ok(PublishOutcome::Published(receipt.clone()))
        } else {
            Err(AgentError::Remote {
                status: None,
                code: None,
                message: "this receipt names no Bluesky post".to_owned(),
            })
        }
    }

    async fn reconcile(
        &self,
        request: ReconcileRequest<'_>,
    ) -> Result<ReconcileOutcome, AgentError> {
        let key = compose::record_key(request.idempotency_key);
        let parsed = self.parsed().await?;
        let user_hosts = self.user_hosts()?;
        let api = self.api(user_hosts);
        let identifier = sign_in_identifier(&parsed, &request.variant.target);
        let op = ReconcileOp { key: &key };
        let (_, outcome) = self.with_session(&api, &parsed, identifier, &op).await?;
        Ok(outcome)
    }
}
