//! The Slack incoming webhook client: every call, and all error mapping.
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
use secrecy::ExposeSecret;
use serde_json::{Value, json};
use url::Url;

use crate::SlackConfig;
use crate::credentials::Webhook;

/// Slack's codes meaning the webhook is dead.
const DEAD_CODES: &[&str] = &[
    "no_service",
    "no_active_hooks",
    "invalid_token",
    "no_service_id",
    "no_team",
    "team_disabled",
];
/// Slack's codes meaning the channel is gone or archived.
const CHANNEL_CODES: &[&str] = &["channel_not_found", "channel_is_archived"];
/// Slack's codes meaning the workspace does not let this webhook post here.
const ACTION_CODES: &[&str] = &[
    "action_prohibited",
    "posting_to_general_channel_denied",
    "posting_to_channel_denied",
];

/// Whether a call may repeat or is a single send.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Call {
    /// The `{}` check and reads: may repeat.
    Read,
    /// Posts a message: one attempt, because the engine owns delivery retries.
    Send,
}

/// The status and body of a response, including a non-success status Slack returned.
#[derive(Debug, Clone)]
pub(crate) struct RawResponse {
    /// HTTP status.
    pub(crate) status: u16,
    /// Response body text (or the redacted excerpt the HTTP layer kept).
    pub(crate) body: String,
    /// The `Retry-After` value, when the response carried one.
    pub(crate) retry_after: Option<Duration>,
}

fn redacted_code(body: &str) -> String {
    let text = postit_http::redact_secrets(body);
    if text.trim().is_empty() {
        "the request was refused".to_owned()
    } else {
        text
    }
}

/// The one error hook every call uses, on Slack's trimmed body code and the HTTP status.
pub(crate) fn hook(status: u16, excerpt: Option<&str>) -> Option<AgentError> {
    let body = excerpt.unwrap_or("").trim();
    if status == 429 {
        // The default mapping reads the `Retry-After` header.
        return None;
    }
    if DEAD_CODES.contains(&body) {
        return Some(AgentError::Authentication {
            message: "the webhook URL was revoked or is wrong".to_owned(),
            reason: None,
        });
    }
    if CHANNEL_CODES.contains(&body) {
        return Some(AgentError::AccountUnreachable {
            message: "the webhook's channel is gone or archived".to_owned(),
            reason: None,
        });
    }
    if ACTION_CODES.contains(&body) {
        return Some(AgentError::Remote {
            status: Some(status),
            code: Some(body.to_owned()),
            message: "the workspace does not let this webhook post here".to_owned(),
        });
    }
    if status == 404 {
        return Some(AgentError::Authentication {
            message: "the webhook URL was revoked or is wrong".to_owned(),
            reason: None,
        });
    }
    if (400..500).contains(&status) {
        return Some(AgentError::Remote {
            status: Some(status),
            code: None,
            message: redacted_code(body),
        });
    }
    None
}

/// What a Slack send did with its status and body.
fn send_result(raw: &RawResponse) -> Result<(), AgentError> {
    if raw.status == 200 {
        if raw.body.trim() == "ok" {
            return Ok(());
        }
        return Err(AgentError::OutcomeUnknown {
            message: "Slack did not answer ok".to_owned(),
        });
    }
    if raw.status >= 500 {
        return Err(AgentError::OutcomeUnknown {
            message: "Slack did not confirm the post".to_owned(),
        });
    }
    Err(fail_status(raw))
}

/// What the `{}` check did with its status and body.
fn check_result(raw: &RawResponse) -> Result<(), AgentError> {
    let body = raw.body.trim();
    if body == "no_text" || body == "invalid_payload" {
        return Ok(());
    }
    if raw.status == 200 {
        return Err(AgentError::Remote {
            status: Some(200),
            code: None,
            message: "the webhook accepted an empty message".to_owned(),
        });
    }
    Err(fail_status(raw))
}

fn fail_status(raw: &RawResponse) -> AgentError {
    let err = HttpError::Status {
        status: raw.status,
        retry_after: raw.retry_after,
        body_excerpt: (!raw.body.is_empty()).then(|| raw.body.clone()),
    };
    let hook: &ErrorHook = &hook;
    classify(err, Phase::BeforeSend, Some(hook))
}

/// The webhook API for one pasted Slack webhook.
pub(crate) struct Api<'a> {
    http: &'a reqwest::Client,
    config: &'a SlackConfig,
    webhook: &'a Webhook,
    clock: Arc<dyn Clock>,
}

impl<'a> Api<'a> {
    pub(crate) fn new(
        http: &'a reqwest::Client,
        config: &'a SlackConfig,
        webhook: &'a Webhook,
        clock: Arc<dyn Clock>,
    ) -> Self {
        Self {
            http,
            config,
            webhook,
            clock,
        }
    }

    /// The webhook's address, built from the configured base and the parsed parts.
    fn url(&self) -> Result<Url, AgentError> {
        let mut url = self
            .config
            .api_base
            .as_str()
            .trim_end_matches('/')
            .to_owned();
        url.push('/');
        url.push_str(&self.webhook.workspace);
        url.push('/');
        url.push_str(&self.webhook.hook);
        url.push('/');
        url.push_str(self.webhook.token.expose_secret());
        Url::parse(&url).map_err(|_| {
            AgentError::Validation(vec![postit_core::Violation::agent_rule(
                postit_agent_kit::message(
                    &crate::descriptor::platform_id(),
                    "invalid_base",
                    "The configured Slack API address is not a valid URL.",
                ),
            )])
        })
    }

    /// The only caller of `send_with_retry` for both the check and a send.
    async fn request_raw(&self, call: Call, body: &Value) -> Result<RawResponse, AgentError> {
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
        let url = self.url()?;
        let make = || {
            self.http
                .post(url.clone())
                .json(body)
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
        match result {
            Ok(response) => {
                let status = response.status().as_u16();
                let body = response.text().await.map_err(|_| match call {
                    Call::Read => AgentError::Transport {
                        message: "the Slack answer could not be read".to_owned(),
                    },
                    Call::Send => AgentError::OutcomeUnknown {
                        message: "the Slack answer could not be read".to_owned(),
                    },
                })?;
                Ok(RawResponse {
                    status,
                    body,
                    retry_after: None,
                })
            }
            Err(HttpError::Status {
                status,
                retry_after,
                body_excerpt,
            }) => Ok(RawResponse {
                status,
                body: body_excerpt.unwrap_or_default(),
                retry_after,
            }),
            Err(err) => Err(Self::fail(err)),
        }
    }

    fn fail(err: HttpError) -> AgentError {
        let hook: &ErrorHook = &hook;
        classify(err, Phase::BeforeSend, Some(hook))
    }

    /// Checks the webhook without posting: sends `{}`, which a live webhook refuses with
    /// `no_text` or `invalid_payload`.
    pub(crate) async fn check(&self) -> Result<(), AgentError> {
        let raw = self.request_raw(Call::Read, &json!({})).await?;
        check_result(&raw)
    }

    /// Posts `payload` to the webhook. Success is `200` with the body `ok`.
    pub(crate) async fn send(&self, payload: &Value) -> Result<(), AgentError> {
        let raw = self.request_raw(Call::Send, payload).await?;
        send_result(&raw)
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::panic)]
mod tests {
    use postit_core::RetryClass;

    use super::*;

    fn raw(status: u16, body: &str) -> RawResponse {
        RawResponse {
            status,
            body: body.to_owned(),
            retry_after: None,
        }
    }

    fn send(status: u16, body: &str) -> AgentError {
        send_result(&raw(status, body))
            .err()
            .unwrap_or_else(|| panic!("{status} {body} was accepted"))
    }

    #[test]
    fn error_table_for_a_send() {
        assert!(send_result(&raw(200, " ok\n")).is_ok());

        for code in [
            "no_service",
            "no_active_hooks",
            "invalid_token",
            "no_service_id",
            "no_team",
            "team_disabled",
        ] {
            let err = send(404, &format!("  {code}\n"));
            assert!(
                matches!(err, AgentError::Authentication { .. }),
                "{code}: {err:?}"
            );
        }
        assert!(matches!(send(404, ""), AgentError::Authentication { .. }));

        for code in ["channel_not_found", "channel_is_archived"] {
            let err = send(404, &format!(" {code} "));
            assert!(
                matches!(err, AgentError::AccountUnreachable { .. }),
                "{code}: {err:?}"
            );
        }
        for code in [
            "action_prohibited",
            "posting_to_general_channel_denied",
            "posting_to_channel_denied",
        ] {
            let err = send(403, &format!("{code}\n"));
            assert_eq!(err.retry_class(), RetryClass::Permanent, "{code}");
            assert!(
                matches!(&err, AgentError::Remote { message, .. } if message == "the workspace does not let this webhook post here"),
                "{code}: {err:?}"
            );
        }

        let limited = send_result(&RawResponse {
            status: 429,
            body: String::new(),
            retry_after: Some(Duration::from_secs(7)),
        })
        .unwrap_err();
        assert_eq!(
            limited,
            AgentError::RateLimited {
                retry_after: Some(Duration::from_secs(7))
            }
        );

        let other = send(400, " invalid_payload\n");
        assert_eq!(other.retry_class(), RetryClass::Permanent);
        assert!(
            matches!(&other, AgentError::Remote { status: Some(400), code: None, message } if message == "invalid_payload"),
            "{other:?}"
        );

        for (status, body) in [(500, "oops"), (502, ""), (200, "not ok"), (200, "")] {
            let err = send(status, body);
            assert!(
                matches!(err, AgentError::OutcomeUnknown { .. }),
                "{status} {body}: {err:?}"
            );
            assert_eq!(err.retry_class(), RetryClass::Ambiguous, "{status}");
        }
    }

    #[test]
    fn check_results() {
        for body in ["no_text", " invalid_payload\n", "  no_text  "] {
            assert!(check_result(&raw(400, body)).is_ok(), "{body}");
        }
        let ok = check_result(&raw(200, "ok")).unwrap_err();
        assert!(
            matches!(
                ok,
                AgentError::Remote {
                    status: Some(200),
                    ..
                }
            ),
            "{ok:?}"
        );
        let dead = check_result(&raw(404, "no_service")).unwrap_err();
        assert!(
            matches!(dead, AgentError::Authentication { .. }),
            "{dead:?}"
        );
        let archived = check_result(&raw(404, "channel_is_archived")).unwrap_err();
        assert!(
            matches!(archived, AgentError::AccountUnreachable { .. }),
            "{archived:?}"
        );
        let limited = check_result(&RawResponse {
            status: 429,
            body: String::new(),
            retry_after: Some(Duration::from_secs(3)),
        })
        .unwrap_err();
        assert_eq!(
            limited,
            AgentError::RateLimited {
                retry_after: Some(Duration::from_secs(3))
            }
        );
    }

    #[test]
    fn read_server_error_stays_retryable() {
        let err = check_result(&raw(500, "oops")).unwrap_err();
        assert_eq!(err.retry_class(), RetryClass::Retryable);
    }

    #[test]
    fn other_4xx_code_is_redacted() {
        let secret = "https://hooks.slack.com/services/T1/B2/secret";
        let err = send(400, &format!("bad {secret}"));
        if let AgentError::Remote { message, .. } = err {
            assert!(!message.contains("secret"), "{message}");
        } else {
            panic!("expected Remote");
        }
    }
}
