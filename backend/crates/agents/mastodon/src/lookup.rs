//! Looking an own post up on the server, for a repeat before sending and for reconcile.

use std::collections::HashSet;

use chrono::{DateTime, Duration, Utc};
use postit_core::{AgentError, PublishReceipt, Variant};
use reqwest::Method;
use secrecy::SecretString;
use serde::Deserialize;
use serde_json::Value;
use url::Url;

use crate::api::{Api, Body, Call, RequestConfig, encode_segment};
use crate::compose;

/// Most posts one page of the account's statuses holds.
const LIST_LIMIT: usize = 40;
/// Most pages fetched before the list is too new to decide.
const MAX_PAGES: usize = 3;
/// How far before the attempt the list starts, for clock differences.
const LOOKBACK_MINUTES: i64 = 2;

/// What a lookup found.
#[derive(Debug)]
pub(crate) enum Lookup {
    /// Exactly one post matches.
    One(PublishReceipt),
    /// No post matches, and the list reached far enough back to be sure.
    None,
    /// Several posts match, or the list did not reach far enough back in three pages.
    CannotTell,
}

/// What was sent, for comparing with the account's own posts.
pub(crate) struct Sent<'a> {
    pub(crate) server: &'a Url,
    pub(crate) token: &'a SecretString,
    pub(crate) account_id: &'a str,
    pub(crate) text: String,
    pub(crate) warning: Option<String>,
    pub(crate) attachments: usize,
}

impl<'a> Sent<'a> {
    pub(crate) fn new(
        variant: &Variant,
        server: &'a Url,
        token: &'a SecretString,
        account_id: &'a str,
    ) -> Self {
        Self {
            server,
            token,
            account_id,
            text: compose::status_text(variant),
            warning: compose::content_warning(variant),
            attachments: variant.media.len(),
        }
    }
}

#[derive(Debug, Deserialize)]
struct Status {
    #[serde(default)]
    id: Option<String>,
    #[serde(default)]
    created_at: Option<String>,
    #[serde(default)]
    spoiler_text: Option<String>,
    #[serde(default)]
    reblog: Option<Value>,
    #[serde(default)]
    media_attachments: Option<Vec<Value>>,
    #[serde(default)]
    url: Option<String>,
}

#[derive(Debug, Deserialize)]
struct Source {
    #[serde(default)]
    text: Option<String>,
    #[serde(default)]
    spoiler_text: Option<String>,
}

fn unreadable(message: &str) -> AgentError {
    AgentError::Remote {
        status: None,
        code: None,
        message: message.to_owned(),
    }
}

fn parse_created_at(status: &Status) -> Result<DateTime<Utc>, AgentError> {
    let raw = status
        .created_at
        .as_deref()
        .ok_or_else(|| unreadable("the Mastodon status had no date"))?;
    DateTime::parse_from_rfc3339(raw.trim())
        .map(|at| at.with_timezone(&Utc))
        .map_err(|_| unreadable("the Mastodon status date could not be read"))
}

fn receipt(id: &str, url: Option<&str>) -> PublishReceipt {
    PublishReceipt {
        remote_id: Some(id.to_owned()),
        remote_url: url.and_then(|raw| Url::parse(raw.trim()).ok()),
        container_ref: None,
        remote_publish_at: None,
    }
}

/// Whether an own post has what was sent: the same text, content warning, and attachment count.
fn matches_sent(
    sent: &Sent<'_>,
    source_text: &str,
    status_warning: &str,
    attachments: usize,
) -> bool {
    if attachments != sent.attachments {
        return false;
    }
    let expected_text = sent.text.trim();
    let expected_warning = sent.warning.as_deref().unwrap_or("").trim();
    let source = source_text.trim();
    let warning = status_warning.trim();
    if expected_text.is_empty() && !expected_warning.is_empty() {
        // A status with no text takes its content warning as its text; a server that has not
        // changed it yet still holds the warning in spoiler_text with empty text.
        let became_text =
            source == expected_warning && (warning.is_empty() || warning == expected_warning);
        let untransformed = source.is_empty() && warning == expected_warning;
        became_text || untransformed
    } else {
        source == expected_text && warning == expected_warning
    }
}

/// The content warning of a status, preferring a non-empty source value over the list value.
fn warning_of<'a>(source: Option<&'a str>, listed: Option<&'a str>) -> &'a str {
    [source, listed]
        .into_iter()
        .flatten()
        .map(str::trim)
        .find(|warning| !warning.is_empty())
        .unwrap_or("")
}

async fn list_page(
    api: &Api<'_>,
    sent: &Sent<'_>,
    list_path: &str,
    max_id: Option<&str>,
) -> Result<Vec<Status>, AgentError> {
    let mut query: Vec<(&str, &str)> = vec![("limit", "40"), ("exclude_reblogs", "true")];
    if let Some(max_id) = max_id {
        query.push(("max_id", max_id));
    }
    api.request(RequestConfig {
        method: Method::GET,
        server: sent.server,
        path: list_path,
        token: Some(sent.token),
        query: &query,
        headers: &[],
        body: Body::None,
        call: Call::Read,
        timeout: None,
    })
    .await
}

async fn source_of(api: &Api<'_>, sent: &Sent<'_>, id: &str) -> Result<Source, AgentError> {
    let source_path = format!("/api/v1/statuses/{}/source", encode_segment(id));
    api.request(RequestConfig {
        method: Method::GET,
        server: sent.server,
        path: &source_path,
        token: Some(sent.token),
        query: &[],
        headers: &[],
        body: Body::None,
        call: Call::Read,
        timeout: None,
    })
    .await
}

fn status_id(status: &Status) -> Option<&str> {
    status
        .id
        .as_deref()
        .map(str::trim)
        .filter(|id| !id.is_empty())
}

/// Whether `status` is the sent post, skipping boosts, known posts, and seen IDs.
async fn matching_post(
    api: &Api<'_>,
    sent: &Sent<'_>,
    status: &Status,
    known: &[String],
    seen: &mut HashSet<String>,
) -> Result<Option<PublishReceipt>, AgentError> {
    if status.reblog.is_some() {
        return Ok(None);
    }
    let Some(id) = status_id(status) else {
        return Err(unreadable("the Mastodon status had no ID"));
    };
    if known.iter().any(|post| post == id) || !seen.insert(id.to_owned()) {
        return Ok(None);
    }
    let attachments = status.media_attachments.as_ref().map_or(0, Vec::len);
    if attachments != sent.attachments {
        return Ok(None);
    }
    let source = match source_of(api, sent, id).await {
        Ok(source) => source,
        // A candidate deleted between the list call and the source call cannot be the post
        // being looked for; skip it instead of failing the whole scan.
        Err(AgentError::Remote {
            status: Some(404), ..
        }) => return Ok(None),
        Err(err) => return Err(err),
    };
    let source_text = source.text.as_deref().unwrap_or("");
    let warning = warning_of(
        source.spoiler_text.as_deref(),
        status.spoiler_text.as_deref(),
    );
    Ok(matches_sent(sent, source_text, warning, attachments)
        .then(|| receipt(id, status.url.as_deref())))
}

fn decide(mut found: Vec<PublishReceipt>) -> Lookup {
    if found.len() > 1 {
        Lookup::CannotTell
    } else {
        match found.pop() {
            Some(receipt) => Lookup::One(receipt),
            None => Lookup::None,
        }
    }
}

/// Finds the account's post sent at or after `since`, skipping posts in `known` (other
/// deliveries to the account).
pub(crate) async fn find(
    api: &Api<'_>,
    sent: &Sent<'_>,
    since: DateTime<Utc>,
    known: &[String],
) -> Result<Lookup, AgentError> {
    let cutoff = since - Duration::minutes(LOOKBACK_MINUTES);
    let list_path = format!(
        "/api/v1/accounts/{}/statuses",
        encode_segment(sent.account_id)
    );
    let mut max_id: Option<String> = None;
    let mut found: Vec<PublishReceipt> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    for page_index in 0..MAX_PAGES {
        let page = list_page(api, sent, &list_path, max_id.as_deref()).await?;
        let page_len = page.len();
        let mut reached_back = false;
        for status in &page {
            let created = parse_created_at(status)?;
            if created <= cutoff {
                reached_back = true;
            }
            if created < cutoff {
                continue;
            }
            if let Some(receipt) = matching_post(api, sent, status, known, &mut seen).await? {
                found.push(receipt);
                if found.len() > 1 {
                    return Ok(Lookup::CannotTell);
                }
            }
        }
        if reached_back || page_len < LIST_LIMIT {
            return Ok(decide(found));
        }
        let Some(id) = page.iter().rev().find_map(status_id).map(str::to_owned) else {
            return Ok(Lookup::CannotTell);
        };
        if max_id.as_deref() == Some(id.as_str()) || page_index + 1 == MAX_PAGES {
            return Ok(Lookup::CannotTell);
        }
        max_id = Some(id);
    }
    Ok(Lookup::CannotTell)
}
