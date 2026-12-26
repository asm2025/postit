//! [`EmailClient`]: the email agent bound to one grant, and its `send_batch`.
//!
//! A batch is sent sequentially on one session. Per recipient:
//!
//! - accepted: `Sent`, with the `Message-ID` as its remote ID;
//! - refused at `RCPT` or `DATA`: classified by [`crate::classify`];
//! - a `421` or a broken connection: the session reopens, at most [`MAX_REOPENS`] times per
//!   batch. A recipient whose message was not yet written is sent once more on the new
//!   session, since the server cannot have accepted it; one lost during or after the message
//!   is `Failed { retryable: true }` and never sent again in the batch. Once the reopens are
//!   spent, every recipient left is `Failed { retryable: true }`;
//! - a 5xx at `MAIL` refuses the sender: `AgentError::Authentication` when nothing in the
//!   batch was accepted, otherwise that recipient and the rest are `Failed { retryable: true }`;
//! - the first [`LEADING_SENDER_REJECTIONS`] recipients all refused with `5.7.x` and nothing
//!   accepted: `AgentError::Authentication`, because the relay is refusing the sender.
//!
//! A failure to open the first session fails the batch as a whole. Reasons are fixed codes,
//! never server text.
//!
//! The client is also the account's [`SenderDomainCheck`], over [`crate::dns`].

use std::collections::HashMap;
use std::sync::Arc;

use async_trait::async_trait;
use lettre::message::header::{HeaderName, HeaderValue};
use lettre::message::{Mailbox, MultiPart};
use lettre::{Address, Message};
use postit_core::{
    AccountInfo, AccountRef, AccountStatus, AgentClient, AgentContext, AgentError, Capability,
    DirectPreview, DirectRecipient, DirectSendOutcome, DirectSendResult, DirectSender, Discovered,
    DiscoveredAccount, DomainFinding, EmailBlock, EmailDocument, FormatSpec, MediaAsset,
    MediaAssetId, MediaError, OptionsSchema, PublishMode, PublishOutcome, PublishProgress,
    PublishReceipt, PublishRequest, ReconcileOutcome, ReconcileRequest, SenderDomainCheck,
    TEST_SEND_ID, Variant, Violation, ViolationCode, is_dkim_selector,
};
use url::Url;
use uuid::Uuid;

use crate::classify::{Classified, classify};
use crate::credentials::{self, Account};
use crate::descriptor::MAX_HTML_BYTES;
use crate::render::{HTML_BLOCK_MAX_BYTES, RenderError, RenderedMail, Sender, Skeleton};
use crate::smtp::SmtpTransport;
use crate::transport::{
    EmailSession, EmailTransport, OutgoingMail, SendFailure, SentMail, TransportError,
};
use crate::{Shared, message};

/// Session reopens allowed per batch after a dropped connection.
pub const MAX_REOPENS: usize = 2;

/// Leading `5.7.x` refusals, with nothing accepted, that mean the relay refuses the sender.
pub const LEADING_SENDER_REJECTIONS: usize = 3;

/// The email agent bound to one grant.
pub struct EmailClient {
    pub(crate) shared: Arc<Shared>,
    pub(crate) ctx: AgentContext,
}

/// The merge values a preview fills in; every other tag shows its fallback.
pub const PREVIEW_MERGE_FIELDS: [(&str, &str); 2] =
    [("first_name", "Alex"), ("last_name", "Rivera")];

/// The address of the sample recipient of a preview. Never contacted.
const PREVIEW_ADDRESS: &str = "preview@example.invalid";

/// The batch error for a session that could not be opened.
pub(crate) fn open_error(err: TransportError) -> AgentError {
    match err {
        TransportError::AddressRejected => AgentError::InvalidCredentials {
            field: Some("host".to_owned()),
            reason: None,
        },
        TransportError::PlainRefused | TransportError::StarttlsMissing => {
            AgentError::InvalidCredentials {
                field: Some("tls".to_owned()),
                reason: None,
            }
        }
        TransportError::Authentication => AgentError::Authentication {
            message: err.to_string(),
            reason: None,
        },
        TransportError::Lookup
        | TransportError::Connect
        | TransportError::Timeout
        | TransportError::Tls
        | TransportError::Protocol
        | TransportError::Closing => AgentError::Transport {
            message: err.to_string(),
        },
    }
}

/// What a recipient's mail failed with before reaching the server.
fn failed(retryable: bool, reason: &str) -> DirectSendOutcome {
    DirectSendOutcome::Failed {
        retryable,
        reason: reason.to_owned(),
    }
}

fn sender_refused() -> AgentError {
    AgentError::Authentication {
        message: "the mail server refused the sender".to_owned(),
        reason: None,
    }
}

/// The violation a render error stands for.
fn render_violation(err: &RenderError) -> Violation {
    match err {
        RenderError::MergeTag { path, .. } | RenderError::MergeTagInUrl { path } => {
            Violation::new(ViolationCode::EmailMergeTagInvalid).at(path.clone())
        }
        RenderError::UrlScheme { path } => Violation::agent_rule(message(
            "link_scheme_not_allowed",
            "Links must start with http, https, mailto, or tel",
        ))
        .at(path.clone()),
        RenderError::ImageMissing { path } => {
            Violation::new(ViolationCode::MediaMissing).at(path.clone())
        }
        RenderError::HtmlTooLarge { path, actual_bytes } => {
            Violation::new(ViolationCode::EmailTooLarge)
                .at(path.clone())
                .param("max_bytes", HTML_BLOCK_MAX_BYTES)
                .param("actual_bytes", *actual_bytes)
        }
        RenderError::HtmlTooDeep { path, max_depth } => Violation::agent_rule(message(
            "html_too_deep",
            "The HTML nests its tags too deeply",
        ))
        .at(path.clone())
        .param("max_depth", *max_depth),
        RenderError::HtmlTooComplex {
            path,
            max_elements,
            max_attributes,
            max_element_attributes,
            max_attribute_bytes,
            max_parse_depth,
        } => Violation::agent_rule(message(
            "html_too_complex",
            "The HTML has too many elements or attributes, or nests them too deeply",
        ))
        .at(path.clone())
        .param("max_elements", *max_elements)
        .param("max_attributes", *max_attributes)
        .param("max_element_attributes", *max_element_attributes)
        .param("max_attribute_bytes", *max_attribute_bytes)
        .param("max_parse_depth", *max_parse_depth),
        RenderError::HtmlSanitizedTooLarge {
            path,
            max_bytes,
            actual_bytes,
        } => Violation::new(ViolationCode::EmailTooLarge)
            .at(path.clone())
            .param("max_bytes", *max_bytes)
            .param("actual_bytes", *actual_bytes),
        RenderError::TooManyMergeTags { max, actual } => Violation::agent_rule(message(
            "merge_tags_too_many",
            "The email has too many merge tags",
        ))
        .at("email")
        .param("max_merge_tags", *max)
        .param("actual_merge_tags", *actual),
        RenderError::PostalAddressMissing => {
            Violation::new(ViolationCode::EmailPostalAddressRequired)
        }
        RenderError::Compile => {
            Violation::agent_rule(message("compile_failed", "The email could not be built"))
                .at("email")
        }
    }
}

impl EmailClient {
    async fn account(&self) -> Result<Account, AgentError> {
        credentials::of_grant(&self.ctx.credentials.credentials().await?)
    }

    pub(crate) fn transport(&self, account: &Account) -> SmtpTransport {
        self.shared.transport(account)
    }

    /// The URL of each image the document embeds, signed for the image TTL, and a violation
    /// for each image it cannot serve.
    fn images(
        &self,
        doc: &EmailDocument,
        assets: &[MediaAsset],
    ) -> (HashMap<MediaAssetId, Url>, Vec<Violation>) {
        let mut urls = HashMap::new();
        let mut violations = Vec::new();
        for (i, block) in doc.blocks.iter().enumerate() {
            let EmailBlock::Image { asset: id, .. } = block else {
                continue;
            };
            if urls.contains_key(id) {
                continue;
            }
            let path = format!("email.blocks[{i}]");
            match assets.iter().find(|a| a.id == *id) {
                None => violations.push(
                    Violation::new(ViolationCode::MediaMissing)
                        .at(path)
                        .param("id", id.to_string()),
                ),
                Some(asset) => {
                    match self
                        .ctx
                        .media_host
                        .public_url(asset, self.shared.config.image_url_ttl)
                    {
                        Ok(url) => {
                            urls.insert(*id, url);
                        }
                        Err(MediaError::NotFound) => violations.push(
                            Violation::new(ViolationCode::MediaMissing)
                                .at(path)
                                .param("id", id.to_string()),
                        ),
                        Err(_) => violations.push(
                            Violation::new(ViolationCode::MediaNotReady)
                                .at(path)
                                .param("id", id.to_string()),
                        ),
                    }
                }
            }
        }
        (urls, violations)
    }

    /// Compiles the document, or [`AgentError::Validation`] with every violation found. A
    /// missing postal address is reported and the rest is still checked.
    async fn compile(
        &self,
        doc: &EmailDocument,
        assets: &[MediaAsset],
        sender: &Sender,
    ) -> Result<Arc<Skeleton>, AgentError> {
        let (skeleton, violations) = self.compile_lenient(doc, assets, sender).await?;
        if violations.is_empty() {
            Ok(skeleton)
        } else {
            Err(AgentError::Validation(violations))
        }
    }

    /// Compiles the document for a preview: a missing postal address is returned beside the
    /// skeleton (compiled with a placeholder line) instead of refusing it, so a sender still
    /// being set up previews. What the renderer refuses is [`AgentError::Validation`] with
    /// every violation found. The compile runs on the blocking pool ([`blocking`]).
    async fn compile_lenient(
        &self,
        doc: &EmailDocument,
        assets: &[MediaAsset],
        sender: &Sender,
    ) -> Result<(Arc<Skeleton>, Vec<Violation>), AgentError> {
        let (images, mut violations) = self.images(doc, assets);
        if !violations.is_empty() {
            return Err(AgentError::Validation(violations));
        }
        let mut checked = sender.clone();
        if !credentials::has_postal_address(sender) {
            violations.push(Violation::new(ViolationCode::EmailPostalAddressRequired));
            "-".clone_into(&mut checked.postal_address);
        }
        let doc = doc.clone();
        match blocking(move || Skeleton::compile(&doc, &images, &checked)).await? {
            Ok(skeleton) => Ok((Arc::new(skeleton), violations)),
            Err(err) => {
                violations.push(render_violation(&err));
                Err(AgentError::Validation(violations))
            }
        }
    }

    /// `email_too_large` when the HTML part with merge tags empty
    /// ([`Skeleton::worst_case_html_bytes`]) would pass [`MAX_HTML_BYTES`]. A send checks each
    /// recipient's own mail in [`outgoing`]. Measuring fills one mail, so it runs on the
    /// blocking pool ([`blocking`]).
    async fn too_large(&self, skeleton: &Arc<Skeleton>) -> Result<Option<Violation>, AgentError> {
        let skeleton = Arc::clone(skeleton);
        let links = Arc::clone(&self.ctx.link_signer);
        let bytes = blocking(move || skeleton.worst_case_html_bytes(links.as_ref())).await?;
        Ok((bytes > MAX_HTML_BYTES).then(|| {
            Violation::new(ViolationCode::EmailTooLarge)
                .at("email")
                .param("max_bytes", MAX_HTML_BYTES)
                .param("actual_bytes", bytes)
        }))
    }

    /// `recipient`'s mail, filled on the blocking pool ([`blocking`]).
    async fn render_for(
        &self,
        skeleton: &Arc<Skeleton>,
        recipient: &DirectRecipient,
        open_tracking: bool,
    ) -> Result<RenderedMail, AgentError> {
        let skeleton = Arc::clone(skeleton);
        let links = Arc::clone(&self.ctx.link_signer);
        let recipient = recipient.clone();
        blocking(move || skeleton.for_recipient(&recipient, links.as_ref(), open_tracking)).await
    }

    fn violations(&self, variant: &Variant) -> Vec<Violation> {
        let mut out = self
            .shared
            .descriptor
            .options_schema
            .validate(&variant.options);
        if variant.email.is_none() {
            out.push(Violation::new(ViolationCode::EmailDocumentRequired).at("email"));
        }
        out
    }

    async fn send_all(
        &self,
        account: &Account,
        skeleton: &Arc<Skeleton>,
        recipients: &[DirectRecipient],
        open_tracking: bool,
    ) -> Result<Vec<DirectSendResult>, AgentError> {
        let transport = self.transport(account);
        let mut session = Some(transport.open().await.map_err(open_error)?);
        let mut reopens = 0;
        let mut batch = Batch::new(recipients.len());
        let mut rest = recipients.iter();
        'batch: while let Some(recipient) = rest.next() {
            let Ok(rendered) = self.render_for(skeleton, recipient, open_tracking).await else {
                // The blocking pool is shutting down: nothing more is sent, and nothing sent
                // so far is lost.
                batch.record(recipient, failed(true, "render_interrupted"));
                batch.fail_rest(rest, "render_interrupted");
                break 'batch;
            };
            let (mail, remote_id) = match outgoing(account, &rendered, recipient) {
                Ok(built) => built,
                Err(reason) => {
                    batch.leading = None;
                    batch.record(recipient, failed(false, reason));
                    continue;
                }
            };
            let mut retried = false;
            loop {
                if session.as_ref().is_none_or(|s| s.is_broken()) {
                    session = None;
                    while session.is_none() && reopens < MAX_REOPENS {
                        reopens += 1;
                        session = transport.open().await.ok();
                    }
                }
                let Some(open) = session.as_mut() else {
                    batch.record(recipient, failed(true, "smtp_connection"));
                    batch.fail_rest(rest, "smtp_connection");
                    break 'batch;
                };
                let sent = open.send(&mail).await;
                match batch.after_send(recipient, sent, &remote_id, retried) {
                    Next::Continue => break,
                    Next::Reopen => {
                        session = None;
                        break;
                    }
                    Next::Retry => {
                        session = None;
                        retried = true;
                    }
                    Next::SenderRefused if batch.accepted == 0 => {
                        close(session).await;
                        return Err(sender_refused());
                    }
                    Next::SenderRefused => {
                        batch.fail_rest(rest, "smtp_not_attempted");
                        break 'batch;
                    }
                }
            }
        }
        close(session).await;
        Ok(batch.results)
    }
}

/// What the batch does after one send.
enum Next {
    /// Go on with the next recipient.
    Continue,
    /// The session is gone: open another before the next recipient.
    Reopen,
    /// The session was lost before the message was written: send it again on a new one.
    Retry,
    /// The relay refuses the sender: stop.
    SenderRefused,
}

/// The results so far, and the state the batch rules read.
struct Batch {
    results: Vec<DirectSendResult>,
    /// Recipients the server accepted.
    accepted: usize,
    /// Leading `5.7.x` refusals, until any other result.
    leading: Option<usize>,
}

impl Batch {
    fn new(capacity: usize) -> Self {
        Self {
            results: Vec::with_capacity(capacity),
            accepted: 0,
            leading: Some(0),
        }
    }

    fn record(&mut self, recipient: &DirectRecipient, outcome: DirectSendOutcome) {
        self.results.push(DirectSendResult {
            send_id: recipient.send_id,
            outcome,
        });
    }

    fn fail_rest(&mut self, rest: std::slice::Iter<'_, DirectRecipient>, reason: &str) {
        for recipient in rest {
            self.record(recipient, failed(true, reason));
        }
    }

    /// Records what one send did and says what comes next. A session lost before the
    /// message was written cannot have delivered it, so the first such loss asks for a retry
    /// (`retried` says whether this was one); a loss during or after the message is final.
    fn after_send(
        &mut self,
        recipient: &DirectRecipient,
        sent: Result<SentMail, SendFailure>,
        remote_id: &str,
        retried: bool,
    ) -> Next {
        let refusal = match sent {
            Ok(SentMail) => {
                self.accepted += 1;
                self.leading = None;
                self.record(
                    recipient,
                    DirectSendOutcome::Sent {
                        remote_id: Some(remote_id.to_owned()),
                    },
                );
                return Next::Continue;
            }
            Err(SendFailure::Connection { error, body_sent }) => {
                self.leading = None;
                if !body_sent && !retried {
                    return Next::Retry;
                }
                let reason = match error {
                    TransportError::Closing => "smtp_421",
                    _ => "smtp_connection",
                };
                self.record(recipient, failed(true, reason));
                return Next::Reopen;
            }
            Err(SendFailure::Unsupported(reason)) => {
                self.leading = None;
                self.record(recipient, failed(false, reason));
                return Next::Continue;
            }
            Err(SendFailure::Refused(refusal)) => refusal,
        };
        let reason = refusal.reason();
        let outcome = match classify(&refusal) {
            Classified::Sender => {
                if self.accepted > 0 {
                    self.record(recipient, failed(true, &reason));
                }
                return Next::SenderRefused;
            }
            Classified::Bounce => DirectSendOutcome::Bounced {
                permanent: true,
                reason,
            },
            Classified::Soft => DirectSendOutcome::Bounced {
                permanent: false,
                reason,
            },
            Classified::Rejected => failed(false, &reason),
        };
        self.leading = self
            .leading
            .filter(|_| refusal.is_sender_policy())
            .map(|count| count + 1);
        self.record(recipient, outcome);
        if self.accepted == 0 && self.leading == Some(LEADING_SENDER_REJECTIONS) {
            return Next::SenderRefused;
        }
        Next::Continue
    }
}

async fn close(session: Option<Box<dyn EmailSession>>) {
    if let Some(mut session) = session {
        session.close().await;
    }
}

/// Runs `work` on tokio's blocking pool: compiling a document or filling it for a recipient
/// can take a large part of a second, which must not hold a runtime worker. A panic in `work`
/// carries on here, as it would have inline.
///
/// # Errors
/// [`AgentError::Canceled`] when the runtime shuts down before `work` runs.
async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> T + Send + 'static,
) -> Result<T, AgentError> {
    match tokio::task::spawn_blocking(work).await {
        Ok(done) => Ok(done),
        Err(err) if err.is_panic() => std::panic::resume_unwind(err.into_panic()),
        Err(_) => Err(AgentError::Canceled),
    }
}

/// The mail for one recipient and its remote ID (the `Message-ID` without brackets), or a
/// fixed reason code when it cannot be built: `email_too_large` when its HTML part, with this
/// recipient's merge values, passes [`MAX_HTML_BYTES`]. This is the authoritative size check:
/// validation measures the document with merge values empty, and a recipient's values can add
/// up to [`MAX_MERGE_TAGS`](crate::MAX_MERGE_TAGS) times 256 characters.
fn outgoing(
    account: &Account,
    rendered: &RenderedMail,
    recipient: &DirectRecipient,
) -> Result<(OutgoingMail, String), &'static str> {
    if rendered.html.len() > MAX_HTML_BYTES {
        return Err("email_too_large");
    }
    let to: Address = recipient
        .address
        .trim()
        .parse()
        .map_err(|_| "address_invalid")?;
    let test = recipient.send_id == TEST_SEND_ID;
    // A test send's ID is fixed, and mail clients drop or thread repeated IDs.
    let local = if test {
        Uuid::now_v7().to_string()
    } else {
        recipient.send_id.to_string()
    };
    let id = format!("{local}@{}", account.from.domain());
    let mut builder = Message::builder()
        .from(Mailbox::new(
            account.from_name.clone(),
            account.from.clone(),
        ))
        .to(Mailbox::new(None, to.clone()))
        .subject(rendered.subject.clone())
        .message_id(Some(format!("<{id}>")));
    if let Some(reply_to) = &account.reply_to {
        builder = builder.reply_to(Mailbox::new(None, reply_to.clone()));
    }
    if !test {
        builder = builder
            .raw_header(HeaderValue::new(
                HeaderName::new_from_ascii_str("List-Unsubscribe"),
                format!("<{}>", rendered.unsubscribe),
            ))
            .raw_header(HeaderValue::new(
                HeaderName::new_from_ascii_str("List-Unsubscribe-Post"),
                "List-Unsubscribe=One-Click".to_owned(),
            ));
    }
    let message = builder
        .multipart(MultiPart::alternative_plain_html(
            rendered.text.clone(),
            rendered.html.clone(),
        ))
        .map_err(|_| "message_invalid")?;
    Ok((
        OutgoingMail {
            from: account.from.clone(),
            to,
            message: message.formatted(),
        },
        id,
    ))
}

#[async_trait]
impl DirectSender for EmailClient {
    async fn send_batch(
        &self,
        _account: &AccountRef,
        recipients: &[DirectRecipient],
        variant: &Variant,
        assets: &[MediaAsset],
    ) -> Result<Vec<DirectSendResult>, AgentError> {
        let violations = self.violations(variant);
        let Some(doc) = variant.email.as_ref().filter(|_| violations.is_empty()) else {
            return Err(AgentError::Validation(violations));
        };
        let account = self.account().await?;
        let skeleton = self.compile(doc, assets, &account.sender).await?;
        if recipients.is_empty() {
            return Ok(Vec::new());
        }
        let open_tracking = variant
            .options
            .get("open_tracking")
            .and_then(serde_json::Value::as_bool)
            .unwrap_or(false);
        self.send_all(&account, &skeleton, recipients, open_tracking)
            .await
    }

    /// The document as a test send renders it (no tracking, the test unsubscribe token),
    /// with sample values for `first_name` and `last_name` and every other tag's fallback.
    /// Rules the document breaks but the renderer accepts are not checked here.
    async fn preview(
        &self,
        _account: &AccountRef,
        variant: &Variant,
        assets: &[MediaAsset],
    ) -> Result<DirectPreview, AgentError> {
        let Some(doc) = &variant.email else {
            return Err(AgentError::Validation(vec![
                Violation::new(ViolationCode::EmailDocumentRequired).at("email"),
            ]));
        };
        let account = self.account().await?;
        let (skeleton, _) = self.compile_lenient(doc, assets, &account.sender).await?;
        let sample = DirectRecipient {
            send_id: TEST_SEND_ID,
            address: PREVIEW_ADDRESS.to_owned(),
            merge_fields: PREVIEW_MERGE_FIELDS
                .iter()
                .map(|(name, value)| ((*name).to_owned(), (*value).to_owned()))
                .collect(),
            locale: doc.language.as_str().to_owned(),
        };
        let mail = self.render_for(&skeleton, &sample, false).await?;
        Ok(DirectPreview {
            subject: mail.subject,
            html: mail.html,
            text: mail.text,
            preheader: mail.preheader,
        })
    }
}

#[async_trait]
impl SenderDomainCheck for EmailClient {
    /// Checks the from address's domain. Nothing is sent and no session is opened.
    async fn check(
        &self,
        _account: &AccountRef,
        dkim_selector: Option<&str>,
    ) -> Result<Vec<DomainFinding>, AgentError> {
        if let Some(selector) = dkim_selector
            && !is_dkim_selector(selector)
        {
            return Err(AgentError::Validation(vec![
                Violation::agent_rule(message(
                    "dkim_selector_invalid",
                    "The DKIM selector must be one DNS label: letters, digits, and hyphens",
                ))
                .at("dkim_selector"),
            ]));
        }
        let account = self.account().await?;
        Ok(crate::dns::check(
            self.shared.txt.as_ref(),
            account.from.domain(),
            dkim_selector,
        )
        .await)
    }
}

#[async_trait]
impl AgentClient for EmailClient {
    async fn account_info(&self, account: &AccountRef) -> Result<AccountInfo, AgentError> {
        let setup = self.account().await?;
        let mut session = self.transport(&setup).open().await.map_err(open_error)?;
        session.close().await;
        Ok(AccountInfo {
            remote_id: account.remote_id.clone(),
            display_name: setup.from_name.unwrap_or_else(|| setup.from.to_string()),
            handle: None,
            avatar_url: None,
            status: AccountStatus::Active,
            formats: None,
        })
    }

    async fn discover_accounts(&self) -> Result<Discovered, AgentError> {
        Ok(discovered(&self.account().await?))
    }

    async fn publish_options(&self, _account: &AccountRef) -> Result<OptionsSchema, AgentError> {
        Ok(self.shared.descriptor.options_schema.clone())
    }

    async fn validate(
        &self,
        variant: &Variant,
        media: &[MediaAsset],
        _formats: &[FormatSpec],
    ) -> Result<Vec<Violation>, AgentError> {
        let mut out = self.violations(variant);
        let Some(doc) = &variant.email else {
            return Ok(out);
        };
        let account = self.account().await?;
        match self.compile(doc, media, &account.sender).await {
            Err(AgentError::Validation(violations)) => out.extend(violations),
            Err(err) => return Err(err),
            Ok(skeleton) => out.extend(self.too_large(&skeleton).await?),
        }
        Ok(out)
    }

    async fn publish(
        &self,
        request: PublishRequest<'_>,
        _progress: &dyn PublishProgress,
    ) -> Result<PublishOutcome, AgentError> {
        // Campaigns go out through `send_batch`; a dry run only says so.
        match request.mode {
            PublishMode::DryRun => Ok(PublishOutcome::Simulated {
                planned: vec!["send the email to each recipient in batches".to_owned()],
            }),
            PublishMode::Live => Err(AgentError::Unsupported {
                capability: Capability::DirectSender,
            }),
        }
    }

    async fn status(
        &self,
        _account: &AccountRef,
        _receipt: &PublishReceipt,
    ) -> Result<PublishOutcome, AgentError> {
        Err(AgentError::Unsupported {
            capability: Capability::DirectSender,
        })
    }

    async fn reconcile(
        &self,
        _request: ReconcileRequest<'_>,
    ) -> Result<ReconcileOutcome, AgentError> {
        Err(AgentError::Unsupported {
            capability: Capability::DirectSender,
        })
    }

    fn direct(&self) -> Option<&dyn DirectSender> {
        Some(self)
    }

    fn domain_check(&self) -> Option<&dyn SenderDomainCheck> {
        Some(self)
    }
}

/// The one account a sending setup reaches: its from address.
pub(crate) fn discovered(account: &Account) -> Discovered {
    let address = account.from.to_string();
    Discovered {
        accounts: vec![DiscoveredAccount {
            display_name: account.from_name.clone().unwrap_or_else(|| address.clone()),
            remote_id: address,
            handle: None,
            avatar_url: None,
            formats: None,
        }],
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use std::collections::BTreeMap;

    use postit_core::{CredentialFields, Credentials, DirectSendId};
    use serde_json::{Map, json};

    use super::*;

    fn account() -> Account {
        let mut plain = Map::new();
        plain.insert("transport".into(), json!("smtp"));
        plain.insert("from_address".into(), json!("news@bakery.example"));
        plain.insert("postal_address".into(), json!("12 Main St"));
        plain.insert("host".into(), json!("127.0.0.1"));
        plain.insert("port".into(), json!(25));
        plain.insert("tls".into(), json!("none"));
        let fields = CredentialFields::from_parts(plain, BTreeMap::new());
        credentials::of_grant(&Credentials::Fields(fields)).unwrap()
    }

    fn mail(html_bytes: usize) -> RenderedMail {
        RenderedMail {
            subject: "News".to_owned(),
            html: "x".repeat(html_bytes),
            text: "x".to_owned(),
            preheader: None,
            unsubscribe: Url::parse("https://u.example/").unwrap(),
        }
    }

    #[test]
    fn a_recipient_mail_over_the_size_limit_is_not_built() {
        let recipient = DirectRecipient {
            send_id: DirectSendId::from_uuid(Uuid::from_u128(1)),
            address: "ada@example.com".to_owned(),
            merge_fields: BTreeMap::new(),
            locale: "en".to_owned(),
        };
        assert!(outgoing(&account(), &mail(MAX_HTML_BYTES), &recipient).is_ok());
        assert_eq!(
            outgoing(&account(), &mail(MAX_HTML_BYTES + 1), &recipient).err(),
            Some("email_too_large")
        );
    }
}
