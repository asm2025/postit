//! The per-grant Mastodon client: account checks, validation, publishing, and reconciliation.

use std::sync::Arc;

use async_trait::async_trait;
use postit_agent_kit::poll::Poll;
use postit_agent_kit::{files, poll_until, public, shrink};
use postit_core::{
    AccountInfo, AccountRef, AccountStatus, AgentClient, AgentContext, AgentError, Credentials,
    DeliveryId, Discovered, DiscoveredAccount, FormatSpec, ImageLimits, ImageSource, MediaAsset,
    MediaKind, MediaRules, OptionsSchema, PreparedImage, PublishMode, PublishOutcome,
    PublishProgress, PublishReceipt, PublishRequest, ReconcileOutcome, ReconcileRequest, Variant,
    Violation, ViolationCode, pixel_count, shrinkable_image,
};
use reqwest::Method;
use reqwest::multipart::{Form, Part};
use serde::Deserialize;
use serde_json::Value;
use url::Url;

use crate::Shared;
use crate::api::{Account, Api, Body, Call, RequestConfig, encode_segment};
use crate::compose;
use crate::credentials::{self, Parsed};
use crate::instance::{Instance, formats_from};
use crate::lookup::{self, Lookup, Sent};

/// A Mastodon client bound to one grant.
pub struct MastodonClient {
    pub(crate) shared: Arc<Shared>,
    pub(crate) ctx: AgentContext,
}

/// The account's domain: the instance answer's canonical domain, or the typed host when the
/// answer leaves it out.
pub(crate) fn instance_domain(instance: &Instance, server: &Url) -> String {
    instance.domain().map_or_else(
        || server.host_str().unwrap_or_default().to_ascii_lowercase(),
        str::to_ascii_lowercase,
    )
}

fn account_values(account: &Account, domain: &str) -> (String, Option<String>, Option<Url>) {
    let username = account
        .username
        .as_deref()
        .map(str::trim)
        .filter(|name| !name.is_empty());
    let acct = account
        .acct
        .as_deref()
        .map(str::trim)
        .map(|acct| acct.trim_start_matches('@'))
        .filter(|acct| !acct.is_empty());
    let handle = acct.or(username).map(|name| {
        if name.contains('@') || domain.is_empty() {
            format!("@{name}")
        } else {
            format!("@{name}@{domain}")
        }
    });
    let display_name = account
        .display_name
        .as_deref()
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .or(username)
        .or_else(|| {
            acct.and_then(|name| name.split('@').next())
                .filter(|name| !name.is_empty())
        })
        .unwrap_or("Mastodon")
        .to_owned();
    let avatar_url = account
        .avatar
        .as_deref()
        .and_then(|raw| Url::parse(raw.trim()).ok())
        .filter(|url| matches!(url.scheme(), "https" | "http"));
    (display_name, handle, avatar_url)
}

/// The account an access token reaches, with the server's own formats.
pub(crate) fn discovered_account(
    instance: &Instance,
    account: &Account,
    domain: &str,
) -> DiscoveredAccount {
    let (display_name, handle, avatar_url) = account_values(account, domain);
    DiscoveredAccount {
        remote_id: format!("{domain}/{}", account.id.trim()),
        display_name,
        handle,
        avatar_url,
        formats: Some(formats_from(instance)),
    }
}

/// The account's ID on its server, from the stored `{domain}/{id}` remote ID.
fn account_id(remote_id: &str) -> Result<String, AgentError> {
    let id = remote_id
        .trim()
        .rsplit_once('/')
        .map_or(remote_id.trim(), |(_, id)| id.trim());
    if id.is_empty() {
        Err(AgentError::Remote {
            status: None,
            code: None,
            message: "the Mastodon account has no ID".to_owned(),
        })
    } else {
        Ok(id.to_owned())
    }
}

fn media_id(value: &Value) -> Option<String> {
    match value.get("id")? {
        Value::String(text) => {
            let trimmed = text.trim();
            (!trimmed.is_empty()).then(|| trimmed.to_owned())
        }
        Value::Number(number) => Some(number.to_string()),
        _ => None,
    }
}

fn is_processing(status: u16) -> bool {
    matches!(status, 202 | 206)
}

/// Whether a media status call says the server could not process the file. Mastodon answers that
/// with `422`, which [`crate::api::hook`] reports as a refused post; a status call posts nothing.
fn media_processing_failed(error: &AgentError) -> bool {
    matches!(error, AgentError::Validation(_))
}

fn media_not_found(error: &AgentError) -> bool {
    matches!(
        error,
        AgentError::Remote {
            status: Some(404),
            ..
        }
    )
}

fn media_extension_asset(asset: &MediaAsset, mime: &str) -> MediaAsset {
    MediaAsset {
        mime: mime.to_owned(),
        ..asset.clone()
    }
}

enum MediaWait {
    Ready(String),
    Gone,
}

#[derive(Deserialize)]
struct StatusAnswer {
    id: String,
    #[serde(default)]
    url: Option<String>,
}

impl MastodonClient {
    /// The grant's stored credentials.
    async fn parsed(&self) -> Result<Parsed, AgentError> {
        match self.ctx.credentials.credentials().await? {
            Credentials::Fields(fields) => credentials::parse(&fields),
            Credentials::OAuth(_) => Err(AgentError::Authentication {
                message: "this grant holds no Mastodon access token".to_owned(),
                reason: None,
            }),
        }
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

    /// Reads the server's instance limits and the account the token belongs to.
    async fn read_account(&self) -> Result<(Instance, Account, String), AgentError> {
        let parsed = self.parsed().await?;
        let user_hosts = public(&self.ctx.http)?;
        let api = self.api(user_hosts);
        let instance = api
            .instance(&parsed.server)
            .await
            .map_err(crate::instance_error)?;
        crate::require_supported_instance(&instance)?;
        let verified = api
            .verify_account(&parsed.server, &parsed.access_token)
            .await?;
        let domain = instance_domain(&instance, &parsed.server);
        Ok((instance, verified, domain))
    }

    async fn get_media(
        &self,
        api: &Api<'_>,
        parsed: &Parsed,
        id: &str,
    ) -> Result<(u16, Value), AgentError> {
        let path = format!("/api/v1/media/{}", encode_segment(id));
        api.request_with_status(RequestConfig {
            method: Method::GET,
            server: &parsed.server,
            path: &path,
            token: Some(&parsed.access_token),
            query: &[],
            headers: &[],
            body: Body::None,
            call: Call::Read,
            timeout: None,
        })
        .await
    }

    /// Waits for an uploaded file to be processed, for at most the media poll timeout. A file
    /// the server no longer has, or could not process, reports `Gone` on the first or any later
    /// poll: it can never be posted, so it has to be uploaded again.
    async fn wait_media_ready(
        &self,
        api: &Api<'_>,
        parsed: &Parsed,
        id: &str,
        progress: &dyn PublishProgress,
    ) -> Result<MediaWait, AgentError> {
        let result = poll_until(
            self.shared.poll_interval,
            self.shared.media_poll_timeout,
            Some(progress),
            || async {
                match self.get_media(api, parsed, id).await {
                    Ok((status, _)) if is_processing(status) => Ok(None),
                    Ok((_, body)) => Ok(Some(MediaWait::Ready(
                        media_id(&body).unwrap_or_else(|| id.to_owned()),
                    ))),
                    Err(error) if media_not_found(&error) || media_processing_failed(&error) => {
                        Ok(Some(MediaWait::Gone))
                    }
                    Err(error) => Err(error),
                }
            },
        )
        .await?;
        match result {
            Poll::Ready(wait) => Ok(wait),
            Poll::TimedOut => Err(AgentError::Transport {
                message: "Mastodon is still processing the media".to_owned(),
            }),
        }
    }

    /// The stored file when within the limits, else the shrinker's smaller copy.
    async fn prepare_image(
        &self,
        asset: &MediaAsset,
        rules: Option<&MediaRules>,
    ) -> Result<Option<PreparedImage>, AgentError> {
        if asset.kind != MediaKind::Image {
            return Ok(None);
        }
        let max_bytes = rules
            .and_then(|rules| rules.max_bytes)
            .unwrap_or(crate::descriptor::IMAGE_MAX_BYTES);
        let max_pixels = rules.and_then(|rules| rules.max_pixels);
        let shrink_enabled = rules.is_some_and(|rules| rules.shrink_images);
        let over = asset.bytes > max_bytes
            || max_pixels.is_some_and(|max| pixel_count(asset).is_some_and(|pixels| pixels > max));
        if shrink_enabled && over && shrinkable_image(asset) {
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
            return Ok(Some(prepared));
        }
        Ok(None)
    }

    async fn media_form(
        &self,
        asset: &MediaAsset,
        index: usize,
        alt: Option<&str>,
        rules: Option<&MediaRules>,
    ) -> Result<Form, AgentError> {
        let part = match self.prepare_image(asset, rules).await? {
            Some(prepared) => Part::bytes(prepared.bytes.to_vec())
                .file_name(files::file_name(
                    &media_extension_asset(asset, &prepared.mime),
                    index,
                ))
                .mime_str(&prepared.mime)
                .map_err(|_| {
                    AgentError::Validation(vec![
                        Violation::new(ViolationCode::MediaTypeNotAllowed)
                            .at(format!("media[{index}]"))
                            .param("content_type", prepared.mime.clone()),
                    ])
                })?,
            None => files::part(&*self.ctx.media_store, asset, index).await?,
        };
        let mut form = Form::new().part("file", part);
        if let Some(alt) = alt.filter(|alt| !alt.trim().is_empty()) {
            form = form.text("description", alt.to_owned());
        }
        Ok(form)
    }

    #[allow(clippy::too_many_arguments)]
    async fn upload_media(
        &self,
        api: &Api<'_>,
        parsed: &Parsed,
        variant: &Variant,
        assets: &[MediaAsset],
        rules: Option<&MediaRules>,
        container_ref: Option<&str>,
        progress: &dyn PublishProgress,
    ) -> Result<Vec<String>, AgentError> {
        let mut ids = Vec::new();
        for (index, asset) in assets.iter().enumerate() {
            if progress.cancel_requested() {
                return Err(AgentError::Canceled);
            }
            let alt = variant
                .media
                .get(index)
                .and_then(|item| item.alt_text.as_deref());
            if asset.kind == MediaKind::Video
                && let Some(saved) = container_ref
            {
                match self.wait_media_ready(api, parsed, saved, progress).await? {
                    MediaWait::Ready(id) => {
                        ids.push(id);
                        continue;
                    }
                    MediaWait::Gone => {}
                }
            }
            let form = self.media_form(asset, index, alt, rules).await?;
            let (status, body) = api
                .request_with_status::<Value>(RequestConfig {
                    method: Method::POST,
                    server: &parsed.server,
                    path: "/api/v2/media",
                    token: Some(&parsed.access_token),
                    query: &[],
                    headers: &[],
                    body: Body::Multipart(form),
                    call: Call::Upload,
                    timeout: Some(self.shared.upload_timeout),
                })
                .await?;
            let id = media_id(&body).ok_or_else(|| AgentError::Transport {
                message: "the Mastodon upload returned no media ID".to_owned(),
            })?;
            if asset.kind == MediaKind::Video {
                progress.save_container_ref(&id).await?;
            }
            if is_processing(status) {
                match self.wait_media_ready(api, parsed, &id, progress).await? {
                    MediaWait::Ready(ready) => ids.push(ready),
                    MediaWait::Gone => {
                        return Err(AgentError::Transport {
                            message: "the uploaded Mastodon media is gone or was not processed"
                                .to_owned(),
                        });
                    }
                }
            } else {
                ids.push(id);
            }
        }
        Ok(ids)
    }

    async fn post_status(
        &self,
        api: &Api<'_>,
        parsed: &Parsed,
        variant: &Variant,
        media_ids: &[String],
        key: DeliveryId,
    ) -> Result<PublishOutcome, AgentError> {
        let pairs = compose::status_form(variant, media_ids);
        let key_text = key.to_string();
        let headers = [("Idempotency-Key", key_text.as_str())];
        let answer: StatusAnswer = api
            .request(RequestConfig {
                method: Method::POST,
                server: &parsed.server,
                path: "/api/v1/statuses",
                token: Some(&parsed.access_token),
                query: &[],
                headers: &headers,
                body: Body::Form(pairs),
                call: Call::Send,
                timeout: Some(self.shared.post_timeout),
            })
            .await?;
        let id = answer.id.trim();
        if id.is_empty() {
            return Err(AgentError::OutcomeUnknown {
                message: "the Mastodon answer could not be read".to_owned(),
            });
        }
        let remote_url = answer
            .url
            .as_deref()
            .and_then(|raw| Url::parse(raw.trim()).ok());
        Ok(PublishOutcome::Published(PublishReceipt {
            remote_id: Some(id.to_owned()),
            remote_url,
            container_ref: None,
            remote_publish_at: None,
        }))
    }
}

#[async_trait]
impl AgentClient for MastodonClient {
    async fn account_info(&self, account: &AccountRef) -> Result<AccountInfo, AgentError> {
        let (instance, verified, domain) = self.read_account().await?;
        let (display_name, handle, avatar_url) = account_values(&verified, &domain);
        let remote_id = if account.remote_id.is_empty() {
            format!("{domain}/{}", verified.id.trim())
        } else {
            account.remote_id.clone()
        };
        Ok(AccountInfo {
            remote_id,
            display_name,
            handle,
            avatar_url,
            status: AccountStatus::Active,
            formats: Some(formats_from(&instance)),
        })
    }

    async fn discover_accounts(&self) -> Result<Discovered, AgentError> {
        let (instance, verified, domain) = self.read_account().await?;
        Ok(Discovered {
            accounts: vec![discovered_account(&instance, &verified, &domain)],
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
        let assets = files::resolve(variant, request.assets)?;
        let formats = self.effective_formats(request.formats);
        let violations = compose::violations(variant, &assets, formats, self.ctx.shrinker.as_ref());
        if !violations.is_empty() {
            return Err(AgentError::Validation(violations));
        }
        if request.mode == PublishMode::DryRun {
            return Ok(PublishOutcome::Simulated {
                planned: compose::plan(variant, &assets, request.earlier_attempt),
            });
        }
        if progress.cancel_requested() {
            return Err(AgentError::Canceled);
        }
        let parsed = self.parsed().await?;
        let user_hosts = public(&self.ctx.http)?;
        let api = self.api(user_hosts);
        let account_id = account_id(&variant.target.remote_id)?;
        let sent = Sent::new(variant, &parsed.server, &parsed.access_token, &account_id);
        if let Some(earlier) = request.earlier_attempt {
            match lookup::find(&api, &sent, earlier.started_at, request.known_posts).await? {
                Lookup::One(receipt) => return Ok(PublishOutcome::Published(receipt)),
                Lookup::None => {}
                Lookup::CannotTell if earlier.risk_accepted => {}
                Lookup::CannotTell => {
                    return Err(AgentError::OutcomeUnknown {
                        message: "the earlier Mastodon post could not be identified".to_owned(),
                    });
                }
            }
        }
        if progress.cancel_requested() {
            return Err(AgentError::Canceled);
        }
        let asset_refs: Vec<&MediaAsset> = assets.iter().collect();
        let rules = compose::format_for(formats, variant, &asset_refs).map(|format| &format.media);
        let media_ids = self
            .upload_media(
                &api,
                &parsed,
                variant,
                &assets,
                rules,
                request.container_ref,
                progress,
            )
            .await?;
        if progress.cancel_requested() {
            return Err(AgentError::Canceled);
        }
        self.post_status(&api, &parsed, variant, &media_ids, request.idempotency_key)
            .await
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
                message: "this receipt names no Mastodon post".to_owned(),
            })
        }
    }

    async fn reconcile(
        &self,
        request: ReconcileRequest<'_>,
    ) -> Result<ReconcileOutcome, AgentError> {
        let variant = request.variant;
        let parsed = self.parsed().await?;
        let user_hosts = public(&self.ctx.http)?;
        let api = self.api(user_hosts);
        let account_id = account_id(&variant.target.remote_id)?;
        let sent = Sent::new(variant, &parsed.server, &parsed.access_token, &account_id);
        match lookup::find(&api, &sent, request.attempted_at, request.known_posts).await? {
            Lookup::One(receipt) => Ok(ReconcileOutcome::Found(receipt)),
            Lookup::CannotTell => Ok(ReconcileOutcome::Unresolvable),
            Lookup::None => {
                let now = self.shared.clock.now();
                let until =
                    request.unknown_since + chrono::Duration::minutes(crate::UNKNOWN_WAIT_MINUTES);
                if now < until {
                    Ok(ReconcileOutcome::TooEarly { until })
                } else {
                    Ok(ReconcileOutcome::Absent)
                }
            }
        }
    }
}
