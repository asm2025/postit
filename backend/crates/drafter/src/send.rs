//! Request sending shared by both protocols: one deadline bounds every attempt, every wait
//! between attempts, and the body read; failures map to a [`FailureReason`], with the
//! provider's own message from a refused request's error body (see
//! [`LlmError::provider_message`]).

use std::sync::Arc;

use bytes::Bytes;
use postit_core::{Clock as _, SystemClock};
use postit_http::{
    HttpError, Idempotency, Jitter, PublicClient, RateLimitHeaders, RetryPolicy, RetryRequest,
    Sensitivity, send_with_retry,
};
use tokio::time::Instant;
use url::Url;

use serde_json::Value;

use crate::error::{FailureReason, LlmError, PROVIDER_MESSAGE_CHARS};

/// The largest success body read.
pub(crate) const BODY_CAP: usize = 4 * 1024 * 1024;

/// Attempts per call, the first included.
const MAX_ATTEMPTS: u32 = 3;

/// Sends the requests `make` builds, at most three attempts, all before `deadline`, and
/// returns the success body. Requests are not idempotent: a lost response is never retried,
/// since a second call costs the user again. A connection refused before sending, and a `429`
/// or `503` with `Retry-After`, are retried while the wait fits in the time left at that
/// moment; a longer wait answers at once with the provider's value. `sensitivity` says how
/// the URL may be logged.
///
/// # Errors
/// The failure's reason; `retry_after` is set when the provider sent one.
pub(crate) async fn send(
    client: &PublicClient,
    deadline: Instant,
    sensitivity: Sensitivity,
    mut make: impl FnMut() -> Result<reqwest::Request, HttpError>,
) -> Result<Bytes, LlmError> {
    let headers = RateLimitHeaders::default();
    let mut jitter = Jitter::from_entropy();
    let call = async {
        let mut attempt = 0_u32;
        loop {
            attempt += 1;
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return Err(LlmError::new(FailureReason::Timeout));
            }
            // One attempt per `send_with_retry`, so every wait is weighed against the time
            // left now, not the time left when the call began.
            let policy = RetryPolicy {
                max_attempts: 1,
                budget: left,
                max_retry_after: left,
                ..RetryPolicy::default()
            };
            let result = send_with_retry(
                RetryRequest {
                    client: client.into(),
                    policy: &policy,
                    idempotency: Idempotency::NonIdempotent,
                    headers: &headers,
                    now: Arc::new(|| SystemClock.now()),
                    limiter: None,
                    sensitivity,
                },
                &mut jitter,
                || {
                    let mut request = make()?;
                    *request.timeout_mut() =
                        Some(deadline.saturating_duration_since(Instant::now()));
                    Ok(request)
                },
            )
            .await;
            let err = match result {
                Ok(response) => return read_body(response, deadline).await,
                Err(err) => err,
            };
            let wait = match &err {
                // Not idempotent, a transport failure is `Transient` only when the connection
                // was refused, before anything was sent.
                HttpError::Transient(_) => Some(jitter.backoff(attempt, &policy)),
                HttpError::Status {
                    status: 429 | 503,
                    retry_after: Some(wait),
                    ..
                } => Some(jitter.spread(*wait)),
                _ => None,
            };
            let left = deadline.saturating_duration_since(Instant::now());
            match wait {
                Some(wait) if attempt < MAX_ATTEMPTS && wait < left => {
                    tokio::time::sleep(wait).await;
                }
                _ => return Err(map_error(&err, deadline)),
            }
        }
    };
    tokio::time::timeout_at(deadline, call)
        .await
        .unwrap_or(Err(LlmError::new(FailureReason::Timeout)))
}

/// Reads a success body up to [`BODY_CAP`]. A redirect (the public client follows none) is
/// not the protocol's answer.
async fn read_body(mut response: reqwest::Response, deadline: Instant) -> Result<Bytes, LlmError> {
    let invalid = || LlmError::new(FailureReason::InvalidResponse);
    if !response.status().is_success() {
        return Err(invalid());
    }
    if response
        .content_length()
        .is_some_and(|n| n > BODY_CAP as u64)
    {
        return Err(invalid());
    }
    let mut body = Vec::new();
    loop {
        match response.chunk().await {
            Ok(Some(chunk)) => {
                if body.len() + chunk.len() > BODY_CAP {
                    return Err(invalid());
                }
                body.extend_from_slice(&chunk);
            }
            Ok(None) => return Ok(Bytes::from(body)),
            Err(_) => return Err(LlmError::new(lost(deadline))),
        }
    }
}

/// A call whose answer never fully arrived: the deadline cut it, or the provider failed.
fn lost(deadline: Instant) -> FailureReason {
    if Instant::now() >= deadline {
        FailureReason::Timeout
    } else {
        FailureReason::Unavailable
    }
}

/// Maps what `send_with_retry` returned: the status, `Retry-After`, and the message the
/// provider wrote in its (already redacted) error body.
fn map_error(err: &HttpError, deadline: Instant) -> LlmError {
    match err {
        HttpError::Status {
            status,
            retry_after,
            body_excerpt,
        } => LlmError {
            reason: status_reason(*status, body_excerpt.as_deref()),
            retry_after: *retry_after,
            provider_message: body_excerpt.as_deref().and_then(provider_message),
        },
        HttpError::RateLimited { retry_after } => LlmError {
            reason: FailureReason::RateLimited,
            retry_after: *retry_after,
            provider_message: None,
        },
        HttpError::OutcomeUnknown(_) => LlmError::new(lost(deadline)),
        HttpError::Transient(_) => LlmError::new(FailureReason::Unavailable),
        HttpError::AddressRejected { .. } => LlmError::new(FailureReason::AddressRefused),
        HttpError::Permanent(_) => LlmError::new(FailureReason::InvalidResponse),
    }
}

/// The provider's explanation in an error body, tidied for showing: the `message` (or `error`,
/// or `detail`) field where every error shape the presets answer with puts it, else a
/// plain-text body. The excerpt may be cut mid-JSON, so a `"message"` string is also read
/// straight from the text. HTML pages (a proxy's error page) and anything unreadable give
/// none.
pub(crate) fn provider_message(body: &str) -> Option<String> {
    let text = match serde_json::from_str::<Value>(body) {
        Ok(value) => message_in(&value)?,
        Err(_) => quoted_message(body).or_else(|| plain_text(body))?,
    };
    tidy(&text)
}

fn message_in(value: &Value) -> Option<String> {
    match value {
        Value::Array(items) => items.iter().find_map(message_in),
        Value::Object(map) => {
            if let Some(Value::String(message)) = map.get("message") {
                return Some(message.clone());
            }
            match map.get("error") {
                Some(Value::String(message)) => Some(message.clone()),
                Some(inner @ (Value::Object(_) | Value::Array(_))) => message_in(inner),
                _ => map.get("detail").and_then(Value::as_str).map(str::to_owned),
            }
        }
        _ => None,
    }
}

/// The `"message"` string of JSON cut short, up to its closing quote or the cut.
fn quoted_message(body: &str) -> Option<String> {
    const KEY: &str = "\"message\"";
    let after = &body[body.find(KEY)? + KEY.len()..];
    let rest = after
        .trim_start()
        .strip_prefix(':')?
        .trim_start()
        .strip_prefix('"')?;
    let mut escaped = false;
    let mut end = rest.len();
    for (i, c) in rest.char_indices() {
        match c {
            _ if escaped => escaped = false,
            '\\' => escaped = true,
            '"' => {
                end = i;
                break;
            }
            _ => {}
        }
    }
    // A cut can leave half an escape; dropping the trailing backslashes keeps the rest.
    let raw = rest[..end].trim_end_matches('\\');
    serde_json::from_str::<String>(&format!("\"{raw}\"")).ok()
}

/// A body that is plain text, not markup or broken JSON.
fn plain_text(body: &str) -> Option<String> {
    let trimmed = body.trim_start();
    (!trimmed.starts_with(['<', '{', '['])).then(|| trimmed.to_owned())
}

/// One line, at most [`PROVIDER_MESSAGE_CHARS`] characters (an ellipsis marks a cut), or none
/// when nothing is left.
fn tidy(text: &str) -> Option<String> {
    let line = text.split_whitespace().collect::<Vec<_>>().join(" ");
    if line.is_empty() {
        return None;
    }
    if line.chars().count() <= PROVIDER_MESSAGE_CHARS {
        return Some(line);
    }
    let mut cut: String = line.chars().take(PROVIDER_MESSAGE_CHARS - 1).collect();
    cut.truncate(cut.trim_end().len());
    cut.push('…');
    Some(cut)
}

/// What providers write when the account behind the key has no credit or quota left, in
/// lowercase: the `insufficient_quota` 429 of `OpenAI` ("You have no credits remaining",
/// "exceeded your current quota"), the 400 of Anthropic ("Your credit balance is too low"),
/// and the "insufficient balance" / "insufficient credits" 402 of `DeepSeek` and `OpenRouter`.
const NO_CREDIT_MARKERS: [&str; 6] = [
    "insufficient_quota",
    "exceeded your current quota",
    "no credits remaining",
    "credit balance is too low",
    "insufficient balance",
    "insufficient credits",
];

/// The reason a non-success status gives, with its (redacted) error body when there was one:
/// a body that says the credit ran out makes a 4xx [`FailureReason::NoCredit`], since waiting
/// (a 429) or changing the request (a 400) would not help.
fn status_reason(status: u16, body: Option<&str>) -> FailureReason {
    let no_credit = || {
        body.is_some_and(|b| {
            let lower = b.to_lowercase();
            NO_CREDIT_MARKERS.iter().any(|m| lower.contains(m))
        })
    };
    match status {
        402 => FailureReason::NoCredit,
        400..=499 if no_credit() => FailureReason::NoCredit,
        401 | 403 => FailureReason::KeyRejected,
        404 => FailureReason::ModelNotFound,
        429 => FailureReason::RateLimited,
        400..=499 => FailureReason::BadRequest,
        500..=599 => FailureReason::Unavailable,
        _ => FailureReason::InvalidResponse,
    }
}

/// `path` under `base`, with exactly one slash between them and the base path kept:
/// `https://h/v1` and `https://h/v1/` both give `https://h/v1/chat/completions`.
pub(crate) fn join(base: &Url, path: &str) -> Url {
    let mut url = base.clone();
    let joined = format!(
        "{}/{}",
        base.path().trim_end_matches('/'),
        path.trim_start_matches('/')
    );
    url.set_path(&joined);
    url
}

/// The text after a leading `<think>...</think>` block, which some local and reasoning models
/// put in `content`. An unclosed block is all thinking: nothing is left.
pub(crate) fn strip_think(text: &str) -> &str {
    const OPEN: &str = "<think>";
    const CLOSE: &str = "</think>";
    let trimmed = text.trim_start();
    let Some(rest) = trimmed.strip_prefix(OPEN) else {
        return text;
    };
    match rest.find(CLOSE) {
        Some(end) => rest[end + CLOSE.len()..].trim_start(),
        None => "",
    }
}

/// How many opening braces [`extract_json`] tries in prose before it gives up.
const PROSE_STARTS_MAX: usize = 16;

/// The JSON in a model's answer: the whole text when it parses, else the inside of the first
/// fenced code block, else the first JSON object in the prose (`Here you go: {...} Enjoy!`). A
/// fence on its own line may name a language (`json`) on that line; an inline fence
/// (```` ```json {...}``` ````) has the language, if any, before the first brace.
pub(crate) fn extract_json(text: &str) -> Option<&str> {
    let trimmed = text.trim();
    if serde_json::from_str::<serde::de::IgnoredAny>(trimmed).is_ok() {
        return Some(trimmed);
    }
    fenced(trimmed).or_else(|| in_prose(trimmed))
}

fn fenced(text: &str) -> Option<&str> {
    let start = text.find("```")?;
    let after = &text[start + 3..];
    let inside = &after[..after.find("```")?];
    let opens_json = |s: &str| s.trim_start().starts_with(['{', '[']);
    let body = match inside.split_once('\n') {
        Some((first, _)) if opens_json(first) => inside,
        Some((_, rest)) => rest,
        None if opens_json(inside) => inside,
        None => &inside[inside.find(['{', '['])?..],
    };
    Some(body.trim())
}

/// The first complete JSON object starting at one of the first [`PROSE_STARTS_MAX`] braces.
fn in_prose(text: &str) -> Option<&str> {
    text.match_indices('{')
        .take(PROSE_STARTS_MAX)
        .find_map(|(at, _)| {
            let rest = &text[at..];
            let mut values =
                serde_json::Deserializer::from_str(rest).into_iter::<serde::de::IgnoredAny>();
            match values.next() {
                Some(Ok(_)) => Some(&rest[..values.byte_offset()]),
                _ => None,
            }
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn provider_message_reads_each_error_shape() {
        let cases = [
            // Anthropic.
            (
                r#"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low."}}"#,
                Some("Your credit balance is too low."),
            ),
            // OpenAI and the compatible servers.
            (
                r#"{"error":{"message":"Unsupported parameter: 'max_tokens'.","type":"invalid_request_error"}}"#,
                Some("Unsupported parameter: 'max_tokens'."),
            ),
            // Gemini's OpenAI-compatible endpoint answers with a list.
            (
                r#"[{"error":{"code":400,"message":"API key not valid.","status":"INVALID_ARGUMENT"}}]"#,
                Some("API key not valid."),
            ),
            // Ollama.
            (
                r#"{"error":"model \"qwen9\" not found"}"#,
                Some(r#"model "qwen9" not found"#),
            ),
            // vLLM and other FastAPI servers.
            (r#"{"detail":"Not Found"}"#, Some("Not Found")),
            (
                "upstream connect error\n  reset",
                Some("upstream connect error reset"),
            ),
            ("<html><body>502 Bad Gateway</body></html>", None),
            (r#"{"error":{"code":400}}"#, None),
            ("   ", None),
        ];
        for (body, expected) in cases {
            assert_eq!(provider_message(body).as_deref(), expected, "{body}");
        }
    }

    #[test]
    fn provider_message_reads_a_cut_json_body() {
        let body = r#"{"type":"error","error":{"type":"invalid_request_error","message":"The \"model\" field is req"#;
        assert_eq!(
            provider_message(body).as_deref(),
            Some(r#"The "model" field is req"#)
        );
        // Cut inside an escape.
        let body = r#"{"error":{"message":"a quote \"#;
        assert_eq!(provider_message(body).as_deref(), Some("a quote"));
    }

    #[test]
    fn provider_message_redacts_secrets_on_escaped_lines() {
        // The HTTP layer redacts the raw body, where `\n` inside a JSON string is two
        // characters: each escaped line's `key: value` pair is redacted on its own.
        let body = postit_http::redact_secrets(
            r#"{"error":{"message":"echo\nauthorization: Bearer sk-abc123\nx-secret: hdr-value-77\nx-api-key: kv-998877\nend"}}"#,
        );
        let message = provider_message(&body).unwrap_or_default();
        for secret in ["sk-abc123", "hdr-value-77", "kv-998877"] {
            assert!(!message.contains(secret), "{message}");
        }
        assert!(message.starts_with("echo authorization"), "{message}");
    }

    #[test]
    fn provider_message_is_one_short_line() {
        let long = format!(r#"{{"error":{{"message":"{}"}}}}"#, "word ".repeat(100));
        let message = provider_message(&long).unwrap_or_default();
        assert_eq!(message.chars().count(), PROVIDER_MESSAGE_CHARS);
        assert!(message.ends_with("word…"), "{message}");
    }

    #[test]
    fn join_keeps_one_slash_and_the_base_path() {
        let cases = [
            (
                "https://h.example/v1",
                "https://h.example/v1/chat/completions",
            ),
            (
                "https://h.example/v1/",
                "https://h.example/v1/chat/completions",
            ),
            ("https://h.example", "https://h.example/chat/completions"),
            ("https://h.example/", "https://h.example/chat/completions"),
            (
                "https://h.example/v1beta/openai/",
                "https://h.example/v1beta/openai/chat/completions",
            ),
        ];
        for (base, want) in cases {
            let base = Url::parse(base).unwrap_or_else(|_| unreachable!());
            assert_eq!(join(&base, "/chat/completions").as_str(), want);
            assert_eq!(join(&base, "chat/completions").as_str(), want);
        }
    }

    #[test]
    fn strip_think_removes_a_leading_block_only() {
        assert_eq!(strip_think("<think>x</think>\n{}"), "{}");
        assert_eq!(strip_think("  <think>\na\nb\n</think>answer"), "answer");
        assert_eq!(strip_think("<think>never closed"), "");
        assert_eq!(strip_think("plain"), "plain");
        assert_eq!(strip_think("a <think>b</think>"), "a <think>b</think>");
    }

    #[test]
    fn extract_json_takes_whole_text_or_first_fence() {
        assert_eq!(extract_json(" {\"a\":1} "), Some("{\"a\":1}"));
        assert_eq!(
            extract_json("Sure:\n```json\n{\"a\":1}\n```\nmore ```\n{\"b\":2}\n```"),
            Some("{\"a\":1}")
        );
        assert_eq!(extract_json("```\n{\"a\":1}\n```"), Some("{\"a\":1}"));
        assert_eq!(extract_json("no json here"), None);
        // An unclosed fence falls back to the object in the prose.
        assert_eq!(extract_json("```json\n{\"a\":1}"), Some("{\"a\":1}"));
        // Inline fences, with and without a language, and a fence opening on the JSON's line.
        assert_eq!(extract_json("```json {\"a\":1}```"), Some("{\"a\":1}"));
        assert_eq!(
            extract_json("Here: ```{\"a\":1}``` done"),
            Some("{\"a\":1}")
        );
        assert_eq!(extract_json("```{\"a\":\n1}\n```"), Some("{\"a\":\n1}"));
        assert_eq!(extract_json("```text only```"), None);
    }

    #[test]
    fn extract_json_finds_an_object_in_prose() {
        assert_eq!(
            extract_json("Here are your drafts: {\"variants\": [{\"a\": \"}\"}]} Enjoy!"),
            Some("{\"variants\": [{\"a\": \"}\"}]}")
        );
        // A brace that opens no JSON is skipped for the next one.
        assert_eq!(
            extract_json("Use {braces} like this: {\"a\":1}."),
            Some("{\"a\":1}")
        );
        assert_eq!(extract_json("only {half"), None);
    }

    #[test]
    fn status_reasons() {
        assert_eq!(status_reason(401, None), FailureReason::KeyRejected);
        assert_eq!(status_reason(403, None), FailureReason::KeyRejected);
        assert_eq!(status_reason(404, None), FailureReason::ModelNotFound);
        assert_eq!(status_reason(429, None), FailureReason::RateLimited);
        assert_eq!(status_reason(400, None), FailureReason::BadRequest);
        assert_eq!(status_reason(413, None), FailureReason::BadRequest);
        assert_eq!(status_reason(503, None), FailureReason::Unavailable);
        assert_eq!(status_reason(302, None), FailureReason::InvalidResponse);
        assert_eq!(status_reason(402, None), FailureReason::NoCredit);
    }

    #[test]
    fn a_body_saying_the_credit_ran_out_is_no_credit() {
        // OpenAI, 2026-12-20, a key with no credit.
        let openai = r#"{"error":{"message":"You have no credits remaining. Add credits to continue using the API.","type":"insufficient_quota","code":"insufficient_quota"}}"#;
        assert_eq!(status_reason(429, Some(openai)), FailureReason::NoCredit);
        let anthropic = r#"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API."}}"#;
        assert_eq!(status_reason(400, Some(anthropic)), FailureReason::NoCredit);
        assert_eq!(
            status_reason(402, Some(r#"{"error":{"message":"Insufficient Balance"}}"#)),
            FailureReason::NoCredit
        );
        // A real rate limit, or another refusal, keeps its class.
        let busy = r#"{"error":{"message":"Rate limit reached for requests","type":"requests"}}"#;
        assert_eq!(status_reason(429, Some(busy)), FailureReason::RateLimited);
        assert_eq!(
            status_reason(400, Some(r#"{"error":"bad schema"}"#)),
            FailureReason::BadRequest
        );
        // A 5xx is the provider's trouble, whatever it says.
        assert_eq!(status_reason(500, Some(openai)), FailureReason::Unavailable);
    }
}
