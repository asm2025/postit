//! The Discord webhook client: every call, and all error mapping.
//!
//! The webhook token sits in the URL path of every call. It is exposed only to build that
//! URL, and the request goes out only through [`send_with_retry`] with [`Sensitivity::Opaque`],
//! so no span, log, or error shows the URL.

use std::sync::Arc;
use std::time::Duration;

use postit_agent_kit::{ErrorHook, Phase, classify};
use postit_core::{AgentError, Clock};
use postit_http::{
    HttpError, Idempotency, Jitter, RateLimitHeaders, RetryPolicy, RetryRequest, Sensitivity,
    send_with_retry,
};
use reqwest::Method;
use reqwest::multipart::Form;
use secrecy::ExposeSecret;
use serde::Deserialize;
use serde::de::DeserializeOwned;
use serde_json::Value;
use url::Url;

use crate::DiscordConfig;
use crate::credentials::Webhook;

/// A Discord webhook as `GET /webhooks/{id}/{token}` describes it.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub(crate) struct WebhookInfo {
    /// The webhook's type: 1 is an incoming webhook, the only kind accepted.
    #[serde(rename = "type")]
    pub(crate) kind: u8,
    /// The webhook's name, which postit shows as the account name.
    #[serde(default)]
    pub(crate) name: Option<String>,
    /// The channel the webhook posts to.
    pub(crate) channel_id: String,
    /// The guild the channel belongs to, when it is a guild channel.
    #[serde(default)]
    pub(crate) guild_id: Option<String>,
}

/// Whether a call reads or sends.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Call {
    /// Safe to repeat: retried inside the call.
    Read,
    /// Posts something: one attempt, because the engine owns delivery retries.
    Send,
}

/// A message Discord returned for a post.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub(crate) struct Message {
    /// The message's snowflake ID.
    pub(crate) id: String,
    /// The channel it landed in.
    #[serde(default)]
    pub(crate) channel_id: String,
}

/// A request body.
pub(crate) enum Body {
    /// A JSON object.
    Json(Value),
    /// A multipart form, with the time the whole upload may take.
    Form(Form, Duration),
}

#[derive(Deserialize)]
struct DiscordError {
    #[serde(default)]
    code: Option<u64>,
    #[serde(default)]
    message: Option<String>,
    #[serde(default)]
    retry_after: Option<f64>,
}

fn error_body(excerpt: Option<&str>) -> Option<DiscordError> {
    serde_json::from_str(excerpt?).ok()
}

/// Discord's message, safe to store: secrets redacted, blank turned into a generic text.
fn redacted_message(message: Option<String>, fallback: &str) -> String {
    message
        .map(|text| postit_http::redact_secrets(text.trim()))
        .filter(|text| !text.is_empty())
        .unwrap_or_else(|| fallback.to_owned())
}

/// The one error hook every call uses, from the HTTP status and Discord's error code.
pub(crate) fn hook(status: u16, excerpt: Option<&str>) -> Option<AgentError> {
    let body = error_body(excerpt);
    let code = body.as_ref().and_then(|b| b.code);
    let message = body.as_ref().and_then(|b| b.message.clone());
    let retry_after = body.as_ref().and_then(|b| b.retry_after);
    if status == 429 {
        // No body wait: the default mapping reads the `Retry-After` header.
        return retry_after
            .and_then(|secs| Duration::try_from_secs_f64(secs).ok())
            .map(|wait| AgentError::RateLimited {
                retry_after: Some(wait),
            });
    }
    if status == 401 || status == 404 || matches!(code, Some(10015 | 50027)) {
        return Some(AgentError::Authentication {
            message: "the webhook URL was revoked or is wrong".to_owned(),
        });
    }
    if status == 413 || matches!(code, Some(40005 | 50045)) {
        return Some(AgentError::Remote {
            status: Some(status),
            code: code.map(|c| c.to_string()),
            message: "a file is too large for this server".to_owned(),
        });
    }
    if code == Some(220_001) {
        return Some(AgentError::Remote {
            status: Some(status),
            code: Some("220001".to_owned()),
            message: "this webhook belongs to a forum channel, which postit cannot post to"
                .to_owned(),
        });
    }
    if matches!(code, Some(200_000 | 240_000)) {
        return Some(AgentError::Remote {
            status: Some(status),
            code: code.map(|c| c.to_string()),
            message: "the server's rules blocked this post".to_owned(),
        });
    }
    if status == 400 || status == 403 {
        return Some(AgentError::Remote {
            status: Some(status),
            code: code.map(|c| c.to_string()),
            message: redacted_message(message, "the request was refused"),
        });
    }
    None
}

/// The webhook API for one pasted webhook.
pub(crate) struct Api<'a> {
    http: &'a reqwest::Client,
    config: &'a DiscordConfig,
    webhook: &'a Webhook,
    clock: Arc<dyn Clock>,
    user_agent: String,
}

impl<'a> Api<'a> {
    pub(crate) fn new(
        http: &'a reqwest::Client,
        config: &'a DiscordConfig,
        webhook: &'a Webhook,
        clock: Arc<dyn Clock>,
    ) -> Self {
        let user_agent = format!(
            "DiscordBot ({}, {})",
            config.public_url.as_str(),
            env!("CARGO_PKG_VERSION")
        );
        Self {
            http,
            config,
            webhook,
            clock,
            user_agent,
        }
    }

    /// The webhook's address, built from the configured API base and the parsed ID and token.
    fn url(&self, query: Option<&str>) -> Result<Url, HttpError> {
        let mut url = self
            .config
            .api_base
            .as_str()
            .trim_end_matches('/')
            .to_owned();
        url.push_str("/webhooks/");
        url.push_str(&self.webhook.id);
        url.push('/');
        url.push_str(self.webhook.token.expose_secret());
        if let Some(query) = query {
            url.push('?');
            url.push_str(query);
        }
        Url::parse(&url).map_err(|_| HttpError::Permanent("invalid Discord API address".to_owned()))
    }

    /// The only caller of `send_with_retry`, for every method the webhook supports.
    async fn request<T: DeserializeOwned>(
        &self,
        method: Method,
        call: Call,
        body: Option<Body>,
    ) -> Result<T, AgentError> {
        let (policy, idempotency, headers) = match call {
            Call::Read => (
                RetryPolicy {
                    max_attempts: 3,
                    base_delay: Duration::from_millis(250),
                    max_delay: Duration::from_secs(2),
                    max_retry_after: Duration::ZERO,
                    budget: Duration::from_secs(10),
                },
                Idempotency::Idempotent,
                RateLimitHeaders::default(),
            ),
            Call::Send => (
                RetryPolicy {
                    max_attempts: 1,
                    max_retry_after: Duration::ZERO,
                    ..RetryPolicy::default()
                },
                Idempotency::NonIdempotent,
                RateLimitHeaders(Vec::new()),
            ),
        };
        let mut json = None;
        let mut form = None;
        let mut timeout = None;
        match body {
            Some(Body::Json(value)) => json = Some(value),
            Some(Body::Form(part, limit)) => {
                form = Some(part);
                timeout = Some(limit);
            }
            None => {}
        }
        let query = (method == Method::POST).then_some("wait=true");
        let make = || {
            let builder = self
                .http
                .request(method.clone(), self.url(query)?)
                .header(reqwest::header::USER_AGENT, &self.user_agent);
            let builder = match (&json, form.take()) {
                (Some(value), _) => builder.json(value),
                (None, Some(form)) => builder.multipart(form),
                (None, None) => builder,
            };
            let builder = match timeout {
                Some(timeout) => builder.timeout(timeout),
                None => builder,
            };
            builder
                .build()
                .map_err(|_| HttpError::Permanent("the request could not be built".to_owned()))
        };
        let clock = Arc::clone(&self.clock);
        let result = send_with_retry(
            RetryRequest {
                client: self.http.into(),
                policy: &policy,
                idempotency,
                headers: &headers,
                now: Arc::new(move || clock.now()),
                limiter: None,
                sensitivity: Sensitivity::Opaque,
            },
            &mut Jitter::from_entropy(),
            make,
        )
        .await;
        let response = result.map_err(Self::fail)?;
        response.json::<T>().await.map_err(|_| match call {
            Call::Read => AgentError::Remote {
                status: None,
                code: None,
                message: "the Discord answer could not be read".to_owned(),
            },
            Call::Send => AgentError::OutcomeUnknown {
                message: "the Discord answer could not be read".to_owned(),
            },
        })
    }

    fn fail(err: HttpError) -> AgentError {
        let hook: &ErrorHook = &hook;
        classify(err, Phase::BeforeSend, Some(hook))
    }

    /// Reads the webhook and what it posts to. Nothing is posted.
    pub(crate) async fn get_webhook(&self) -> Result<WebhookInfo, AgentError> {
        self.request(Method::GET, Call::Read, None).await
    }

    /// Posts `payload` to the webhook, with `files` streamed in order when there are any.
    pub(crate) async fn execute(
        &self,
        payload: Value,
        files: Vec<reqwest::multipart::Part>,
    ) -> Result<Message, AgentError> {
        let body = if files.is_empty() {
            Body::Json(payload)
        } else {
            let mut form = Form::new().text("payload_json", payload.to_string());
            for (i, part) in files.into_iter().enumerate() {
                form = form.part(format!("files[{i}]"), part);
            }
            Body::Form(form, self.config.upload_timeout)
        };
        self.request(Method::POST, Call::Send, Some(body)).await
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::panic)]
mod tests {
    use postit_core::RetryClass;

    use super::*;

    fn mapped(status: u16, body: &str) -> AgentError {
        hook(status, Some(body)).unwrap_or_else(|| panic!("no mapping for {status} {body}"))
    }

    fn json_body(code: u64, message: &str) -> String {
        serde_json::json!({"code": code, "message": message}).to_string()
    }

    #[test]
    fn error_table() {
        assert!(matches!(
            mapped(401, &json_body(0, "401: Unauthorized")),
            AgentError::Authentication { .. }
        ));
        assert!(matches!(
            mapped(404, "not json"),
            AgentError::Authentication { .. }
        ));
        assert!(matches!(
            mapped(400, &json_body(10_015, "Unknown Webhook")),
            AgentError::Authentication { .. }
        ));
        assert!(matches!(
            mapped(403, &json_body(50_027, "Invalid Webhook Token")),
            AgentError::Authentication { .. }
        ));

        for (status, body) in [
            (413, String::new()),
            (400, json_body(40_005, "Request entity too large")),
            (400, json_body(50_045, "File too large")),
        ] {
            let err = mapped(status, &body);
            assert_eq!(err.retry_class(), RetryClass::Permanent, "{body}");
            assert!(
                matches!(&err, AgentError::Remote { message, .. } if message == "a file is too large for this server"),
                "{body}: {err:?}"
            );
        }
        let forum = mapped(
            400,
            &json_body(220_001, "Cannot execute action on a forum channel"),
        );
        assert_eq!(forum.retry_class(), RetryClass::Permanent);
        assert!(
            matches!(forum, AgentError::Remote { message, .. } if message == "this webhook belongs to a forum channel, which postit cannot post to")
        );

        for code in [200_000, 240_000] {
            let blocked = mapped(400, &json_body(code, "Blocked by server rules"));
            assert_eq!(blocked.retry_class(), RetryClass::Permanent);
            assert!(
                matches!(blocked, AgentError::Remote { message, .. } if message == "the server's rules blocked this post")
            );
        }

        let bad_request = mapped(400, &json_body(50_035, "Invalid Form Body"));
        assert_eq!(
            bad_request,
            AgentError::Remote {
                status: Some(400),
                code: Some("50035".to_owned()),
                message: "Invalid Form Body".to_owned(),
            }
        );
        assert_eq!(bad_request.retry_class(), RetryClass::Permanent);

        let forbidden = mapped(403, &json_body(50_001, "Missing Access"));
        assert_eq!(forbidden.retry_class(), RetryClass::Permanent);
        assert!(matches!(
            forbidden,
            AgentError::Remote {
                status: Some(403),
                ..
            }
        ));

        assert!(hook(500, Some("oops")).is_none());
        assert!(hook(502, None).is_none());
    }

    #[test]
    fn rate_limit_reads_the_body_or_the_header() {
        let body =
            serde_json::json!({"message": "You are being rate limited.", "retry_after": 1.5});
        assert_eq!(
            mapped(429, &body.to_string()),
            AgentError::RateLimited {
                retry_after: Some(Duration::from_millis(1_500))
            }
        );
        assert!(hook(429, Some("busy")).is_none());
        assert!(hook(429, None).is_none());

        let header_only = HttpError::Status {
            status: 429,
            retry_after: Some(Duration::from_secs(2)),
            body_excerpt: Some("busy".to_owned()),
        };
        let hook: &ErrorHook = &hook;
        assert_eq!(
            classify(header_only, Phase::BeforeSend, Some(hook)),
            AgentError::RateLimited {
                retry_after: Some(Duration::from_secs(2))
            }
        );
    }

    #[test]
    fn read_server_error_stays_retryable() {
        let status = HttpError::Status {
            status: 502,
            retry_after: None,
            body_excerpt: Some("bad gateway".to_owned()),
        };
        let hook: &ErrorHook = &hook;
        let err = classify(status, Phase::BeforeSend, Some(hook));
        assert_eq!(err.retry_class(), RetryClass::Retryable);
        assert!(matches!(
            err,
            AgentError::Remote {
                status: Some(502),
                ..
            }
        ));
    }

    #[test]
    fn redacts_the_platform_message() {
        let err = mapped(
            400,
            &json_body(0, "bad https://discord.com/api/webhooks/1/secret-token"),
        );
        if let AgentError::Remote { message, .. } = err {
            assert!(!message.contains("secret-token"), "{message}");
        } else {
            panic!("expected Remote");
        }
    }
}
