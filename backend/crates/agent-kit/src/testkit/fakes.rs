//! In-memory implementations of the traits in an agent context.

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use bytes::Bytes;
use futures::StreamExt;
use postit_core::{
    AccountRef, AccountToken, AgentError, ByteStream, CredentialStore, Credentials,
    DirectRecipient, DirectSendId, EmailLanguage, ImageLimits, ImageShrinker, ImageSource,
    LinkSigner, LinkSignerSource, MediaAsset, MediaAssetId, MediaError, MediaHost, MediaStore,
    OAuthTokens, PreparedImage, ShrinkError, UserId,
};
use url::Url;

/// The size of each piece [`MemoryMediaStore`] streams.
const PIECE: usize = 64 * 1024;

/// A [`MediaStore`] over bytes held in memory.
#[derive(Debug, Default)]
pub struct MemoryMediaStore {
    assets: Mutex<HashMap<MediaAssetId, Bytes>>,
    owners: Mutex<HashMap<MediaAssetId, UserId>>,
}

impl MemoryMediaStore {
    /// An empty store.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// Stores the bytes served for `id`, to any owner.
    pub fn insert(&self, id: MediaAssetId, bytes: Bytes) {
        self.assets.lock().unwrap().insert(id, bytes);
    }

    /// Stores the bytes served for `id`, and refuses an asset whose owner is not `owner`, as
    /// the real store does.
    pub fn insert_owned(&self, owner: UserId, id: MediaAssetId, bytes: Bytes) {
        self.insert(id, bytes);
        self.owners.lock().unwrap().insert(id, owner);
    }
}

#[async_trait]
impl MediaStore for MemoryMediaStore {
    async fn open(&self, asset: &MediaAsset) -> Result<ByteStream, MediaError> {
        if let Some(owner) = self.owners.lock().unwrap().get(&asset.id)
            && *owner != asset.owner_id
        {
            return Err(MediaError::NotFound);
        }
        let bytes = self
            .assets
            .lock()
            .unwrap()
            .get(&asset.id)
            .cloned()
            .ok_or(MediaError::NotFound)?;
        let pieces: Vec<std::io::Result<Bytes>> = (0..bytes.len())
            .step_by(PIECE)
            .map(|start| Ok(bytes.slice(start..bytes.len().min(start + PIECE))))
            .collect();
        Ok(futures::stream::iter(pieces).boxed())
    }
}

/// A [`MediaHost`] that issues `https://media.test/{id}?ttl={secs}` and remembers each issue.
#[derive(Debug, Default)]
pub struct MemoryMediaHost {
    issued: Mutex<Vec<(MediaAssetId, Duration)>>,
}

impl MemoryMediaHost {
    /// A host that has issued nothing.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// Every `(asset, ttl)` pair issued so far, in order.
    #[must_use]
    pub fn issued(&self) -> Vec<(MediaAssetId, Duration)> {
        self.issued.lock().unwrap().clone()
    }
}

impl MediaHost for MemoryMediaHost {
    fn public_url(&self, asset: &MediaAsset, ttl: Duration) -> Result<Url, MediaError> {
        self.issued.lock().unwrap().push((asset.id, ttl));
        Url::parse(&format!(
            "https://media.test/{}?ttl={}",
            asset.id,
            ttl.as_secs()
        ))
        .map_err(|e| MediaError::Io(e.to_string()))
    }
}

/// A [`CredentialStore`] holding one grant's credentials in memory.
#[derive(Debug)]
pub struct MemoryCredentialStore {
    current: Mutex<Option<Credentials>>,
    refreshed: Mutex<Vec<OAuthTokens>>,
    refresh_script: Mutex<VecDeque<OAuthTokens>>,
    refresh_calls: AtomicUsize,
    account_tokens: Mutex<HashMap<String, AccountToken>>,
}

impl MemoryCredentialStore {
    /// A store holding `credentials`.
    #[must_use]
    pub fn new(credentials: Credentials) -> Self {
        Self {
            current: Mutex::new(Some(credentials)),
            refreshed: Mutex::default(),
            refresh_script: Mutex::default(),
            refresh_calls: AtomicUsize::new(0),
            account_tokens: Mutex::default(),
        }
    }

    /// A store with no credentials: reading fails with [`AgentError::Authentication`].
    #[must_use]
    pub fn empty() -> Self {
        Self {
            current: Mutex::default(),
            refreshed: Mutex::default(),
            refresh_script: Mutex::default(),
            refresh_calls: AtomicUsize::new(0),
            account_tokens: Mutex::default(),
        }
    }

    /// Scripts what `refresh` returns, one token set per call, in order. When the script runs
    /// out, `refresh` fails with [`AgentError::Authentication`].
    #[must_use]
    pub fn with_refresh_script(self, tokens: Vec<OAuthTokens>) -> Self {
        *self.refresh_script.lock().unwrap() = tokens.into();
        self
    }

    /// Serves `token` from `account_token` for the account with this remote ID.
    #[must_use]
    pub fn with_account_token(self, remote_id: &str, token: AccountToken) -> Self {
        self.account_tokens
            .lock()
            .unwrap()
            .insert(remote_id.to_owned(), token);
        self
    }

    /// How many times `refresh` was called.
    #[must_use]
    pub fn refresh_calls(&self) -> usize {
        self.refresh_calls.load(Ordering::SeqCst)
    }

    /// Every token set saved through `store_refreshed`, in order.
    #[must_use]
    pub fn refreshed(&self) -> Vec<OAuthTokens> {
        self.refreshed.lock().unwrap().clone()
    }
}

#[async_trait]
impl CredentialStore for MemoryCredentialStore {
    async fn credentials(&self) -> Result<Credentials, AgentError> {
        self.current
            .lock()
            .unwrap()
            .clone()
            .ok_or_else(|| AgentError::Authentication {
                message: "no credentials stored".to_owned(),
                reason: None,
            })
    }

    async fn store_refreshed(&self, tokens: OAuthTokens) -> Result<(), AgentError> {
        self.refreshed.lock().unwrap().push(tokens.clone());
        *self.current.lock().unwrap() = Some(Credentials::OAuth(tokens));
        Ok(())
    }

    /// Returns the next scripted token set without persisting it: unlike the real store, which
    /// saves what it refreshed, `credentials()` keeps returning the old tokens and
    /// [`MemoryCredentialStore::refreshed`] does not list it. A test that needs the new tokens
    /// stored calls `store_refreshed` itself.
    async fn refresh(&self, _stale: &OAuthTokens) -> Result<OAuthTokens, AgentError> {
        self.refresh_calls.fetch_add(1, Ordering::SeqCst);
        self.refresh_script
            .lock()
            .unwrap()
            .pop_front()
            .ok_or_else(|| AgentError::Authentication {
                message: "no refreshed tokens scripted".to_owned(),
                reason: None,
            })
    }

    async fn account_token(
        &self,
        account: &AccountRef,
    ) -> Result<Option<AccountToken>, AgentError> {
        Ok(self
            .account_tokens
            .lock()
            .unwrap()
            .get(&account.remote_id)
            .cloned())
    }
}

/// A [`LinkSigner`] whose links live under `https://links.test/` and carry no signature. The
/// unsubscribe link names the campaign's language in a `lang` query parameter.
#[derive(Debug, Default, Clone, Copy)]
pub struct FakeLinkSigner;

impl LinkSigner for FakeLinkSigner {
    fn unsubscribe_url(&self, recipient: &DirectRecipient, language: EmailLanguage) -> Url {
        let mut url = link(&format!("unsubscribe/{}", recipient.send_id));
        url.query_pairs_mut().append_pair("lang", language.as_str());
        url
    }

    fn click_url(&self, send_id: DirectSendId, destination: &Url) -> Url {
        let mut url = link(&format!("click/{send_id}"));
        url.query_pairs_mut()
            .append_pair("to", destination.as_str());
        url
    }

    fn open_pixel_url(&self, send_id: DirectSendId) -> Url {
        link(&format!("open/{send_id}"))
    }
}

/// A [`LinkSignerSource`] handing out [`FakeLinkSigner`]s; it remembers each owner asked for.
#[derive(Debug, Default)]
pub struct FakeLinkSignerSource {
    owners: Mutex<Vec<UserId>>,
}

impl FakeLinkSignerSource {
    /// A source that has handed out nothing.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// Every owner a signer was asked for, in order.
    #[must_use]
    pub fn owners(&self) -> Vec<UserId> {
        self.owners.lock().unwrap().clone()
    }
}

impl LinkSignerSource for FakeLinkSignerSource {
    fn for_owner(&self, owner: UserId) -> Arc<dyn LinkSigner> {
        self.owners.lock().unwrap().push(owner);
        Arc::new(FakeLinkSigner)
    }
}

fn link(path: &str) -> Url {
    Url::parse(&format!("https://links.test/{path}")).expect("a fixed host and a UUID path")
}

/// An [`ImageShrinker`] for agent tests. By default it returns the source bytes and dimensions
/// through `store`; script a result or an error to exercise shrinking paths.
#[derive(Debug)]
pub struct FakeShrinker {
    max_source_pixels: AtomicU64,
    store: Option<Arc<MemoryMediaStore>>,
    result: Mutex<Option<Result<PreparedImage, ShrinkError>>>,
    calls: Mutex<Vec<ImageLimits>>,
}

impl FakeShrinker {
    /// A shrinker that allows up to 64,000,000 source pixels and has no store.
    #[must_use]
    pub fn new() -> Self {
        Self {
            max_source_pixels: AtomicU64::new(64_000_000),
            store: None,
            result: Mutex::new(None),
            calls: Mutex::new(Vec::new()),
        }
    }

    /// A shrinker that reads stored assets from `store` when no result is scripted.
    #[must_use]
    pub fn for_store(store: Arc<MemoryMediaStore>) -> Self {
        Self {
            store: Some(store),
            ..Self::new()
        }
    }

    /// Sets the largest source image, in pixels, the shrinker accepts.
    pub fn set_max_source_pixels(&self, max: u64) {
        self.max_source_pixels.store(max, Ordering::SeqCst);
    }

    /// Scripts the image every `shrink` call answers with.
    pub fn set_result(&self, result: PreparedImage) {
        *self.result.lock().unwrap() = Some(Ok(result));
    }

    /// Scripts the error every `shrink` call answers with.
    pub fn set_error(&self, error: ShrinkError) {
        *self.result.lock().unwrap() = Some(Err(error));
    }

    /// The limits passed to every `shrink` call so far, in order.
    #[must_use]
    pub fn calls(&self) -> Vec<ImageLimits> {
        self.calls.lock().unwrap().clone()
    }
}

impl Default for FakeShrinker {
    fn default() -> Self {
        Self::new()
    }
}

#[async_trait]
impl ImageShrinker for FakeShrinker {
    fn max_source_pixels(&self) -> u64 {
        self.max_source_pixels.load(Ordering::SeqCst)
    }

    async fn shrink(
        &self,
        source: ImageSource<'_>,
        limits: ImageLimits,
    ) -> Result<PreparedImage, ShrinkError> {
        self.calls.lock().unwrap().push(limits);
        if let Some(result) = self.result.lock().unwrap().clone() {
            return result;
        }
        match source {
            ImageSource::Asset(asset) => {
                let store = self
                    .store
                    .as_ref()
                    .ok_or(ShrinkError::Storage(MediaError::NotFound))?;
                let mut stream = store.open(asset).await.map_err(ShrinkError::Storage)?;
                let mut bytes = Vec::new();
                while let Some(chunk) = stream.next().await {
                    let chunk = chunk
                        .map_err(|err| ShrinkError::Storage(MediaError::Io(err.to_string())))?;
                    bytes.extend_from_slice(&chunk);
                }
                Ok(PreparedImage {
                    bytes: Bytes::from(bytes),
                    mime: asset.mime.clone(),
                    width: asset.width,
                    height: asset.height,
                })
            }
            ImageSource::Bytes(bytes) => Ok(PreparedImage {
                bytes,
                mime: "image/jpeg".to_owned(),
                width: None,
                height: None,
            }),
        }
    }
}
