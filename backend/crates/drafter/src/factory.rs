//! Builds a provider from a stored row: the seam between `DrafterService` and the protocols, so
//! tests can swap in a scripted provider.

use std::sync::Arc;

use async_trait::async_trait;
use postit_http::{PublicClient, REDACTED};
use secrecy::{ExposeSecret as _, SecretString};
use tokio::time::Instant;
use url::Url;

use crate::anthropic::Anthropic;
use crate::config::{Protocol, ProviderConfig, ProviderSecret, normalize_base};
use crate::error::{DrafterError, LlmError};
use crate::openai::OpenAiCompatible;
use crate::presets::Preset;
use crate::provider::{ChatRequest, ChatResponse, LlmProvider, RemoteModel};

/// Turns a provider's config and opened secret into something that can be called.
pub trait ProviderFactory: Send + Sync {
    /// Builds the provider. The secret is moved in and lives only inside the provider.
    ///
    /// # Errors
    /// [`DrafterError::Validation`] when the config names no protocol or no base URL.
    fn build(
        &self,
        config: &ProviderConfig,
        secret: ProviderSecret,
        preset: Option<&'static Preset>,
    ) -> Result<Arc<dyn LlmProvider>, DrafterError>;
}

/// The real factory: both protocols over one public client.
#[derive(Debug, Clone)]
pub struct HttpProviderFactory {
    client: PublicClient,
}

impl HttpProviderFactory {
    /// A factory sending through `client`, whose address policy follows
    /// `ai.allow_private_endpoints`.
    #[must_use]
    pub fn new(client: PublicClient) -> Self {
        Self { client }
    }
}

/// The base URL: the config's, else the preset's.
fn base_url(
    config: &ProviderConfig,
    preset: Option<&'static Preset>,
    protocol: Protocol,
) -> Result<Url, DrafterError> {
    let url = match (&config.options.base_url, preset) {
        (Some(url), _) => url.clone(),
        (None, Some(p)) => Url::parse(p.base_url).map_err(|_| missing_base())?,
        (None, None) => return Err(missing_base()),
    };
    Ok(normalize_base(protocol, url))
}

fn missing_base() -> DrafterError {
    DrafterError::Validation(vec![
        postit_core::Violation::agent_rule(postit_core::Message::new_static(
            "ai.base_url_required",
            "The provider needs a base address.",
        ))
        .at("options.baseURL"),
    ])
}

impl ProviderFactory for HttpProviderFactory {
    fn build(
        &self,
        config: &ProviderConfig,
        secret: ProviderSecret,
        preset: Option<&'static Preset>,
    ) -> Result<Arc<dyn LlmProvider>, DrafterError> {
        let protocol = config
            .protocol()
            .or_else(|v| preset.map(|p| p.protocol).ok_or(v))
            .map_err(|v| DrafterError::Validation(vec![v]))?;
        let base = base_url(config, preset, protocol)?;
        Ok(match protocol {
            Protocol::OpenAiCompatible => Arc::new(OpenAiCompatible::new(
                self.client.clone(),
                base,
                secret,
                config,
                preset,
            )),
            Protocol::Anthropic => Arc::new(Anthropic::new(self.client.clone(), base, secret)),
        })
    }
}

/// The shortest secret value cut from a message: a shorter one (a header such as
/// `X-Version: 1`) is no secret, and cutting it would garble the message.
const SCRUB_MIN_CHARS: usize = 4;

/// The values [`scrubbed`] cuts from a provider's failure messages: the API key, each header
/// value, and each query value of `secret`, whatever names they are sent under.
pub(crate) fn secret_values(secret: &ProviderSecret) -> Vec<SecretString> {
    secret
        .api_key
        .iter()
        .chain(secret.headers.values())
        .chain(secret.query.values())
        // The message is one line with single spaces (see `LlmError::provider_message`).
        .map(|value| {
            value
                .expose_secret()
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ")
        })
        .filter(|value| value.chars().count() >= SCRUB_MIN_CHARS)
        .map(SecretString::from)
        .collect()
}

/// `inner`, with every failure message cut of `values` (see [`secret_values`]). A provider
/// that quotes the request back could otherwise return a sealed value the pattern-based
/// redaction does not recognize, such as a header whose name looks harmless.
pub(crate) fn scrubbed(
    inner: Arc<dyn LlmProvider>,
    values: Vec<SecretString>,
) -> Arc<dyn LlmProvider> {
    Arc::new(Scrubbed { inner, values })
}

struct Scrubbed {
    inner: Arc<dyn LlmProvider>,
    values: Vec<SecretString>,
}

impl Scrubbed {
    fn scrub(&self, mut error: LlmError) -> LlmError {
        error.provider_message = error.provider_message.map(|message| {
            self.values.iter().fold(message, |message, value| {
                cut_secret(&message, value.expose_secret())
            })
        });
        error
    }
}

/// `message` with every `value` in it replaced by [`REDACTED`], in each form a provider may
/// quote it in (see [`forms`]), and, when the message was cut (it ends in an ellipsis) inside
/// one of them, the start of it before the cut too.
fn cut_secret(message: &str, value: &str) -> String {
    let forms = forms(value);
    let mut out = forms.iter().fold(message.to_owned(), |out, form| {
        out.replace(form.as_str(), REDACTED)
    });
    if let Some(body) = out.strip_suffix('…') {
        let cut = forms.iter().find_map(|form| {
            let ends: Vec<usize> = form
                .char_indices()
                .map(|(i, c)| i + c.len_utf8())
                .skip(SCRUB_MIN_CHARS - 1)
                .collect();
            ends.into_iter()
                .rev()
                .find(|&end| body.ends_with(&form[..end]))
        });
        if let Some(end) = cut {
            out = format!("{}{REDACTED}…", &body[..body.len() - end]);
        }
    }
    out
}

/// `value` as written, as a JSON string writes it (with `/` also as `\/`), and
/// percent-encoded (upper and lower case hex, a space as `%20` or, in a form value, `+`).
/// Longest first, so a longer form is cut before a shorter one it holds.
fn forms(value: &str) -> Vec<String> {
    let json = serde_json::to_string(value).unwrap_or_default();
    let json = json
        .strip_prefix('"')
        .and_then(|j| j.strip_suffix('"'))
        .unwrap_or(value)
        .to_owned();
    let form: String = url::form_urlencoded::byte_serialize(value.as_bytes()).collect();
    let percent = form.replace('+', "%20");
    let lower = |encoded: &str| {
        let mut out = String::with_capacity(encoded.len());
        let mut hex = 0;
        for c in encoded.chars() {
            if c == '%' {
                hex = 2;
                out.push(c);
            } else if hex > 0 {
                hex -= 1;
                out.push(c.to_ascii_lowercase());
            } else {
                out.push(c);
            }
        }
        out
    };
    let mut forms = vec![
        value.to_owned(),
        json.replace('/', "\\/"),
        json,
        lower(&percent),
        lower(&form),
        percent,
        form,
    ];
    forms.sort_by(|a, b| b.len().cmp(&a.len()).then_with(|| a.cmp(b)));
    forms.dedup();
    forms
}

#[async_trait]
impl LlmProvider for Scrubbed {
    async fn chat(&self, request: &ChatRequest) -> Result<ChatResponse, LlmError> {
        self.inner.chat(request).await.map_err(|e| self.scrub(e))
    }

    async fn models(&self, deadline: Instant) -> Result<Vec<RemoteModel>, LlmError> {
        self.inner.models(deadline).await.map_err(|e| self.scrub(e))
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use std::collections::BTreeMap;

    use super::*;
    use crate::error::FailureReason;

    /// Fails every call with `message` as the provider's own words.
    struct Quoting(String);

    #[async_trait]
    impl LlmProvider for Quoting {
        async fn chat(&self, _: &ChatRequest) -> Result<ChatResponse, LlmError> {
            Err(self.error())
        }

        async fn models(&self, _: Instant) -> Result<Vec<RemoteModel>, LlmError> {
            Err(self.error())
        }
    }

    impl Quoting {
        fn error(&self) -> LlmError {
            LlmError {
                reason: FailureReason::KeyRejected,
                retry_after: None,
                provider_message: Some(self.0.clone()),
            }
        }
    }

    fn secret() -> ProviderSecret {
        ProviderSecret {
            api_key: Some(SecretString::from("sk-key-0001")),
            headers: BTreeMap::from([
                ("X-Org".to_owned(), SecretString::from("org-plain-42")),
                ("X-Version".to_owned(), SecretString::from("1")),
            ]),
            query: BTreeMap::from([("code".to_owned(), SecretString::from("q-value-9"))]),
        }
    }

    #[test]
    fn a_secret_is_cut_in_its_encoded_forms_too() {
        let value = r#"sk/a+b "c" d\e"#;
        let cases = [
            // As a JSON string writes it, with and without `/` escaped.
            r#"key: sk/a+b \"c\" d\\e!"#,
            r#"key: sk\/a+b \"c\" d\\e!"#,
            // Percent-encoded, as in a quoted URL, upper and lower case, and as a form value.
            "key: sk%2Fa%2Bb%20%22c%22%20d%5Ce!",
            "key: sk%2fa%2bb%20%22c%22%20d%5ce!",
            "key: sk%2Fa%2Bb+%22c%22+d%5Ce!",
        ];
        for message in cases {
            assert_eq!(cut_secret(message, value), "key: [redacted]!", "{message}");
        }
        // Cut inside an encoded form.
        assert_eq!(
            cut_secret("key: sk%2Fa%2Bb%20%2…", value),
            "key: [redacted]…"
        );
    }

    #[tokio::test]
    async fn a_failure_message_never_quotes_the_providers_own_secrets() {
        let quoted = "key sk-key-0001, org org-plain-42 v1, query q-value-9, done".to_owned();
        let provider = scrubbed(Arc::new(Quoting(quoted)), secret_values(&secret()));
        let message = provider
            .models(Instant::now())
            .await
            .unwrap_err()
            .provider_message
            .unwrap_or_default();
        assert_eq!(
            message,
            "key [redacted], org [redacted] v1, query [redacted], done"
        );
    }

    #[tokio::test]
    async fn a_message_cut_inside_a_secret_keeps_none_of_it() {
        let provider = scrubbed(
            Arc::new(Quoting("the header was org-plai…".to_owned())),
            secret_values(&secret()),
        );
        let message = provider
            .models(Instant::now())
            .await
            .unwrap_err()
            .provider_message
            .unwrap_or_default();
        assert_eq!(message, "the header was [redacted]…");
    }
}
