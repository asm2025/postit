//! The per-grant Bluesky client: the connection half. Publishing, media, and facets arrive
//! with Task 16; account checks and discovery live here.

use std::sync::Arc;

use async_trait::async_trait;
use postit_agent_kit::public;
use postit_core::{
    AccountInfo, AccountRef, AccountStatus, AgentClient, AgentContext, AgentError, Capability,
    Credentials, Discovered, DiscoveredAccount, FormatSpec, MediaAsset, OptionsSchema,
    PublishOutcome, PublishProgress, PublishReceipt, PublishRequest, ReconcileOutcome,
    ReconcileRequest, Variant, Violation,
};
use serde::de::DeserializeOwned;
use url::Url;

use crate::Shared;
use crate::api::{Api, Profile};
use crate::credentials::{self, Parsed};
use crate::session::{self, Session, SessionKey};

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

fn unsupported() -> AgentError {
    AgentError::Unsupported {
        capability: Capability::Commenter,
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

    /// Runs `GET method` with the account's session, refreshing once and signing in once more
    /// when the server refuses the session. The per-key lock covers the whole call, so concurrent
    /// calls share one sign-in and one refresh.
    async fn authed_get_optional<T: DeserializeOwned>(
        &self,
        api: &Api<'_>,
        parsed: &Parsed,
        account_key: &str,
        initial_identifier: &str,
        request: GetSpec<'_>,
    ) -> Result<(Session, Option<T>), AgentError> {
        let key = SessionKey::new(&parsed.server, account_key, &parsed.app_password);
        let mut slot = self.shared.sessions.lock(key).await;
        if slot.is_none() {
            let session = self.sign_in(api, parsed, initial_identifier).await?;
            *slot = Some(session);
        }

        let mut refreshed = false;
        let mut signed_in = false;
        loop {
            let Some(current) = slot.as_ref().cloned() else {
                return Err(authentication_expired());
            };
            if session::access_expired(&current, self.shared.clock.now()) {
                if !refreshed {
                    refreshed = true;
                    match api.refresh_session(&current).await {
                        Ok(new) => *slot = Some(new),
                        Err(err) if crate::api::sign_in_refused(&err) => {
                            if signed_in {
                                return Err(authentication_expired());
                            }
                            signed_in = true;
                            let new = self.sign_in(api, parsed, &current.did).await?;
                            *slot = Some(new);
                        }
                        Err(err) => return Err(err),
                    }
                } else if !signed_in {
                    signed_in = true;
                    let new = self.sign_in(api, parsed, &current.did).await?;
                    *slot = Some(new);
                } else {
                    return Err(authentication_expired());
                }
                continue;
            }

            let result = api
                .get::<T>(
                    &current.host,
                    request.method,
                    Some(&current.access),
                    request.query,
                )
                .await;
            match result {
                Ok(value) => return Ok((current, Some(value))),
                Err(err) if (request.allow_missing)(&err) => return Ok((current, None)),
                Err(err) if authentication_failed(&err) => {
                    if !refreshed {
                        refreshed = true;
                        match api.refresh_session(&current).await {
                            Ok(new) => *slot = Some(new),
                            Err(err) if crate::api::sign_in_refused(&err) => {
                                if signed_in {
                                    return Err(authentication_expired());
                                }
                                signed_in = true;
                                let new = self.sign_in(api, parsed, &current.did).await?;
                                *slot = Some(new);
                            }
                            Err(err) => return Err(err),
                        }
                    } else if !signed_in {
                        signed_in = true;
                        let new = self.sign_in(api, parsed, &current.did).await?;
                        *slot = Some(new);
                    } else {
                        return Err(authentication_expired());
                    }
                }
                Err(err) => return Err(err),
            }
        }
    }
}

#[async_trait]
impl AgentClient for BlueskyClient {
    async fn account_info(&self, account: &AccountRef) -> Result<AccountInfo, AgentError> {
        let parsed = self.parsed().await?;
        let user_hosts = self.user_hosts()?;
        let api = self.api(user_hosts);
        let account_key = if account.remote_id.is_empty() {
            parsed.handle.as_str()
        } else {
            account.remote_id.as_str()
        };
        let (_session, profile) = self
            .authed_get_optional::<Profile>(
                &api,
                &parsed,
                account_key,
                account_key,
                GetSpec {
                    method: "app.bsky.actor.getProfile",
                    query: &[("actor", account_key)],
                    allow_missing: crate::api::profile_missing,
                },
            )
            .await?;
        let (display_name, handle, avatar_url) = profile_values(profile.as_ref(), &parsed.handle);
        Ok(AccountInfo {
            remote_id: account.remote_id.clone(),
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
        _variant: &Variant,
        _media: &[MediaAsset],
        _formats: &[FormatSpec],
    ) -> Result<Vec<Violation>, AgentError> {
        Ok(Vec::new())
    }

    async fn publish(
        &self,
        _request: PublishRequest<'_>,
        _progress: &dyn PublishProgress,
    ) -> Result<PublishOutcome, AgentError> {
        Err(unsupported())
    }

    async fn status(
        &self,
        _account: &AccountRef,
        receipt: &PublishReceipt,
    ) -> Result<PublishOutcome, AgentError> {
        Ok(PublishOutcome::Published(receipt.clone()))
    }

    async fn reconcile(
        &self,
        _request: ReconcileRequest<'_>,
    ) -> Result<ReconcileOutcome, AgentError> {
        Err(unsupported())
    }
}
