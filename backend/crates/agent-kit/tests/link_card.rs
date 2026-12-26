//! Link cards: the metadata a page declares, the limits on reading it, and the address policy
//! that keeps private hosts unread.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

use bytes::Bytes;
use postit_agent_kit::link_card;
use postit_config::HttpSettings;
use postit_core::HttpHandles;
use postit_http::testkit::build_test_page_client;
use postit_http::testkit::leak::LogCapture;
use postit_http::{
    AddressPolicy, HttpError, PublicClient, agent_handles, build_client, build_public_client,
    build_web_pages_client, execute_public,
};
use reqwest::Method;
use tokio::io::{AsyncReadExt as _, AsyncWriteExt as _};
use tokio::net::{TcpListener, TcpStream};
use url::Url;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

fn settings() -> HttpSettings {
    HttpSettings {
        connect_timeout: Duration::from_secs(5),
        request_timeout: Duration::from_secs(30),
        user_agent: "postit-agent-kit-test/0".to_owned(),
        extra_ca_files: Vec::new(),
    }
}

fn permissive() -> PublicClient {
    build_public_client(
        &settings(),
        AddressPolicy {
            allow_private: true,
        },
    )
    .unwrap()
}

fn handles_with(web_pages: PublicClient) -> HttpHandles {
    agent_handles(build_client(&settings()).unwrap(), permissive(), web_pages)
}

fn handles() -> HttpHandles {
    handles_with(test_page_client())
}

fn test_page_client() -> PublicClient {
    build_test_page_client(
        &settings(),
        AddressPolicy {
            allow_private: true,
        },
        &[],
        false,
    )
    .unwrap()
}

fn at(server: &MockServer, p: &str) -> Url {
    Url::parse(&format!("{}{p}", server.uri())).unwrap()
}

async fn mount_raw(server: &MockServer, p: &str, body: impl Into<Vec<u8>>, content_type: &str) {
    Mock::given(method("GET"))
        .and(path(p.to_owned()))
        .respond_with(ResponseTemplate::new(200).set_body_raw(body, content_type))
        .mount(server)
        .await;
}

async fn mount_html(server: &MockServer, p: &str, html: &str) {
    mount_raw(server, p, html.as_bytes().to_vec(), "text/html").await;
}

async fn mount_status(server: &MockServer, p: &str, status: u16, body: &str, content_type: &str) {
    Mock::given(method("GET"))
        .and(path(p.to_owned()))
        .respond_with(
            ResponseTemplate::new(status).set_body_raw(body.as_bytes().to_vec(), content_type),
        )
        .mount(server)
        .await;
}

async fn mount_redirect(server: &MockServer, p: &str, location: &str) {
    Mock::given(method("GET"))
        .and(path(p.to_owned()))
        .respond_with(ResponseTemplate::new(302).insert_header("location", location))
        .mount(server)
        .await;
}

#[tokio::test]
async fn title_fallbacks() {
    let server = MockServer::start().await;
    mount_html(
        &server,
        "/og",
        r#"<html><head><meta property="og:title" content="OG title"><meta name="twitter:title" content="Twitter title"><title>Doc title</title></head></html>"#,
    )
    .await;
    mount_html(
        &server,
        "/twitter",
        r#"<html><head><meta name="twitter:title" content="Twitter title"><title>Doc title</title></head></html>"#,
    )
    .await;
    mount_html(
        &server,
        "/title",
        "<html><head><title>  Doc &amp; title\n  </title></head></html>",
    )
    .await;

    let http = handles();
    assert_eq!(
        link_card(&http, &at(&server, "/og")).await.unwrap().title,
        "OG title"
    );
    assert_eq!(
        link_card(&http, &at(&server, "/twitter"))
            .await
            .unwrap()
            .title,
        "Twitter title"
    );
    assert_eq!(
        link_card(&http, &at(&server, "/title"))
            .await
            .unwrap()
            .title,
        "Doc & title"
    );
}

#[tokio::test]
async fn description_fallbacks() {
    let server = MockServer::start().await;
    mount_html(
        &server,
        "/og",
        r#"<html><head><title>T</title><meta property="og:description" content="OG desc"><meta name="twitter:description" content="Twitter desc"><meta name="description" content="Meta desc"></head></html>"#,
    )
    .await;
    mount_html(
        &server,
        "/twitter",
        r#"<html><head><title>T</title><meta name="twitter:description" content="Twitter desc"><meta name="description" content="Meta desc"></head></html>"#,
    )
    .await;
    mount_html(
        &server,
        "/meta",
        r#"<html><head><title>T</title><meta name="description" content="Meta desc"></head></html>"#,
    )
    .await;
    mount_html(
        &server,
        "/none",
        "<html><head><title>T</title></head></html>",
    )
    .await;

    let http = handles();
    assert_eq!(
        link_card(&http, &at(&server, "/og"))
            .await
            .unwrap()
            .description,
        "OG desc"
    );
    assert_eq!(
        link_card(&http, &at(&server, "/twitter"))
            .await
            .unwrap()
            .description,
        "Twitter desc"
    );
    assert_eq!(
        link_card(&http, &at(&server, "/meta"))
            .await
            .unwrap()
            .description,
        "Meta desc"
    );
    assert_eq!(
        link_card(&http, &at(&server, "/none"))
            .await
            .unwrap()
            .description,
        ""
    );
}

#[tokio::test]
async fn picture_fallbacks() {
    const OG: &[u8] = b"og-image-bytes";
    const TW: &[u8] = b"twitter-image-bytes";
    const CARD: &[u8] = b"relative-card-bytes";
    let server = MockServer::start().await;
    mount_raw(&server, "/pic/og.png", OG.to_vec(), "image/png").await;
    mount_raw(&server, "/pic/tw.png", TW.to_vec(), "image/png").await;
    mount_raw(
        &server,
        "/posts/images/card.png",
        CARD.to_vec(),
        "image/png",
    )
    .await;
    mount_html(
        &server,
        "/og",
        &format!(
            r#"<html><head><title>T</title><meta property="og:image" content="{}/pic/og.png"><meta name="twitter:image" content="{}/pic/tw.png"></head></html>"#,
            server.uri(),
            server.uri()
        ),
    )
    .await;
    mount_html(
        &server,
        "/twitter",
        &format!(
            r#"<html><head><title>T</title><meta name="twitter:image" content="{}/pic/tw.png"></head></html>"#,
            server.uri()
        ),
    )
    .await;
    mount_html(
        &server,
        "/posts/123",
        r#"<html><head><title>T</title><meta property="og:image" content="images/card.png"></head></html>"#,
    )
    .await;

    let http = handles();
    let og = link_card(&http, &at(&server, "/og")).await.unwrap();
    assert_eq!(og.picture, Some(Bytes::from_static(OG)));
    let tw = link_card(&http, &at(&server, "/twitter")).await.unwrap();
    assert_eq!(tw.picture, Some(Bytes::from_static(TW)));
    let relative = link_card(&http, &at(&server, "/posts/123")).await.unwrap();
    assert_eq!(relative.picture, Some(Bytes::from_static(CARD)));
}

#[tokio::test]
async fn declared_character_set_is_honored() {
    let server = MockServer::start().await;
    let cp = "<html><head><title>Café “quoted”</title></head></html>";
    let (encoded, _, _) = encoding_rs::WINDOWS_1252.encode(cp);
    mount_raw(
        &server,
        "/cp1252",
        encoded.into_owned(),
        "text/html; charset=windows-1252",
    )
    .await;

    let sjis =
        r#"<html><head><meta charset="shift_jis"><title>日本語の見出し</title></head></html>"#;
    let (encoded, _, _) = encoding_rs::SHIFT_JIS.encode(sjis);
    mount_raw(&server, "/sjis", encoded.into_owned(), "text/html").await;

    let http_equiv = r#"<html><head><meta http-equiv="Content-Type" content="text/html; charset=shift_jis"><title>別の見出し</title></head></html>"#;
    let (encoded, _, _) = encoding_rs::SHIFT_JIS.encode(http_equiv);
    mount_raw(&server, "/http-equiv", encoded.into_owned(), "text/html").await;

    let http = handles();
    assert_eq!(
        link_card(&http, &at(&server, "/cp1252"))
            .await
            .unwrap()
            .title,
        "Café “quoted”"
    );
    assert_eq!(
        link_card(&http, &at(&server, "/sjis")).await.unwrap().title,
        "日本語の見出し"
    );
    assert_eq!(
        link_card(&http, &at(&server, "/http-equiv"))
            .await
            .unwrap()
            .title,
        "別の見出し"
    );
}

#[tokio::test]
async fn text_is_plain_and_trimmed() {
    let server = MockServer::start().await;
    mount_html(
        &server,
        "/plain",
        r#"<html><head><meta property="og:title" content="  Tom &amp; Jerry&#39;s &quot;show&quot;
            &#8212;  fun &lt;3  "><meta property="og:description" content=" line one
            line two   three "></head></html>"#,
    )
    .await;
    let long = format!(
        r#"<html><head><meta property="og:title" content="{}"><meta property="og:description" content="{}"></head></html>"#,
        "a".repeat(350),
        "b".repeat(1_200)
    );
    mount_html(&server, "/long", &long).await;

    let http = handles();
    let plain = link_card(&http, &at(&server, "/plain")).await.unwrap();
    assert_eq!(plain.title, "Tom & Jerry's \"show\" — fun <3");
    assert_eq!(plain.description, "line one line two three");

    let card = link_card(&http, &at(&server, "/long")).await.unwrap();
    assert_eq!(card.title.chars().count(), 300);
    assert_eq!(card.description.chars().count(), 1_000);
    assert!(card.title.chars().all(|c| c == 'a'));
    assert!(card.description.chars().all(|c| c == 'b'));
}

#[tokio::test]
async fn no_card_without_title() {
    let server = MockServer::start().await;
    mount_html(
        &server,
        "/no-title",
        r#"<html><head><title>   </title><meta name="description" content="Only a description"></head></html>"#,
    )
    .await;
    assert!(
        link_card(&handles(), &at(&server, "/no-title"))
            .await
            .is_none()
    );
}

#[tokio::test]
async fn no_card_for_non_html_answer() {
    let server = MockServer::start().await;
    mount_status(
        &server,
        "/json",
        200,
        r"<title>Not html</title>",
        "application/json",
    )
    .await;
    assert!(link_card(&handles(), &at(&server, "/json")).await.is_none());
}

#[tokio::test]
async fn no_card_for_404() {
    let server = MockServer::start().await;
    mount_status(
        &server,
        "/missing",
        404,
        "<title>Missing</title>",
        "text/html",
    )
    .await;
    assert!(
        link_card(&handles(), &at(&server, "/missing"))
            .await
            .is_none()
    );
}

#[tokio::test]
async fn no_card_for_sixth_redirect() {
    let server = MockServer::start().await;
    for i in 0..5 {
        mount_redirect(&server, &format!("/five/{i}"), &format!("/five/{}", i + 1)).await;
    }
    mount_html(&server, "/five/5", "<title>Five redirects</title>").await;
    for i in 0..6 {
        mount_redirect(&server, &format!("/six/{i}"), &format!("/six/{}", i + 1)).await;
    }
    mount_html(&server, "/six/6", "<title>Six redirects</title>").await;

    let http = handles();
    assert_eq!(
        link_card(&http, &at(&server, "/five/0"))
            .await
            .unwrap()
            .title,
        "Five redirects"
    );
    assert!(link_card(&http, &at(&server, "/six/0")).await.is_none());
}

#[tokio::test]
async fn no_card_for_redirect_loop() {
    let server = MockServer::start().await;
    mount_redirect(&server, "/a", "/b").await;
    mount_redirect(&server, "/b", "/a").await;
    assert!(link_card(&handles(), &at(&server, "/a")).await.is_none());
    let hits = server.received_requests().await.unwrap().len();
    assert!(hits <= 6, "redirect loop made {hits} requests");
}

#[tokio::test]
async fn no_card_for_port_8443() {
    let client = build_test_page_client(
        &settings(),
        AddressPolicy {
            allow_private: true,
        },
        &[],
        true,
    )
    .unwrap();
    let url = Url::parse("http://127.0.0.1:8443/page").unwrap();
    let err = execute_public(&client, reqwest::Request::new(Method::GET, url.clone()))
        .await
        .unwrap_err();
    assert!(matches!(err, HttpError::Permanent(_)), "{err:?}");
    assert!(err.to_string().contains("default port"), "{err}");
    assert!(link_card(&handles_with(client), &url).await.is_none());
}

#[tokio::test]
async fn no_card_for_ftp_link() {
    let url = Url::parse("ftp://example.com/file").unwrap();
    assert!(link_card(&handles(), &url).await.is_none());
}

#[tokio::test]
async fn no_card_for_page_taking_over_ten_seconds() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/slow"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_raw("<title>Too late</title>", "text/html")
                .set_delay(Duration::from_secs(11)),
        )
        .mount(&server)
        .await;
    let started = Instant::now();
    assert!(link_card(&handles(), &at(&server, "/slow")).await.is_none());
    assert!(started.elapsed() < Duration::from_secs(14));
}

async fn read_request(socket: &mut TcpStream) -> std::io::Result<()> {
    let mut buf = [0u8; 1024];
    let mut seen = Vec::new();
    loop {
        let n = socket.read(&mut buf).await?;
        if n == 0 {
            return Ok(());
        }
        seen.extend_from_slice(&buf[..n]);
        if seen.windows(4).any(|w| w == b"\r\n\r\n") {
            return Ok(());
        }
    }
}

#[tokio::test]
async fn page_is_read_up_to_one_mebibyte() {
    const CHUNK: usize = 64 * 1024;
    const CHUNKS: usize = 1_024;
    const PAGE_MAX: usize = 1024 * 1024;
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let sent = Arc::new(AtomicUsize::new(0));
    let counted = Arc::clone(&sent);
    tokio::spawn(async move {
        let Ok((mut socket, _)) = listener.accept().await else {
            return;
        };
        if read_request(&mut socket).await.is_err() {
            return;
        }
        let head =
            "HTTP/1.1 200 OK\r\ncontent-type: text/html\r\ntransfer-encoding: chunked\r\n\r\n";
        if socket.write_all(head.as_bytes()).await.is_err() {
            return;
        }
        let mut first = format!(
            "<html><head><title>Early Title</title></head><body>{}",
            "x".repeat(100)
        )
        .into_bytes();
        first.resize(CHUNK, b' ');
        let filler = vec![b'x'; CHUNK];
        for i in 0..CHUNKS {
            let chunk = if i == 0 { &first[..] } else { &filler[..] };
            let frame = format!("{:x}\r\n", chunk.len());
            if socket.write_all(frame.as_bytes()).await.is_err()
                || socket.write_all(chunk).await.is_err()
                || socket.write_all(b"\r\n").await.is_err()
            {
                return;
            }
            counted.fetch_add(chunk.len(), Ordering::SeqCst);
        }
        let _ = socket.write_all(b"0\r\n\r\n").await;
    });

    let url = Url::parse(&format!("http://{addr}/page")).unwrap();
    let card = link_card(&handles(), &url).await.unwrap();
    assert_eq!(card.title, "Early Title");
    let downloaded = sent.load(Ordering::SeqCst);
    assert!(
        downloaded < 8 * PAGE_MAX,
        "the rest was not downloaded: {downloaded} of {}",
        CHUNK * CHUNKS
    );
}

async fn serve_chunked(listener: TcpListener, chunk_size: usize, chunks: usize) {
    let Ok((mut socket, _)) = listener.accept().await else {
        return;
    };
    if read_request(&mut socket).await.is_err() {
        return;
    }
    let head = "HTTP/1.1 200 OK\r\ncontent-type: image/png\r\ntransfer-encoding: chunked\r\n\r\n";
    if socket.write_all(head.as_bytes()).await.is_err() {
        return;
    }
    let chunk = vec![0u8; chunk_size];
    let frame = format!("{chunk_size:x}\r\n");
    for _ in 0..chunks {
        if socket.write_all(frame.as_bytes()).await.is_err()
            || socket.write_all(&chunk).await.is_err()
            || socket.write_all(b"\r\n").await.is_err()
        {
            return;
        }
    }
    let _ = socket.write_all(b"0\r\n\r\n").await;
}

#[tokio::test]
async fn failed_picture_gives_a_card_without_one() {
    let server = MockServer::start().await;
    mount_raw(
        &server,
        "/big.png",
        vec![0u8; 11 * 1024 * 1024],
        "image/png",
    )
    .await;
    Mock::given(method("GET"))
        .and(path("/slow.png"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_raw(b"png".to_vec(), "image/png")
                .set_delay(Duration::from_secs(11)),
        )
        .mount(&server)
        .await;
    mount_status(&server, "/bad.png", 500, "error", "text/plain").await;
    for (name, image) in [
        ("big", "/big.png"),
        ("slow", "/slow.png"),
        ("bad", "/bad.png"),
    ] {
        mount_html(
            &server,
            &format!("/{name}"),
            &format!(
                r#"<html><head><meta property="og:title" content="Card title"><meta property="og:image" content="{image}"></head></html>"#
            ),
        )
        .await;
    }

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let chunked = listener.local_addr().unwrap();
    tokio::spawn(serve_chunked(listener, 64 * 1024, 200));
    mount_html(
        &server,
        "/chunked",
        &format!(
            r#"<html><head><meta property="og:title" content="Card title"><meta property="og:image" content="http://{chunked}/chunked.png"></head></html>"#
        ),
    )
    .await;

    let http = handles();
    for name in ["big", "chunked", "bad", "slow"] {
        let card = link_card(&http, &at(&server, &format!("/{name}")))
            .await
            .unwrap();
        assert_eq!(card.title, "Card title");
        assert!(card.picture.is_none(), "{name}");
    }
}

#[tokio::test]
async fn private_addresses_are_never_read() {
    for allow_private_hosts in [false, true] {
        let user_hosts = build_public_client(
            &settings(),
            AddressPolicy {
                allow_private: allow_private_hosts,
            },
        )
        .unwrap();
        let standard = build_client(&settings()).unwrap();

        // A page on 127.0.0.1 goes through the real strict web-pages client.
        let strict_pages = build_web_pages_client(&settings()).unwrap();
        let direct = agent_handles(standard.clone(), user_hosts.clone(), strict_pages);
        let direct_server = MockServer::start().await;
        mount_html(&direct_server, "/page", "<title>Private page</title>").await;
        assert!(
            link_card(&direct, &at(&direct_server, "/page"))
                .await
                .is_none()
        );
        assert!(direct_server.received_requests().await.unwrap().is_empty());

        // The first page is reached through a test-only resolver entry for a name the policy
        // allows; the redirect target and the picture are both the literal 127.0.0.1.
        let page_server = MockServer::start().await;
        let blocked = MockServer::start().await;
        mount_raw(&blocked, "/pic.png", b"image".to_vec(), "image/png").await;
        let strict = build_test_page_client(
            &settings(),
            AddressPolicy::strict(),
            &[("public.test", *page_server.address())],
            false,
        )
        .unwrap();
        let http = agent_handles(standard, user_hosts, strict);
        let base = format!("http://public.test:{}", page_server.address().port());

        let landing = format!("http://{}/landing", blocked.address());
        Mock::given(method("GET"))
            .and(path("/redirect"))
            .respond_with(ResponseTemplate::new(302).insert_header("location", landing.as_str()))
            .mount(&page_server)
            .await;
        let redirect_url = Url::parse(&format!("{base}/redirect")).unwrap();
        assert!(link_card(&http, &redirect_url).await.is_none());
        assert_eq!(page_server.received_requests().await.unwrap().len(), 1);
        assert!(blocked.received_requests().await.unwrap().is_empty());

        let picture = format!("http://{}/pic.png", blocked.address());
        mount_html(
            &page_server,
            "/picture",
            &format!(
                r#"<html><head><meta property="og:title" content="Card"><meta property="og:image" content="{picture}"></head></html>"#
            ),
        )
        .await;
        let picture_url = Url::parse(&format!("{base}/picture")).unwrap();
        let card = link_card(&http, &picture_url).await.unwrap();
        assert_eq!(card.title, "Card");
        assert!(card.picture.is_none());
        assert!(blocked.received_requests().await.unwrap().is_empty());
    }
}

/// A process-wide log capture: the other tests may hit the same callsites first, and the
/// thread-scoped capture in `LogCapture::install` would then miss them.
fn logs() -> LogCapture {
    static CAPTURE: OnceLock<LogCapture> = OnceLock::new();
    CAPTURE
        .get_or_init(|| {
            let capture = LogCapture::default();
            let subscriber = tracing_subscriber::fmt()
                .with_max_level(tracing::Level::TRACE)
                .with_ansi(false)
                .with_writer(capture.clone())
                .finish();
            let _ = tracing::subscriber::set_global_default(subscriber);
            capture
        })
        .clone()
}

#[tokio::test]
async fn log_has_no_page_content() {
    const TITLE: &str = "PLANTED-TITLE-7f3a";
    const DESC: &str = "PLANTED-DESC-7f3a";
    const BODY: &str = "PLANTED-BODY-7f3a";
    let capture = logs();
    let server = MockServer::start().await;
    mount_html(
        &server,
        "/ok",
        &format!(
            r#"<html><head><meta property="og:title" content="{TITLE}"><meta property="og:description" content="{DESC}"></head><body>{BODY}</body></html>"#
        ),
    )
    .await;
    mount_status(
        &server,
        "/fail",
        200,
        &format!("<html><title>{TITLE}</title>{BODY}</html>"),
        "text/plain",
    )
    .await;
    mount_html(
        &server,
        "/no-title",
        &format!(
            r#"<html><head><meta name="description" content="{DESC}"></head><body>{BODY}</body></html>"#
        ),
    )
    .await;
    mount_status(
        &server,
        "/bad.png",
        500,
        &format!("<html>{BODY}</html>"),
        "text/plain",
    )
    .await;
    mount_html(
        &server,
        "/pic-fail",
        &format!(
            r#"<html><head><meta property="og:title" content="{TITLE}"><meta property="og:description" content="{DESC}"><meta property="og:image" content="/bad.png"></head><body>{BODY}</body></html>"#
        ),
    )
    .await;

    let http = handles();
    let card = link_card(&http, &at(&server, "/ok")).await.unwrap();
    assert_eq!(card.title, TITLE);
    assert_eq!(card.description, DESC);
    assert!(link_card(&http, &at(&server, "/fail")).await.is_none());
    assert!(link_card(&http, &at(&server, "/no-title")).await.is_none());
    let picture_failed = link_card(&http, &at(&server, "/pic-fail")).await.unwrap();
    assert_eq!(picture_failed.title, TITLE);
    assert!(picture_failed.picture.is_none());

    let captured = capture.text();
    for planted in [TITLE, DESC, BODY] {
        assert!(
            !captured.contains(planted),
            "log leaked {planted}:\n{captured}"
        );
    }
    assert!(captured.contains("link card"), "{captured}");
}
