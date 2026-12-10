//! The optional abilities an agent client may expose.

use std::collections::BTreeMap;

use async_trait::async_trait;
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use url::Url;

use super::client::{PublishProgress, PublishRequest, ReconcileRequest};
use crate::{
    AccountMetrics, AccountRef, AgentError, DirectSendId, InboxPage, MediaAsset, MetricSnapshot,
    PublishOutcome, PublishReceipt, ReconcileOutcome, ReplyTo, Variant,
};

/// What a pasted link points at, in the platform's terms.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemoteTarget {
    /// What a comment on it would answer.
    pub reply_to: ReplyTo,
}

/// Posts comments and replies.
#[async_trait]
pub trait Commenter: Send + Sync {
    /// Works out what `url` points at.
    ///
    /// # Errors
    /// A target the platform refuses is [`AgentError::Validation`] carrying a
    /// `Violation::agent_rule`.
    async fn resolve_target(
        &self,
        account: &AccountRef,
        url: &Url,
    ) -> Result<RemoteTarget, AgentError>;

    /// Posts the comment in `request.variant`. Failures after the request may have reached the
    /// platform follow the rule on [`AgentClient::publish`](super::AgentClient::publish).
    ///
    /// # Errors
    /// An [`AgentError`] classified by `retry_class`.
    async fn comment(
        &self,
        request: PublishRequest<'_>,
        progress: &dyn PublishProgress,
    ) -> Result<PublishOutcome, AgentError>;

    /// Finds out whether an ambiguous comment landed.
    ///
    /// # Errors
    /// An [`AgentError`] classified by `retry_class`. [`AgentError::Unsupported`] parks the
    /// delivery as `outcome_unresolvable`.
    async fn reconcile_comment(
        &self,
        request: ReconcileRequest<'_>,
    ) -> Result<ReconcileOutcome, AgentError>;
}

/// Reads comments on the account's posts.
#[async_trait]
pub trait InboxReader: Send + Sync {
    /// Comments newer than `cursor`, or the most recent ones when `cursor` is `None`.
    ///
    /// # Errors
    /// An [`AgentError`] classified by `retry_class`.
    async fn fetch_since(
        &self,
        account: &AccountRef,
        cursor: Option<&str>,
    ) -> Result<InboxPage, AgentError>;
}

/// Reads engagement numbers.
#[async_trait]
pub trait MetricsReader: Send + Sync {
    /// Numbers for one published post.
    ///
    /// # Errors
    /// An [`AgentError`] classified by `retry_class`.
    async fn post_metrics(
        &self,
        account: &AccountRef,
        receipt: &PublishReceipt,
    ) -> Result<MetricSnapshot, AgentError>;

    /// Numbers about the account.
    ///
    /// # Errors
    /// An [`AgentError`] classified by `retry_class`.
    async fn account_metrics(&self, account: &AccountRef) -> Result<AccountMetrics, AgentError>;
}

/// One person a direct message goes to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DirectRecipient {
    /// Identifies this send, for tracking and results.
    pub send_id: DirectSendId,
    /// Where to send: an email address, for the email agent.
    pub address: String,
    /// Values substituted into the message's merge tags.
    pub merge_fields: BTreeMap<String, String>,
    /// The recipient's language tag.
    pub locale: String,
}

/// The most characters one merge value may hold: a contact's name, or the text of one of its
/// custom fields. Contacts refuse longer values when they are written, and the renderer cuts
/// any value that reaches it longer, so one merge tag adds at most this many characters to a
/// recipient's mail and a document's worst-case size is known before anything is sent.
///
/// 256 holds any real name or short note (database name columns of this size are common, and
/// mail clients truncate display names far sooner) while 40 tags at the longest escape add
/// about 60 KB, so a document with a few dozen tags still fits the 100 KiB mail limit.
pub const MERGE_VALUE_MAX_CHARS: usize = 256;

/// The text a custom field's value fills a merge tag with: a string as it is, any other
/// value as JSON, and nothing for `null`.
#[must_use]
pub fn merge_value_text(value: &serde_json::Value) -> Option<String> {
    match value {
        serde_json::Value::Null => None,
        serde_json::Value::String(text) => Some(text.clone()),
        other => Some(other.to_string()),
    }
}

/// The send ID reserved for a test email. A send carrying it has no `direct_sends` row, counts
/// against no cap, gets no tracking rewrite, carries no unsubscribe headers, and takes a random
/// `Message-ID`. Real send IDs are version 7 UUIDs, never nil.
pub const TEST_SEND_ID: DirectSendId = DirectSendId::from_uuid(uuid::Uuid::nil());

/// What happened to one direct send.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DirectSendOutcome {
    /// Handed to the platform.
    Sent {
        /// The platform's ID for the message.
        remote_id: Option<String>,
    },
    /// The address refused it.
    Bounced {
        /// Whether the address will never work.
        permanent: bool,
        /// A short fixed code such as `smtp_5_1_1`, never the server's text: the engine
        /// stores it in `direct_sends.error_code`, and replies often echo the address.
        reason: String,
    },
    /// The send failed before reaching the address.
    Failed {
        /// Whether trying again may work.
        retryable: bool,
        /// A short fixed code, never the server's text, for the same reason as
        /// [`DirectSendOutcome::Bounced`]'s.
        reason: String,
    },
}

/// The result for one recipient of a batch.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DirectSendResult {
    /// Which send this answers.
    pub send_id: DirectSendId,
    /// What happened.
    pub outcome: DirectSendOutcome,
}

/// What a direct message looks like to a recipient, for the author to check before sending.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DirectPreview {
    /// The subject line.
    pub subject: String,
    /// The HTML part, or the whole message when the agent has no separate parts.
    pub html: String,
    /// The plain-text part.
    pub text: String,
    /// The line an inbox shows after the subject, as plain text, when the message has one.
    pub preheader: Option<String>,
}

/// Sends to individual recipients.
#[async_trait]
pub trait DirectSender: Send + Sync {
    /// Sends `variant` to each recipient and reports each result. `assets` are the stored
    /// media the variant refers to, its attachments and its email document's images, as
    /// `validate` gets them.
    ///
    /// # Errors
    /// An [`AgentError`] when the whole batch failed; per-recipient failures are results.
    async fn send_batch(
        &self,
        account: &AccountRef,
        recipients: &[DirectRecipient],
        variant: &Variant,
        assets: &[MediaAsset],
    ) -> Result<Vec<DirectSendResult>, AgentError>;

    /// Renders `variant` as one recipient would get it, with sample values in place of merge
    /// fields, nothing tracked, and nothing sent. It goes through the same rendering as
    /// `send_batch`, so the preview is what recipients get. `assets` are as for `send_batch`.
    /// A document that breaks a rule but can still be rendered (no subject yet) previews; the
    /// caller collects those violations with `validate`.
    ///
    /// # Errors
    /// [`AgentError::Validation`] for a document the renderer refuses (a merge tag that does
    /// not parse), or another [`AgentError`] when the preview could not be made.
    async fn preview(
        &self,
        account: &AccountRef,
        variant: &Variant,
        assets: &[MediaAsset],
    ) -> Result<DirectPreview, AgentError>;
}

/// Which sender-domain DNS record a finding is about.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[serde(rename_all = "snake_case")]
pub enum DomainRecord {
    /// The SPF `TXT` record.
    Spf,
    /// The DKIM key record for a selector.
    Dkim,
    /// The `_dmarc` policy record.
    Dmarc,
}

/// How a sender-domain record looks.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[serde(rename_all = "snake_case")]
pub enum DomainStatus {
    /// Present and sound.
    Ok,
    /// Not published.
    Missing,
    /// Published, but too permissive to protect the domain.
    Weak,
    /// Could not be decided: the lookup failed, or (for DKIM) no selector was given.
    Unknown,
}

/// One result of a sender-domain check. Clients translate it by `code`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
pub struct DomainFinding {
    /// Which record.
    pub record: DomainRecord,
    /// How it looks.
    pub status: DomainStatus,
    /// A fixed code naming the finding, such as `spf_missing`.
    pub code: DomainFindingCode,
}

/// The fixed code of a [`DomainFinding`]. Clients keep one message per code.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[serde(rename_all = "snake_case")]
pub enum DomainFindingCode {
    /// The SPF record is present and strict.
    SpfOk,
    /// No SPF record is published.
    SpfMissing,
    /// The SPF record is too permissive, or there is more than one.
    SpfWeak,
    /// The SPF lookup failed.
    SpfUnknown,
    /// The DKIM key is published.
    DkimOk,
    /// No DKIM key is published under the selector.
    DkimMissing,
    /// The DKIM lookup failed, or no selector was given.
    DkimUnknown,
    /// The DMARC policy quarantines or rejects.
    DmarcOk,
    /// No DMARC record is published.
    DmarcMissing,
    /// The DMARC policy is `none`, absent, or ambiguous.
    DmarcWeak,
    /// The DMARC lookup failed.
    DmarcUnknown,
}

/// Whether `selector` can be a sender-domain check's `dkim_selector`: one DNS label of 1 to
/// 63 ASCII letters, digits, and inner hyphens.
#[must_use]
pub fn is_dkim_selector(selector: &str) -> bool {
    (1..=63).contains(&selector.len())
        && selector
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        && !selector.starts_with('-')
        && !selector.ends_with('-')
}

/// Checks the DNS records of the domain an account sends from.
#[async_trait]
pub trait SenderDomainCheck: Send + Sync {
    /// Looks up SPF, DKIM (under `dkim_selector`, when given), and DMARC for `account`'s
    /// sending domain.
    ///
    /// # Errors
    /// An [`AgentError`] when the check could not run at all, `Validation` for a
    /// `dkim_selector` that fails [`is_dkim_selector`]; a failed lookup is a finding.
    async fn check(
        &self,
        account: &AccountRef,
        dkim_selector: Option<&str>,
    ) -> Result<Vec<DomainFinding>, AgentError>;
}

/// Hands scheduled posts to the platform.
#[async_trait]
pub trait NativeScheduler: Send + Sync {
    /// Moves a natively scheduled post to a new time.
    ///
    /// # Errors
    /// An [`AgentError`] classified by `retry_class`.
    async fn reschedule(
        &self,
        account: &AccountRef,
        receipt: &PublishReceipt,
        at: DateTime<Utc>,
    ) -> Result<PublishReceipt, AgentError>;

    /// Removes a natively scheduled post.
    ///
    /// # Errors
    /// An [`AgentError`] classified by `retry_class`.
    async fn delete(
        &self,
        account: &AccountRef,
        receipt: &PublishReceipt,
    ) -> Result<(), AgentError>;
}
