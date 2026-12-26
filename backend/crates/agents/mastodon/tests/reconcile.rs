//! Settling lost Mastodon answers: matching own posts, known posts, the ten-minute wait, and
//! the unresolvable cases.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::too_many_lines,
    clippy::cloned_ref_to_slice_refs,
    clippy::needless_pass_by_value,
    clippy::map_unwrap_or,
    clippy::assert_is_empty
)]

mod common;

use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};

use async_trait::async_trait;
use chrono::{DateTime, Duration as ChronoDuration, SecondsFormat, Utc};
use common::{Fx, SERVER_DOMAIN, default_account};
use postit_core::{
    AgentError, Clock as _, DeliveryId, EarlierAttempt, MediaAssetId, MediaItem, PostKind,
    PublishMode, PublishOutcome, PublishProgress, PublishRequest, ReconcileOutcome,
    ReconcileRequest, Variant,
};
use serde_json::{Value, json};
use uuid::Uuid;
use wiremock::matchers::{method, path};
use wiremock::{Mock, Request, ResponseTemplate};

struct Progress {
    saved: Mutex<Vec<String>>,
    cancel: AtomicBool,
}

impl Progress {
    fn new() -> Self {
        Self {
            saved: Mutex::new(Vec::new()),
            cancel: AtomicBool::new(false),
        }
    }
}

#[async_trait]
impl PublishProgress for Progress {
    async fn save_container_ref(&self, container_ref: &str) -> Result<(), AgentError> {
        self.saved.lock().unwrap().push(container_ref.to_owned());
        Ok(())
    }

    fn cancel_requested(&self) -> bool {
        self.cancel.load(Ordering::SeqCst)
    }
}

fn id(n: u128) -> DeliveryId {
    DeliveryId::from_uuid(Uuid::from_u128(n))
}

fn variant(text: &str, warning: Option<&str>, attachments: usize) -> Variant {
    let mut options = serde_json::Map::new();
    if let Some(warning) = warning {
        options.insert("content_warning".into(), json!(warning));
    }
    Variant {
        target: default_account(),
        kind: PostKind::Post,
        text: text.to_owned(),
        media: (0..attachments)
            .map(|i| MediaItem {
                asset: MediaAssetId::from_uuid(Uuid::from_u128(9_000 + u128::try_from(i).unwrap())),
                alt_text: None,
            })
            .collect(),
        link: None,
        tags: Vec::new(),
        disclose_ai_generated: false,
        reply_to: None,
        email: None,
        options,
    }
}

fn status_item(
    id: &str,
    created_at: DateTime<Utc>,
    spoiler_text: &str,
    attachments: usize,
    boost: bool,
) -> Value {
    let mut value = json!({
        "id": id,
        "created_at": created_at.to_rfc3339_opts(SecondsFormat::Millis, true),
        "url": format!("https://{SERVER_DOMAIN}/@ann/{id}"),
        "spoiler_text": spoiler_text,
        "media_attachments": (0..attachments)
            .map(|i| json!({"id": format!("a{i}")}))
            .collect::<Vec<_>>(),
        "content": "<p>ignored</p>",
        "reblog": Value::Null,
    });
    if boost {
        value["reblog"] = json!({"id": format!("orig-{id}")});
    }
    value
}

fn reconcile_request<'a>(
    variant: &'a Variant,
    attempted_at: DateTime<Utc>,
    unknown_since: DateTime<Utc>,
    key: DeliveryId,
    known: &'a [String],
) -> ReconcileRequest<'a> {
    ReconcileRequest {
        variant,
        container_ref: None,
        attempted_at,
        unknown_since,
        idempotency_key: key,
        known_posts: known,
    }
}

fn query_param(request: &Request, name: &str) -> Option<String> {
    request
        .url
        .query_pairs()
        .find(|(key, _)| key == name)
        .map(|(_, value)| value.into_owned())
}

async fn mount_list(fx: &Fx, statuses: Vec<Value>) {
    fx.mount_statuses_list_fn(move |_: &Request| {
        ResponseTemplate::new(200).set_body_json(Value::Array(statuses.clone()))
    })
    .await;
}

async fn run_reconcile(
    variant: &Variant,
    attempted_at: DateTime<Utc>,
    unknown_since: DateTime<Utc>,
    known: &[String],
    statuses: Vec<Value>,
    sources: &[(&str, &str, &str)],
) -> (Fx, ReconcileOutcome) {
    let fx = Fx::start().await;
    mount_list(&fx, statuses).await;
    for (id, text, spoiler) in sources {
        fx.mount_status_source(id, text, spoiler).await;
    }
    let outcome = fx
        .client()
        .reconcile(reconcile_request(
            variant,
            attempted_at,
            unknown_since,
            id(1),
            known,
        ))
        .await
        .unwrap();
    (fx, outcome)
}

fn source_paths(requests: &[Request]) -> Vec<String> {
    requests
        .iter()
        .filter(|request| request.url.path().ends_with("/source"))
        .map(|request| request.url.path().to_owned())
        .collect()
}

#[tokio::test]
async fn match_compares_source_warning_and_count() {
    let fx = Fx::start().await;
    let now = fx.ctx.clock.now();
    let attempted_at = now - ChronoDuration::minutes(5);
    let unknown_since = now - ChronoDuration::minutes(10);
    let created = now - ChronoDuration::minutes(4);

    // Trimmed text matches.
    let v = variant("hello", None, 0);
    let (fx, outcome) = run_reconcile(
        &v,
        attempted_at,
        unknown_since,
        &[],
        vec![status_item("101", created, "", 0, false)],
        &[("101", "  hello \n", "")],
    )
    .await;
    let ReconcileOutcome::Found(receipt) = outcome else {
        panic!("{outcome:?}");
    };
    assert_eq!(receipt.remote_id.as_deref(), Some("101"));
    assert_eq!(
        receipt.remote_url.as_ref().map(url::Url::as_str),
        Some(format!("https://{SERVER_DOMAIN}/@ann/101").as_str())
    );
    assert_eq!(fx.all_requests().await.len(), 2);

    // A boost does not match.
    let (fx, outcome) = run_reconcile(
        &v,
        attempted_at,
        unknown_since,
        &[],
        vec![status_item("102", created, "", 0, true)],
        &[],
    )
    .await;
    assert_eq!(outcome, ReconcileOutcome::Absent);
    assert!(source_paths(&fx.all_requests().await).is_empty());

    // Another content warning does not match.
    let warned = variant("hello", Some("cw"), 0);
    let (_, outcome) = run_reconcile(
        &warned,
        attempted_at,
        unknown_since,
        &[],
        vec![status_item("103", created, "other", 0, false)],
        &[("103", "hello", "other")],
    )
    .await;
    assert_eq!(outcome, ReconcileOutcome::Absent);

    // The same content warning does match.
    let (_, outcome) = run_reconcile(
        &warned,
        attempted_at,
        unknown_since,
        &[],
        vec![status_item("104", created, "cw", 0, false)],
        &[("104", "hello", "cw")],
    )
    .await;
    assert_eq!(
        outcome,
        ReconcileOutcome::Found(postit_core::PublishReceipt {
            remote_id: Some("104".to_owned()),
            remote_url: Some(
                url::Url::parse(&format!("https://{SERVER_DOMAIN}/@ann/104")).unwrap()
            ),
            container_ref: None,
            remote_publish_at: None,
        })
    );

    // Another attachment count does not match.
    let (fx, outcome) = run_reconcile(
        &v,
        attempted_at,
        unknown_since,
        &[],
        vec![status_item("105", created, "", 1, false)],
        &[],
    )
    .await;
    assert_eq!(outcome, ReconcileOutcome::Absent);
    assert!(source_paths(&fx.all_requests().await).is_empty());

    // A content warning that became the text matches.
    let warning_only = variant("", Some("spoiler"), 0);
    let (_, outcome) = run_reconcile(
        &warning_only,
        attempted_at,
        unknown_since,
        &[],
        vec![status_item("106", created, "", 0, false)],
        &[("106", "spoiler", "")],
    )
    .await;
    assert!(matches!(outcome, ReconcileOutcome::Found(_)), "{outcome:?}");

    // The untransformed form also matches: empty text, the warning still in spoiler_text.
    // An empty source spoiler_text falls back to the listed status's warning.
    let (_, outcome) = run_reconcile(
        &warning_only,
        attempted_at,
        unknown_since,
        &[],
        vec![status_item("107", created, "spoiler", 0, false)],
        &[("107", "", "")],
    )
    .await;
    assert!(matches!(outcome, ReconcileOutcome::Found(_)), "{outcome:?}");
}

#[tokio::test]
async fn known_post_is_skipped() {
    let fx = Fx::start().await;
    let now = fx.ctx.clock.now();
    let attempted_at = now - ChronoDuration::minutes(5);
    let unknown_since = now - ChronoDuration::minutes(10);

    // In reconcile: the only identical post is another delivery's: no match.
    let known = vec!["201".to_owned()];
    let statuses = vec![status_item(
        "201",
        now - ChronoDuration::minutes(1),
        "",
        0,
        false,
    )];
    let (fx, outcome) = run_reconcile(
        &variant("same", None, 0),
        attempted_at,
        unknown_since,
        &known,
        statuses,
        &[],
    )
    .await;
    assert_eq!(outcome, ReconcileOutcome::Absent);
    assert!(source_paths(&fx.all_requests().await).is_empty());

    // With a second identical post, the second is the match.
    let statuses = vec![
        status_item("201", now - ChronoDuration::minutes(2), "", 0, false),
        status_item("202", now - ChronoDuration::minutes(1), "", 0, false),
    ];
    let (fx, outcome) = run_reconcile(
        &variant("same", None, 0),
        attempted_at,
        unknown_since,
        &known,
        statuses,
        &[("202", "same", "")],
    )
    .await;
    let ReconcileOutcome::Found(receipt) = outcome else {
        panic!("{outcome:?}");
    };
    assert_eq!(receipt.remote_id.as_deref(), Some("202"));
    assert_eq!(
        source_paths(&fx.all_requests().await),
        ["/api/v1/statuses/202/source"]
    );
    let lists = fx.statuses_list_requests().await;
    assert_eq!(lists.len(), 1);
    assert_eq!(query_param(&lists[0], "limit").as_deref(), Some("40"));
    assert_eq!(
        query_param(&lists[0], "exclude_reblogs").as_deref(),
        Some("true")
    );

    // Before a repeat: a known identical post is no match, so it sends.
    let fx = Fx::start().await;
    mount_list(
        &fx,
        vec![status_item(
            "201",
            now - ChronoDuration::minutes(1),
            "",
            0,
            false,
        )],
    )
    .await;
    fx.mount_status_write_status(
        200,
        json!({
            "id": "900",
            "url": format!("https://{SERVER_DOMAIN}/@ann/900"),
        }),
    )
    .await;
    let v = variant("same", None, 0);
    let mut req = PublishRequest {
        variant: &v,
        assets: &[],
        mode: PublishMode::Live,
        native_publish_at: None,
        container_ref: None,
        idempotency_key: id(77),
        formats: &[],
        earlier_attempt: Some(EarlierAttempt {
            started_at: attempted_at,
            risk_accepted: false,
        }),
        known_posts: &known,
    };
    let outcome = fx.client().publish(req, &Progress::new()).await.unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert_eq!(fx.status_write_requests().await.len(), 1);
    assert!(source_paths(&fx.all_requests().await).is_empty());

    // Before a repeat, with a second identical post: found, nothing sent.
    req.idempotency_key = id(78);
    let fx = Fx::start().await;
    mount_list(
        &fx,
        vec![
            status_item("201", now - ChronoDuration::minutes(2), "", 0, false),
            status_item("202", now - ChronoDuration::minutes(1), "", 0, false),
        ],
    )
    .await;
    fx.mount_status_source("202", "same", "").await;
    fx.mount_status_write_status(200, json!({"id": "unused"}))
        .await;
    let outcome = fx.client().publish(req, &Progress::new()).await.unwrap();
    let PublishOutcome::Published(receipt) = outcome else {
        panic!("{outcome:?}");
    };
    assert_eq!(receipt.remote_id.as_deref(), Some("202"));
    assert!(fx.status_write_requests().await.is_empty());
    assert_eq!(
        source_paths(&fx.all_requests().await),
        ["/api/v1/statuses/202/source"]
    );
}

#[tokio::test]
async fn too_early_for_ten_minutes() {
    let fx = Fx::start().await;
    let now = fx.ctx.clock.now();
    let attempted_at = now - ChronoDuration::minutes(25);
    let unknown_since = now - ChronoDuration::minutes(1);

    // No match, unknown for one minute, though the attempt began 25 minutes ago.
    let (_, outcome) = run_reconcile(
        &variant("hello", None, 0),
        attempted_at,
        unknown_since,
        &[],
        Vec::new(),
        &[],
    )
    .await;
    assert_eq!(
        outcome,
        ReconcileOutcome::TooEarly {
            until: unknown_since + ChronoDuration::minutes(10),
        }
    );

    // A post that landed is Found at once.
    let (_, outcome) = run_reconcile(
        &variant("hello", None, 0),
        attempted_at,
        now,
        &[],
        vec![status_item(
            "301",
            now - ChronoDuration::seconds(30),
            "",
            0,
            false,
        )],
        &[("301", "hello", "")],
    )
    .await;
    assert!(matches!(outcome, ReconcileOutcome::Found(_)), "{outcome:?}");
}

#[tokio::test]
async fn absent_after_ten_minutes() {
    let fx = Fx::start().await;
    let now = fx.ctx.clock.now();
    let attempted_at = now - ChronoDuration::minutes(10);
    let unknown_since = now - ChronoDuration::minutes(10);

    // A full page reaching back 2 minutes before attempted_at proves absence in one page.
    let cutoff = attempted_at - ChronoDuration::minutes(2);
    let mut statuses: Vec<Value> = (0..39)
        .map(|i| {
            status_item(
                &format!("{}", 500 - i),
                now - ChronoDuration::minutes(i64::from(i) + 1),
                "",
                0,
                true,
            )
        })
        .collect();
    statuses.push(status_item("400", cutoff, "", 1, false));
    mount_list(&fx, statuses).await;
    let outcome = fx
        .client()
        .reconcile(reconcile_request(
            &variant("hello", None, 0),
            attempted_at,
            unknown_since,
            id(2),
            &[],
        ))
        .await
        .unwrap();
    assert_eq!(outcome, ReconcileOutcome::Absent);
    assert_eq!(fx.statuses_list_requests().await.len(), 1);

    // A short list reaches the account's first post.
    let short = vec![
        status_item("402", now - ChronoDuration::minutes(2), "", 1, false),
        status_item("401", now - ChronoDuration::minutes(1), "", 1, false),
    ];
    let (fx, outcome) = run_reconcile(
        &variant("hello", None, 0),
        attempted_at,
        unknown_since,
        &[],
        short,
        &[],
    )
    .await;
    assert_eq!(outcome, ReconcileOutcome::Absent);
    assert_eq!(fx.statuses_list_requests().await.len(), 1);
}

#[tokio::test]
async fn deleted_candidate_is_skipped() {
    let fx = Fx::start().await;
    let now = fx.ctx.clock.now();
    let attempted_at = now - ChronoDuration::minutes(5);
    let unknown_since = now - ChronoDuration::minutes(10);
    let created = now - ChronoDuration::minutes(4);
    mount_list(&fx, vec![status_item("701", created, "", 0, false)]).await;
    Mock::given(method("GET"))
        .and(path("/api/v1/statuses/701/source"))
        .respond_with(
            ResponseTemplate::new(404).set_body_json(json!({"error": "Record not found"})),
        )
        .mount(&fx.tls.mock)
        .await;
    let outcome = fx
        .client()
        .reconcile(reconcile_request(
            &variant("hello", None, 0),
            attempted_at,
            unknown_since,
            id(2),
            &[],
        ))
        .await
        .unwrap();
    assert_eq!(outcome, ReconcileOutcome::Absent);
    assert_eq!(
        source_paths(&fx.all_requests().await),
        ["/api/v1/statuses/701/source"]
    );
}

#[tokio::test]
async fn two_matches() {
    let fx = Fx::start().await;
    let now = fx.ctx.clock.now();
    let attempted_at = now - ChronoDuration::minutes(2);
    let created = now - ChronoDuration::minutes(1);
    let (_, outcome) = run_reconcile(
        &variant("dup", None, 0),
        attempted_at,
        now,
        &[],
        vec![
            status_item("601", created, "", 0, false),
            status_item("602", created, "", 0, false),
        ],
        &[("601", "dup", ""), ("602", "dup", "")],
    )
    .await;
    assert_eq!(outcome, ReconcileOutcome::Unresolvable);
}

#[tokio::test]
async fn three_full_pages_too_new() {
    let fx = Fx::start().await;
    let now = fx.ctx.clock.now();
    let attempted_at = now - ChronoDuration::minutes(5);
    let created = now - ChronoDuration::minutes(1);
    let page = move |start: u32| -> Vec<Value> {
        (0..40)
            .map(|i| status_item(&format!("{}", start - i), created, "", 1, false))
            .collect()
    };
    fx.mount_statuses_list_fn(move |request: &Request| {
        let statuses = match query_param(request, "max_id").as_deref() {
            None => page(4000),
            Some("3961") => page(3960),
            Some("3921") => page(3920),
            _ => Vec::new(),
        };
        ResponseTemplate::new(200).set_body_json(Value::Array(statuses))
    })
    .await;
    let outcome = fx
        .client()
        .reconcile(reconcile_request(
            &variant("hello", None, 0),
            attempted_at,
            now,
            id(3),
            &[],
        ))
        .await
        .unwrap();
    assert_eq!(outcome, ReconcileOutcome::Unresolvable);
    let lists = fx.statuses_list_requests().await;
    assert_eq!(lists.len(), 3);
    assert_eq!(query_param(&lists[0], "max_id"), None);
    assert_eq!(query_param(&lists[1], "max_id").as_deref(), Some("3961"));
    assert_eq!(query_param(&lists[2], "max_id").as_deref(), Some("3921"));
}
