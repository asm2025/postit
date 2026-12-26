//! Bluesky video uploads: service tokens, the streamed upload, job polling, and the video
//! service's error table.

use std::time::Duration;

use chrono::{DateTime, TimeZone as _, Utc};
use postit_agent_kit::{Phase, classify};
use postit_core::{
    AgentContext, AgentError, MediaAsset, MediaAssetId, MediaError, PublishProgress, Violation,
    ViolationCode,
};
use postit_http::{HttpError, RateLimitHeaders, ResetHeader, reset_delay};
use reqwest::header::{AUTHORIZATION, CONTENT_LENGTH, CONTENT_TYPE, HeaderName, HeaderValue};
use secrecy::{ExposeSecret as _, SecretString};
use serde_json::Value;
use url::Url;

use crate::api::Api;
use crate::session::Session;
use crate::{Shared, message};

/// The longest a video upload may take, and the life of its service token.
pub(crate) const UPLOAD_TIMEOUT: Duration = Duration::from_mins(30);
/// The life of a service token, in seconds.
const TOKEN_LIFETIME_SECS: i64 = 30 * 60;
/// How long a video job is polled before the attempt ends as retryable.
pub(crate) const POLL_TIMEOUT: Duration = Duration::from_mins(10);
/// How long to wait between job status polls.
pub(crate) const POLL_INTERVAL: Duration = Duration::from_secs(2);

/// The audience for tokens sent to the video service itself.
const LIMITS_AUDIENCE: &str = "did:web:video.bsky.app";
/// The service token method for an upload: the PDS's own blob upload method.
const UPLOAD_METHOD: &str = "com.atproto.repo.uploadBlob";
/// The service token method for reading upload limits.
const LIMITS_METHOD: &str = "app.bsky.video.getUploadLimits";
/// The service token method for reading a job's status.
const JOB_STATUS_METHOD: &str = "app.bsky.video.getJobStatus";

/// One video upload.
pub(crate) struct VideoUpload<'a, 'api> {
    pub(crate) ctx: &'a AgentContext,
    pub(crate) shared: &'a Shared,
    pub(crate) api: &'a Api<'api>,
    pub(crate) session: &'a Session,
    pub(crate) standard: &'a reqwest::Client,
    pub(crate) asset: &'a MediaAsset,
    pub(crate) media_index: usize,
    pub(crate) container_ref: Option<&'a str>,
    pub(crate) progress: &'a dyn PublishProgress,
}

enum PollOutcome {
    Done(Value),
    Failed(AgentError),
    Gone,
}

struct RawResponse {
    status: u16,
    body: Value,
}

fn invalid_request() -> AgentError {
    AgentError::Validation(vec![Violation::agent_rule(message(
        "invalid_request",
        "The Bluesky request could not be built.",
    ))])
}

fn cannot_upload_error() -> AgentError {
    AgentError::Validation(vec![Violation::agent_rule(message(
        "videos_not_allowed",
        "Bluesky does not let this account upload videos. Check that its email address is verified.",
    ))])
}

fn could_not_process_error() -> AgentError {
    AgentError::Validation(vec![Violation::agent_rule(message(
        "video_unprocessable",
        "Bluesky could not process this video.",
    ))])
}

fn token_refused_error() -> AgentError {
    AgentError::Transport {
        message: "Bluesky's video service refused the service token".to_owned(),
    }
}

fn service_unavailable(status: u16) -> AgentError {
    AgentError::Transport {
        message: format!("Bluesky's video service answered with status {status}"),
    }
}

fn media_violation(index: usize, code: ViolationCode, id: MediaAssetId) -> AgentError {
    AgentError::Validation(vec![
        Violation::new(code)
            .at(format!("media[{index}]"))
            .param("id", id.to_string()),
    ])
}

fn bearer_header(token: &SecretString) -> Result<HeaderValue, AgentError> {
    let raw = format!("Bearer {}", token.expose_secret());
    let mut value = HeaderValue::from_str(&raw).map_err(|_| invalid_request())?;
    value.set_sensitive(true);
    Ok(value)
}

fn video_url(base: &Url, xrpc: &str, query: &[(&str, &str)]) -> Result<Url, AgentError> {
    let mut url = Url::parse(&format!(
        "{}/xrpc/{xrpc}",
        base.as_str().trim_end_matches('/')
    ))
    .map_err(|_| invalid_request())?;
    if !query.is_empty() {
        let mut pairs = url.query_pairs_mut();
        for (key, value) in query {
            pairs.append_pair(key, value);
        }
    }
    Ok(url)
}

fn get_request(url: Url, token: &SecretString) -> Result<reqwest::Request, AgentError> {
    let mut request = reqwest::Request::new(reqwest::Method::GET, url);
    request
        .headers_mut()
        .insert(AUTHORIZATION, bearer_header(token)?);
    Ok(request)
}

fn value_text(value: Option<&Value>) -> Option<String> {
    match value? {
        Value::String(text) => Some(text.clone()),
        Value::Null => None,
        other => Some(other.to_string()),
    }
}

/// Whether a video service `401` means the service token was refused. A `401` carrying
/// `canUpload: false` is the account not being allowed to upload, not a token problem.
fn token_refused(status: u16, body: &Value) -> bool {
    if status != 401 {
        return false;
    }
    if body.get("canUpload").and_then(Value::as_bool) == Some(false) {
        return false;
    }
    let said = format!(
        "{} {}",
        value_text(body.get("error")).unwrap_or_default(),
        value_text(body.get("message")).unwrap_or_default()
    )
    .to_ascii_lowercase();
    said.trim().is_empty() || said.contains("token") || said.contains("identity")
}

fn map_status(status: u16) -> AgentError {
    if (400..=499).contains(&status) {
        crate::refused_post()
    } else {
        service_unavailable(status)
    }
}

/// Maps a failed video service request. A status poll repeats and a failed upload starts a
/// new job, so a dropped connection or failed request body stays retryable instead of becoming
/// the permanent rejection [`classify`] gives a reset or body error.
fn video_transport(err: HttpError) -> AgentError {
    match err {
        HttpError::Permanent(message) => AgentError::Transport { message },
        other => classify(other, Phase::BeforeSend, None),
    }
}

/// Sends one video service request and reads its JSON answer.
async fn video_send(
    client: &reqwest::Client,
    request: reqwest::Request,
    now: DateTime<Utc>,
) -> Result<RawResponse, AgentError> {
    let response = postit_http::execute_traced(client, request)
        .await
        .map_err(video_transport)?;
    let status_code = response.status();
    let status = status_code.as_u16();
    if status == 429 {
        let headers = RateLimitHeaders(vec![
            ResetHeader::EpochSeconds(HeaderName::from_static("ratelimit-reset")),
            ResetHeader::RetryAfter,
        ]);
        let retry_after = reset_delay(status_code, &headers, response.headers(), now);
        return Err(AgentError::RateLimited { retry_after });
    }
    let bytes = response.bytes().await.map_err(|_| AgentError::Transport {
        message: "the Bluesky video service did not answer".to_owned(),
    })?;
    let body = serde_json::from_slice::<Value>(&bytes).unwrap_or(Value::Null);
    Ok(RawResponse { status, body })
}

fn next_midnight_utc(now: DateTime<Utc>) -> DateTime<Utc> {
    let tomorrow = now
        .date_naive()
        .succ_opt()
        .unwrap_or_else(|| now.date_naive());
    let naive = tomorrow
        .and_hms_opt(0, 0, 0)
        .unwrap_or_else(|| now.naive_utc());
    Utc.from_utc_datetime(&naive)
}

fn quota_error(now: DateTime<Utc>) -> AgentError {
    AgentError::Quota {
        bucket: "videos".to_owned(),
        resets_at: Some(next_midnight_utc(now)),
    }
}

/// Aud for a token uploaded through the account's real server.
fn real_server_audience(session: &Session) -> Result<String, AgentError> {
    let host = session.host.host_str().ok_or_else(invalid_request)?;
    Ok(match session.host.port() {
        Some(port) => format!("did:web:{host}%3A{port}"),
        None => format!("did:web:{host}"),
    })
}

async fn service_token(
    v: &VideoUpload<'_, '_>,
    aud: &str,
    lxm: &str,
) -> Result<SecretString, AgentError> {
    let exp = v
        .shared
        .clock
        .now()
        .timestamp()
        .saturating_add(TOKEN_LIFETIME_SECS);
    v.api
        .get_service_auth(v.session, aud, lxm, exp)
        .await
        .map_err(crate::refusal_or)
}

fn check_limits(body: &Value, file_bytes: u64, now: DateTime<Utc>) -> Result<(), AgentError> {
    let can_upload = body.get("canUpload").and_then(Value::as_bool);
    let videos = body.get("remainingDailyVideos").and_then(Value::as_u64);
    let bytes = body.get("remainingDailyBytes").and_then(Value::as_u64);
    let quota =
        videos == Some(0) || bytes == Some(0) || bytes.is_some_and(|left| file_bytes > left);
    if quota {
        return Err(quota_error(now));
    }
    if can_upload == Some(false) {
        return Err(cannot_upload_error());
    }
    Ok(())
}

async fn get_upload_limits(v: &VideoUpload<'_, '_>) -> Result<(), AgentError> {
    let mut token = service_token(v, LIMITS_AUDIENCE, LIMITS_METHOD).await?;
    let mut renewed = false;
    loop {
        let url = video_url(&v.shared.video_host, "app.bsky.video.getUploadLimits", &[])?;
        let request = get_request(url, &token)?;
        let raw = video_send(v.standard, request, v.shared.clock.now()).await?;
        if token_refused(raw.status, &raw.body) {
            if renewed {
                return Err(token_refused_error());
            }
            renewed = true;
            token = service_token(v, LIMITS_AUDIENCE, LIMITS_METHOD).await?;
            continue;
        }
        if raw.body.get("canUpload").and_then(Value::as_bool).is_some() {
            return check_limits(&raw.body, v.asset.bytes, v.shared.clock.now());
        }
        if !(200..300).contains(&raw.status) {
            return Err(map_status(raw.status));
        }
        return Ok(());
    }
}

async fn upload_request(
    v: &VideoUpload<'_, '_>,
    url: &Url,
    token: &SecretString,
) -> Result<reqwest::Request, AgentError> {
    let stream = v
        .ctx
        .media_store
        .open(v.asset)
        .await
        .map_err(|err| match err {
            MediaError::NotFound => {
                media_violation(v.media_index, ViolationCode::MediaMissing, v.asset.id)
            }
            MediaError::NotReady => {
                media_violation(v.media_index, ViolationCode::MediaNotReady, v.asset.id)
            }
            _ => AgentError::Transport {
                message: "the video file could not be read".to_owned(),
            },
        })?;
    let length =
        HeaderValue::from_str(&v.asset.bytes.to_string()).map_err(|_| invalid_request())?;
    let content_type = HeaderValue::from_str(&v.asset.mime).map_err(|_| invalid_request())?;
    let builder = v
        .standard
        .post(url.clone())
        .timeout(UPLOAD_TIMEOUT)
        .header(AUTHORIZATION, bearer_header(token)?)
        .header(CONTENT_TYPE, content_type)
        .header(CONTENT_LENGTH, length)
        .body(postit_http::stream_body(stream));
    builder.build().map_err(|_| invalid_request())
}

fn job_from_body(body: &Value) -> Option<&Value> {
    body.get("jobStatus")
        .filter(|value| !value.is_null())
        .or_else(|| (body.get("jobId").is_some() || body.get("state").is_some()).then_some(body))
}

fn job_blob(job: &Value) -> Option<Value> {
    job.get("blob").filter(|value| !value.is_null()).cloned()
}

fn job_id(job: &Value) -> Option<String> {
    job.get("jobId")
        .and_then(Value::as_str)
        .filter(|id| !id.is_empty())
        .map(str::to_owned)
}

fn job_state(job: &Value) -> String {
    let raw = job
        .get("state")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_ascii_lowercase();
    let stripped = raw
        .strip_prefix("job_state_")
        .or_else(|| raw.strip_prefix("job_status_"))
        .unwrap_or(&raw);
    stripped.to_owned()
}

fn job_is_complete(job: &Value) -> bool {
    let state = job_state(job);
    state.contains("complete") || state.contains("success") || state.contains("done")
}

fn job_is_failed(job: &Value) -> bool {
    let state = job_state(job);
    if state.contains("fail") || state.contains("error") {
        return true;
    }
    let has_error = job
        .get("error")
        .and_then(Value::as_str)
        .is_some_and(|text| !text.trim().is_empty());
    let has_failure = job
        .get("failureCode")
        .and_then(Value::as_str)
        .is_some_and(|code| !code.trim().is_empty());
    (has_error || has_failure) && !job_is_complete(job)
}

fn bad_file_text(text: &str) -> bool {
    [
        "invalid",
        "unsupported",
        "corrupt",
        "format",
        "codec",
        "too long",
        "too large",
        "duration",
        "not a video",
        "unprocessable",
        "exceeds",
        "bad video",
        "validation",
        "decode",
        "parse",
    ]
    .iter()
    .any(|needle| text.contains(needle))
}

fn job_failure_error(job: &Value) -> AgentError {
    let code = job
        .get("failureCode")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_ascii_lowercase();
    match code.as_str() {
        "validation_failure" | "encoding_failure" | "pds_upload_unsupported_blob_size" => {
            return could_not_process_error();
        }
        "pds_upload_failure" | "generic_failure" => {
            return AgentError::Transport {
                message: "Bluesky could not process the video right now".to_owned(),
            };
        }
        _ => {}
    }
    let text = format!(
        "{} {}",
        value_text(job.get("error")).unwrap_or_default(),
        value_text(job.get("message")).unwrap_or_default()
    )
    .to_ascii_lowercase();
    if bad_file_text(&text) {
        could_not_process_error()
    } else {
        AgentError::Transport {
            message: "Bluesky could not process the video right now".to_owned(),
        }
    }
}

fn is_job_gone(status: u16, body: &Value) -> bool {
    if status == 404 {
        return true;
    }
    if status != 400 {
        return false;
    }
    let error = value_text(body.get("error"))
        .unwrap_or_default()
        .to_ascii_lowercase();
    let message = value_text(body.get("message"))
        .unwrap_or_default()
        .to_ascii_lowercase();
    error.contains("jobnotfound")
        || error.contains("not_found")
        || error.contains("notfound")
        || message.contains("job not found")
        || message.contains("no such job")
        || message.contains("not found")
}

async fn poll_job(v: &VideoUpload<'_, '_>, job_id: &str) -> Result<PollOutcome, AgentError> {
    let mut token = service_token(v, LIMITS_AUDIENCE, JOB_STATUS_METHOD).await?;
    let mut renewed = false;
    let url = video_url(
        &v.shared.video_host,
        "app.bsky.video.getJobStatus",
        &[("jobId", job_id)],
    )?;
    let timeout = chrono::Duration::from_std(POLL_TIMEOUT).unwrap_or(chrono::Duration::MAX);
    let deadline = v.shared.clock.now() + timeout;
    let interval = v.shared.video_poll_interval;
    let step = chrono::Duration::from_std(interval).unwrap_or_default();
    loop {
        let request = get_request(url.clone(), &token)?;
        let raw = video_send(v.standard, request, v.shared.clock.now()).await?;
        if token_refused(raw.status, &raw.body) {
            if renewed {
                return Err(token_refused_error());
            }
            renewed = true;
            token = service_token(v, LIMITS_AUDIENCE, JOB_STATUS_METHOD).await?;
            continue;
        }
        if is_job_gone(raw.status, &raw.body) {
            return Ok(PollOutcome::Gone);
        }
        let job = job_from_body(&raw.body);
        if let Some(blob) = job.and_then(job_blob) {
            return Ok(PollOutcome::Done(blob));
        }
        if raw.body.get("canUpload").and_then(Value::as_bool) == Some(false) {
            check_limits(&raw.body, v.asset.bytes, v.shared.clock.now())?;
            return Err(cannot_upload_error());
        }
        if !(200..300).contains(&raw.status) {
            return Err(map_status(raw.status));
        }
        let Some(job) = job else {
            return Err(AgentError::Transport {
                message: "Bluesky's video service returned no job status".to_owned(),
            });
        };
        if job_is_failed(job) {
            return Ok(PollOutcome::Failed(job_failure_error(job)));
        }
        if job_is_complete(job) {
            return Err(AgentError::Transport {
                message: "Bluesky's video service finished without a file".to_owned(),
            });
        }
        if v.progress.cancel_requested() {
            return Err(AgentError::Canceled);
        }
        if v.shared.clock.now() + step > deadline {
            return Err(AgentError::Transport {
                message: "Bluesky is still processing the video".to_owned(),
            });
        }
        tokio::time::sleep(interval).await;
    }
}

async fn upload_new_video(v: &VideoUpload<'_, '_>) -> Result<Value, AgentError> {
    get_upload_limits(v).await?;
    let aud = real_server_audience(v.session)?;
    let mut token = service_token(v, &aud, UPLOAD_METHOD).await?;
    let mut renewed = false;
    let url = video_url(
        &v.shared.video_host,
        "app.bsky.video.uploadVideo",
        &[("did", &v.session.did)],
    )?;
    let raw = loop {
        let request = upload_request(v, &url, &token).await?;
        let raw = video_send(v.standard, request, v.shared.clock.now()).await?;
        if token_refused(raw.status, &raw.body) {
            if renewed {
                return Err(token_refused_error());
            }
            renewed = true;
            token = service_token(v, &aud, UPLOAD_METHOD).await?;
            continue;
        }
        break raw;
    };
    let job = job_from_body(&raw.body);
    if let Some(blob) = job.and_then(job_blob) {
        return Ok(blob);
    }
    if raw.body.get("canUpload").and_then(Value::as_bool) == Some(false) {
        check_limits(&raw.body, v.asset.bytes, v.shared.clock.now())?;
        return Err(cannot_upload_error());
    }
    // A video the service already processed for this account answers `409 already_exists` with
    // the finished job's ID, and the job's status then names the file. So a job ID outside the
    // success range is followed like any other; only an answer without one is a refusal.
    let accepted = (200..300).contains(&raw.status);
    let id = job.and_then(job_id);
    if !accepted && id.is_none() {
        return Err(map_status(raw.status));
    }
    let job = job.ok_or_else(|| AgentError::Transport {
        message: "Bluesky's video service returned no job".to_owned(),
    })?;
    if accepted && job_is_failed(job) {
        return Err(job_failure_error(job));
    }
    let job_id = id.ok_or_else(|| AgentError::Transport {
        message: "Bluesky's video service returned no job ID".to_owned(),
    })?;
    v.progress.save_container_ref(&job_id).await?;
    match poll_job(v, &job_id).await? {
        PollOutcome::Done(blob) => Ok(blob),
        PollOutcome::Gone => Err(AgentError::Transport {
            message: "Bluesky's video job is gone".to_owned(),
        }),
        PollOutcome::Failed(error) => Err(error),
    }
}

/// Uploads the video and returns the blob to embed, continuing a saved job when it exists.
pub(crate) async fn upload_video(v: &VideoUpload<'_, '_>) -> Result<Value, AgentError> {
    if let Some(job_id) = v.container_ref {
        match poll_job(v, job_id).await? {
            PollOutcome::Done(blob) => return Ok(blob),
            PollOutcome::Gone | PollOutcome::Failed(_) => {
                tracing::warn!("Bluesky's saved video job cannot be continued; starting again");
            }
        }
    }
    upload_new_video(v).await
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    #[test]
    fn poll_defaults_are_ten_minutes_and_two_seconds() {
        assert_eq!(POLL_TIMEOUT, Duration::from_mins(10));
        assert_eq!(POLL_INTERVAL, Duration::from_secs(2));
    }

    #[test]
    fn upload_timeout_is_thirty_minutes() {
        assert_eq!(UPLOAD_TIMEOUT, Duration::from_mins(30));
    }

    #[test]
    fn failure_codes_classify_bad_files_and_service_failures() {
        let bad = serde_json::json!({"failureCode": "validation_failure"});
        assert_eq!(
            job_failure_error(&bad)
                .reason()
                .map(|message| message.en.as_ref()),
            Some("Bluesky could not process this video.")
        );
        for code in ["pds_upload_failure", "generic_failure", "unknown"] {
            let job = serde_json::json!({"failureCode": code});
            assert!(
                matches!(job_failure_error(&job), AgentError::Transport { .. }),
                "{code}"
            );
        }
        let text_bad = serde_json::json!({"error": "Unsupported format"});
        assert_eq!(
            job_failure_error(&text_bad)
                .reason()
                .map(|message| message.en.as_ref()),
            Some("Bluesky could not process this video.")
        );
    }
}
