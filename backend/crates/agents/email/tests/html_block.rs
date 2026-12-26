//! The raw HTML block: sanitized, rendered in its own section, its links tracked, and its
//! merge tags filled where text goes and refused where a URL or CSS goes.

#![allow(clippy::unwrap_used)]

use std::collections::{BTreeMap, HashMap};
use std::fmt::Write as _;
use std::sync::{Arc, Mutex};
use std::thread::ThreadId;
use std::time::Duration;

use postit_agent_email::{EmailAgent, EmailAgentConfig, RenderError, Sender, Skeleton};
use postit_agent_kit::testkit::{FakeLinkSigner, TestContext};
use postit_core::{
    AccountId, AccountRef, Agent, AgentClient, CredentialFields, Credentials, DirectRecipient,
    DirectSendId, EmailBlock, EmailDocument, EmailLanguage, LinkSigner, PlatformId, PostKind,
    TEST_SEND_ID, Variant, Violation, ViolationCode,
};
use serde_json::{Map, json};
use url::Url;
use uuid::Uuid;

/// The raw-input cap, as the plan fixes it.
const CAP: usize = 102_400;

fn sender() -> Sender {
    Sender {
        from_name: "Corner Bakery".to_owned(),
        from_address: "news@bakery.example".to_owned(),
        reply_to: None,
        postal_address: "12 Main St\nSpringfield, IL 62701".to_owned(),
    }
}

fn html(source: &str) -> EmailBlock {
    EmailBlock::Html {
        html: source.to_owned(),
    }
}

fn text(s: &str) -> EmailBlock {
    EmailBlock::Text { text: s.to_owned() }
}

fn doc(blocks: Vec<EmailBlock>) -> EmailDocument {
    EmailDocument {
        subject: "News".to_owned(),
        preheader: None,
        language: EmailLanguage::EnUs,
        blocks,
    }
}

fn send_id() -> DirectSendId {
    DirectSendId::from_uuid(Uuid::from_u128(9))
}

fn recipient(fields: &[(&str, &str)]) -> DirectRecipient {
    DirectRecipient {
        send_id: send_id(),
        address: "sam@example.org".to_owned(),
        merge_fields: fields
            .iter()
            .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
            .collect::<BTreeMap<_, _>>(),
        locale: "en-US".to_owned(),
    }
}

fn try_compile(blocks: Vec<EmailBlock>) -> Result<Skeleton, RenderError> {
    Skeleton::compile(&doc(blocks), &HashMap::new(), &sender())
}

fn compile(blocks: Vec<EmailBlock>) -> Skeleton {
    try_compile(blocks).unwrap()
}

/// The mail a campaign recipient with `fields` gets, links tracked.
fn mail_for(blocks: Vec<EmailBlock>, fields: &[(&str, &str)]) -> postit_agent_email::RenderedMail {
    compile(blocks).for_recipient(&recipient(fields), &FakeLinkSigner, false)
}

fn url(s: &str) -> Url {
    Url::parse(s).unwrap()
}

/// What `validate` says about `blocks`, through a client that never connects.
async fn violations(blocks: Vec<EmailBlock>) -> Vec<Violation> {
    violations_signed(blocks, Arc::new(FakeLinkSigner)).await
}

/// [`violations`], with links signed by `signer`.
async fn violations_signed(blocks: Vec<EmailBlock>, signer: Arc<dyn LinkSigner>) -> Vec<Violation> {
    let agent = EmailAgent::new(EmailAgentConfig {
        allow_private: true,
        image_url_ttl: Duration::from_secs(3600),
        command_timeout: Duration::from_secs(5),
        hello_name: None,
    });
    let mut plain = Map::new();
    plain.insert("transport".into(), json!("smtp"));
    plain.insert("from_name".into(), json!("Corner Bakery"));
    plain.insert("from_address".into(), json!("news@bakery.example"));
    plain.insert(
        "postal_address".into(),
        json!("12 Main St\nSpringfield, IL 62701"),
    );
    plain.insert("host".into(), json!("127.0.0.1"));
    plain.insert("port".into(), json!(25));
    plain.insert("tls".into(), json!("none"));
    let fields = CredentialFields::from_parts(plain, BTreeMap::new());
    let ctx = TestContext::new().with_credentials(Credentials::Fields(fields));
    let mut context = ctx.agent_context(json!({}));
    context.link_signer = signer;
    let client: Box<dyn AgentClient> = agent.create_client(context).unwrap();
    let target = AccountRef {
        platform: PlatformId::new("email").unwrap(),
        account: AccountId::from_uuid(Uuid::from_u128(1)),
        remote_id: "news@bakery.example".to_owned(),
    };
    let variant = Variant {
        target,
        kind: PostKind::Post,
        text: String::new(),
        media: Vec::new(),
        link: None,
        tags: Vec::new(),
        disclose_ai_generated: false,
        reply_to: None,
        email: Some(doc(blocks)),
        options: Map::new(),
    };
    client.validate(&variant, &[], &[]).await.unwrap()
}

/// The part of `haystack` between the first `from` and the next `to` after it.
fn between<'a>(haystack: &'a str, from: &str, to: &str) -> &'a str {
    let start = haystack.find(from).unwrap() + from.len();
    let end = start + haystack[start..].find(to).unwrap();
    &haystack[start..end]
}

#[test]
fn html_block_strips_scripts_handlers_forms_and_frames() {
    let mail = mail_for(
        vec![html(
            "<p onclick=\"steal()\" onmouseover=\"steal()\">Hello there</p>\
             <script>alert('x1')</script>\
             <form action=\"https://evil.example/f\"><input name=\"card\">Card</form>\
             <iframe src=\"https://evil.example/frame\">framed</iframe>\
             <object data=\"https://evil.example/o\"></object>\
             <embed src=\"https://evil.example/e\">\
             <style>@import url(https://evil.example/s.css);</style>\
             <p>End</p>",
        )],
        &[],
    );
    for part in [&mail.html, &mail.text] {
        assert!(part.contains("Hello there"), "{part}");
        assert!(part.contains("End"), "{part}");
        for gone in [
            "onclick",
            "onmouseover",
            "steal()",
            "alert('x1')",
            "<form",
            "<input",
            "<iframe",
            "framed",
            "<object",
            "<embed",
            "evil.example",
            "@import",
        ] {
            assert!(!part.contains(gone), "{gone} in {part}");
        }
    }
}

#[test]
fn html_block_drops_javascript_and_data_urls() {
    let mail = mail_for(
        vec![html(
            "<p><a href=\"javascript:alert(1)\">Click me</a> \
             <a href=\"data:text/html,hi\">Data link</a> \
             <a href=\"/relative/path\">Relative</a></p>\
             <img src=\"data:image/png;base64,AAAA\" alt=\"Inline\">",
        )],
        &[],
    );
    for part in [&mail.html, &mail.text] {
        // The link text stays; the `href` goes.
        assert!(part.contains("Click me"), "{part}");
        assert!(part.contains("Data link"), "{part}");
        assert!(part.contains("Relative"), "{part}");
        for gone in ["javascript:", "data:text", "data:image", "/relative/path"] {
            assert!(!part.contains(gone), "{gone} in {part}");
        }
    }
}

#[test]
fn html_block_drops_http_images_and_style_urls() {
    let mail = mail_for(
        vec![html(
            "<img src=\"http://img.example/plain.png\" alt=\"Plain\">\
             <img src=\"https://img.example/safe.png\" alt=\"Safe\">\
             <div style=\"background:url(http://bg.example/a.png);color:red\">Styled</div>\
             <div style=\"background-image:u\\72 l(https://esc.example/b.png)\">Escaped</div>\
             <div style=\"width:expression(alert(1))\">Expr</div>\
             <div style=\"behavior:url(x.htc)\">Behave</div>\
             <div style=\"font-family:'/*';background:url(http://quote.example/p.png)\">Quoted</div>\
             <div style=\"content:'/*';background:url(http://pair.example/p.png);content:'*/'\">\
             Paired</div>\
             <img src=\"https://img.example/a b.png\" alt=\"Spaced\">\
             <p style=\"color:blue\">Kept</p>",
        )],
        &[],
    );
    let out = &mail.html;
    assert!(!out.contains("http://img.example"), "{out}");
    // An image whose `src` went is dropped whole, not left without one.
    assert!(!out.contains("Plain"), "{out}");
    assert!(!out.contains("<img alt"), "{out}");
    // A kept `src` is written as parsed.
    assert!(
        out.contains("src=\"https://img.example/a%20b.png\""),
        "{out}"
    );
    assert!(
        out.contains("src=\"https://img.example/safe.png\""),
        "{out}"
    );
    for gone in [
        "bg.example",
        "esc.example",
        "expression(",
        "behavior:",
        "x.htc",
        "quote.example",
        "pair.example",
    ] {
        assert!(!out.contains(gone), "{gone} in {out}");
    }
    assert!(out.contains("style=\"color:blue\""), "{out}");
    for kept in [
        "Styled", "Escaped", "Expr", "Behave", "Quoted", "Paired", "Kept",
    ] {
        assert!(out.contains(kept), "{kept} in {out}");
    }
}

#[test]
fn html_block_keeps_tables_and_inline_styles() {
    let mail = mail_for(
        vec![html(
            "<table width=\"100%\" cellpadding=\"4\" cellspacing=\"0\" border=\"0\" \
             style=\"border:1px solid #cccccc\"><tr>\
             <td bgcolor=\"#eeeeee\" align=\"center\" valign=\"top\" colspan=\"2\">\
             <strong>Sale</strong> <em>today</em></td></tr></table>\
             <h2 style=\"font-size:20px\">Menu</h2><ul><li>Rye</li><li>Sourdough</li></ul>\
             <center><font style=\"color:#333333\">Centered</font></center>",
        )],
        &[],
    );
    let out = &mail.html;
    for kept in [
        "<table",
        "width=\"100%\"",
        "cellpadding=\"4\"",
        "cellspacing=\"0\"",
        "style=\"border:1px solid #cccccc\"",
        "bgcolor=\"#eeeeee\"",
        "align=\"center\"",
        "valign=\"top\"",
        "colspan=\"2\"",
        "<strong>Sale</strong>",
        "<em>today</em>",
        "<h2 style=\"font-size:20px\">Menu</h2>",
        "<li>Sourdough</li>",
        "<center>",
        "<font style=\"color:#333333\">Centered</font>",
    ] {
        assert!(out.contains(kept), "{kept} in {out}");
    }
}

#[test]
fn html_block_links_are_click_tracked() {
    let blocks = || {
        vec![html(
            "<p>Visit <a href=\"https://shop.example/sale?a=1&amp;b=2\">our sale</a> or \
             <a href=\"mailto:hi@shop.example\">write</a>.</p>",
        )]
    };
    let destination = url("https://shop.example/sale?a=1&b=2");
    let click = FakeLinkSigner.click_url(send_id(), &destination);
    let escaped = click.as_str().replace('&', "&amp;");

    let campaign = mail_for(blocks(), &[]);
    assert!(
        campaign.html.contains(&format!("href=\"{escaped}\"")),
        "{}",
        campaign.html
    );
    assert!(!campaign.html.contains("href=\"https://shop.example"));
    assert!(campaign.text.contains(click.as_str()), "{}", campaign.text);
    assert!(!campaign.text.contains("https://shop.example/sale"));
    // Other schemes are never rewritten.
    assert!(campaign.html.contains("href=\"mailto:hi@shop.example\""));
    assert!(campaign.text.contains("mailto:hi@shop.example"));

    let mut tester = recipient(&[]);
    tester.send_id = TEST_SEND_ID;
    let test = compile(blocks()).for_recipient(&tester, &FakeLinkSigner, true);
    assert!(
        test.html
            .contains("href=\"https://shop.example/sale?a=1&amp;b=2\""),
        "{}",
        test.html
    );
    assert!(test.text.contains("https://shop.example/sale?a=1&b=2"));
    for part in [&test.html, &test.text] {
        assert!(!part.contains("links.test/click"), "{part}");
    }
}

#[tokio::test]
async fn html_block_merge_tag_in_url_or_style_is_refused() {
    for source in [
        "<a href=\"https://x.example/{{first_name}}\">a</a>",
        "<a href=\"https://x.example/?q={{first_name}}\">a</a>",
        "<a href=\"https://x.example/%7B%7Bfirst_name%7D%7D\">a</a>",
        "<a href=\"https://x.example/?q=%7b{first_name}}\">a</a>",
        "<img src=\"https://x.example/{{first_name}}.png\" alt=\"\">",
        "<img src=\"https://x.example/%7B%7Bid%7D%7D.png\" alt=\"\">",
        "<p style=\"color:{{color}}\">x</p>",
        "<p style=\"color:%7B%7Bcolor%7D%7D\">x</p>",
    ] {
        let blocks = || vec![text("Hi"), html(source)];
        assert_eq!(
            try_compile(blocks()).unwrap_err(),
            RenderError::MergeTagInUrl {
                path: "email.blocks[1].html".to_owned()
            },
            "{source}"
        );
        let found = violations(blocks()).await;
        assert_eq!(found.len(), 1, "{source}: {found:?}");
        assert_eq!(
            found[0].code,
            ViolationCode::EmailMergeTagInvalid,
            "{source}"
        );
        assert_eq!(found[0].path.as_deref(), Some("email.blocks[1].html"));
    }
    // A merge tag that does not parse is refused at the block too.
    let found = violations(vec![html("<p>Hi {{first_name</p>")]).await;
    assert_eq!(found.len(), 1, "{found:?}");
    assert_eq!(found[0].code, ViolationCode::EmailMergeTagInvalid);
    assert_eq!(found[0].path.as_deref(), Some("email.blocks[0].html"));
}

#[test]
fn html_block_merge_tag_in_text_and_alt_is_filled() {
    let blocks = || {
        vec![html(
            "<p>Hi {{first_name|there}}, {{last_name}}</p>\
             <img src=\"https://img.example/a.png\" alt=\"For {{first_name}}\" \
             title=\"{{last_name|you}}\">",
        )]
    };
    let mail = mail_for(blocks(), &[("first_name", "Sam"), ("last_name", "Lee")]);
    assert!(mail.html.contains("Hi Sam, Lee"), "{}", mail.html);
    assert!(mail.html.contains("alt=\"For Sam\""), "{}", mail.html);
    assert!(mail.html.contains("title=\"Lee\""), "{}", mail.html);
    assert!(mail.text.contains("Hi Sam, Lee"), "{}", mail.text);
    assert!(!mail.html.contains("{{"), "{}", mail.html);
    assert!(!mail.text.contains("{{"), "{}", mail.text);

    // A contact's value is text: escaped in the HTML part, never markup.
    let hostile = mail_for(blocks(), &[("first_name", "<b>\"x\"</b>")]);
    assert!(
        hostile.html.contains("Hi &lt;b&gt;&quot;x&quot;&lt;/b&gt;"),
        "{}",
        hostile.html
    );
    assert!(
        hostile
            .html
            .contains("alt=\"For &lt;b&gt;&quot;x&quot;&lt;/b&gt;\"")
    );
    assert!(hostile.text.contains("Hi <b>\"x\"</b>"));
}

#[test]
fn html_block_fallback_is_not_escaped_twice() {
    for source in [
        "<p>Hi {{first_name|Tom & Jerry}}</p>",
        "<p>Hi {{first_name|Tom &amp; Jerry}}</p>",
    ] {
        let mail = mail_for(vec![html(source)], &[]);
        assert!(mail.html.contains("Hi Tom &amp; Jerry"), "{}", mail.html);
        assert!(!mail.html.contains("&amp;amp;"), "{}", mail.html);
        assert!(mail.text.contains("Hi Tom & Jerry"), "{}", mail.text);
    }
}

#[test]
fn html_block_plain_text_is_derived() {
    let words = "fresh bread and warm rolls every single morning ".repeat(12);
    let source = format!(
        "<h1>Weekly news</h1>\
         <p>{words}for you, {{{{first_name|my dear and loyal friend}}}}, \
         see <a href=\"https://bakery.example/a/very/long/path/that/goes/on/and/on?x=1\">\
         the full menu with every loaf we bake</a> today.</p>\
         <table><tr><td>Rye</td><td>Sourdough</td></tr></table>\
         <script>hidden()</script>"
    );
    let mail = mail_for(vec![text("Before"), html(&source), text("After")], &[]);
    let t = &mail.text;
    assert!(t.starts_with("Before\n\n"), "{t}");
    assert!(t.contains("Weekly news"), "{t}");
    // No line wrap splits the paragraph, the merge tag's value, or a link.
    let sentence = format!("{words}for you, my dear and loyal friend, see");
    assert!(t.contains(&sentence), "{t}");
    let click = FakeLinkSigner.click_url(
        send_id(),
        &url("https://bakery.example/a/very/long/path/that/goes/on/and/on?x=1"),
    );
    assert!(t.contains(click.as_str()), "{t}");
    assert!(t.contains("the full menu with every loaf we bake"), "{t}");
    assert!(t.contains("Rye") && t.contains("Sourdough"), "{t}");
    assert!(!t.contains("hidden()"), "{t}");
    assert!(!t.contains('<'), "{t}");
    assert!(t.contains("\n\nAfter\n\n"), "{t}");
}

#[tokio::test]
async fn html_block_raw_input_over_cap_is_refused_before_sanitizing() {
    // A 2 MB paste, holding a merge tag in a URL the sanitizer would also refuse: the size is
    // what is reported, so the sanitizer never ran.
    let source = format!(
        "<a href=\"https://x.example/{{{{id}}}}\">a</a><p>{}</p>",
        "a".repeat(2 * 1024 * 1024)
    );
    let raw = source.len();
    assert_eq!(
        try_compile(vec![html(&source)]).unwrap_err(),
        RenderError::HtmlTooLarge {
            path: "email.blocks[0].html".to_owned(),
            actual_bytes: raw,
        }
    );
    let found = violations(vec![html(&source)]).await;
    assert_eq!(found.len(), 1, "{found:?}");
    assert_eq!(found[0].code, ViolationCode::EmailTooLarge);
    assert_eq!(found[0].path.as_deref(), Some("email.blocks[0].html"));
    assert_eq!(found[0].params["max_bytes"], json!(CAP));
    assert_eq!(found[0].params["actual_bytes"], json!(raw));

    // At the cap exactly, the block is read.
    let at_cap = format!("<p>{}</p>", "a".repeat(CAP - 7));
    assert_eq!(at_cap.len(), CAP);
    assert!(try_compile(vec![html(&at_cap)]).is_ok());
}

#[tokio::test]
async fn html_block_counts_toward_the_size_limit() {
    // 90 KB of text whose `<` each grow to `&lt;`: under the raw cap, past it once rendered.
    let body = "x < y ".repeat(90 * 1024 / 6);
    let source = format!("<p>{body}</p>");
    assert!(source.len() < CAP);
    let found = violations(vec![html(&source)]).await;
    assert_eq!(found.len(), 1, "{found:?}");
    assert_eq!(found[0].code, ViolationCode::EmailTooLarge);
    assert_eq!(found[0].path.as_deref(), Some("email"));
    assert!(found[0].params["actual_bytes"].as_u64().unwrap() > 100 * 1024);
}

#[test]
fn html_block_sits_in_its_own_section() {
    // A section is a `max-width:600px` box in the compiled HTML.
    let section = "max-width:600px";
    let plain = mail_for(vec![text("Before"), text("After")], &[]).html;
    assert!(!between(&plain, "Before", "After").contains(section));

    let mixed = mail_for(
        vec![text("Before"), html("<p>Middle</p>"), text("After")],
        &[],
    )
    .html;
    assert!(
        between(&mixed, "Before", "Middle").contains(section),
        "{mixed}"
    );
    assert!(
        between(&mixed, "Middle", "After").contains(section),
        "{mixed}"
    );
    // The section has the body's white background.
    let opening = between(&mixed, "Before", "Middle");
    assert!(opening.contains("background:#ffffff"), "{opening}");
}

#[test]
fn void_elements_and_entities_compile() {
    let mail = mail_for(
        vec![html(
            "<p>a<br>b&nbsp;c &copy; d</p>\
             <img src=\"https://img.example/a.png\" alt=\"x\" width=\"100\"><hr>\
             <p>e<br/>f</p>",
        )],
        &[],
    );
    let out = &mail.html;
    assert!(out.contains("a<br"), "{out}");
    assert!(
        out.contains("b&nbsp;c") || out.contains("b\u{a0}c"),
        "{out}"
    );
    assert!(
        out.contains("\u{a9} d") || out.contains("&copy; d"),
        "{out}"
    );
    assert!(out.contains("src=\"https://img.example/a.png\""), "{out}");
    assert!(out.contains("<hr"), "{out}");
    assert!(out.contains("e<br"), "{out}");
}

#[test]
fn footer_and_unsubscribe_still_added_after_html_block() {
    let r = recipient(&[]);
    let mail = mail_for(
        vec![html(
            "<p>Body</p></td></tr></table></div></body></html>\
             <!-- <p>hidden -->\
             <p>Tail</p>",
        )],
        &[],
    );
    let unsub = FakeLinkSigner.unsubscribe_url(&r, EmailLanguage::EnUs);
    assert_eq!(mail.unsubscribe, unsub);
    assert!(
        mail.html.contains(&format!("href=\"{unsub}\"")),
        "{}",
        mail.html
    );
    assert!(mail.html.contains("12 Main St<br />Springfield, IL 62701"));
    assert!(mail.html.contains(">Unsubscribe<"));
    assert!(mail.html.find("Tail").unwrap() < mail.html.find("12 Main St").unwrap());
    assert!(!mail.html.contains("hidden"));
    assert!(mail.text.contains("12 Main St\nSpringfield, IL 62701"));
    assert!(mail.text.contains(&format!("Unsubscribe: {unsub}")));
}

#[test]
fn unclosed_tags_are_balanced() {
    let mail = mail_for(
        vec![
            html("<table><tr><td><b>Open"),
            html("<div><p>Second <i>half"),
            text("After"),
        ],
        &[],
    );
    let out = &mail.html;
    assert!(
        out.contains("<b>Open</b></td></tr></tbody></table>"),
        "{out}"
    );
    assert!(out.contains("<i>half</i></p></div>"), "{out}");
    assert!(out.contains("After"), "{out}");
    assert!(out.contains(">Unsubscribe<"), "{out}");
}

#[test]
fn document_text_cannot_forge_a_sentinel_through_html() {
    // Lookalikes of the renderer's sentinels, in text, in an attribute, and in a link.
    let forged = "zk0123456789abcdef_0_";
    let source = format!(
        "<p>{forged} and zk0123456789abcdef_1_ for {{{{first_name}}}}</p>\
         <img src=\"https://img.example/{forged}.png\" alt=\"{forged}\">\
         <a href=\"https://shop.example/{forged}\">{forged}</a>"
    );
    let mail = mail_for(vec![html(&source)], &[("first_name", "Sam")]);
    let out = &mail.html;
    assert!(
        out.contains(&format!("{forged} and zk0123456789abcdef_1_ for Sam")),
        "{out}"
    );
    assert!(out.contains(&format!("alt=\"{forged}\"")), "{out}");
    assert!(
        out.contains(&format!("src=\"https://img.example/{forged}.png\"")),
        "{out}"
    );
    let click =
        FakeLinkSigner.click_url(send_id(), &url(&format!("https://shop.example/{forged}")));
    assert!(out.contains(&click.as_str().replace('&', "&amp;")), "{out}");
    assert!(
        mail.text
            .contains(&format!("{forged} and zk0123456789abcdef_1_ for Sam")),
        "{}",
        mail.text
    );
}

/// The tag depth a raw HTML block may reach, as the renderer fixes it.
const MAX_DEPTH: usize = 64;

#[tokio::test]
async fn html_block_deep_nesting_is_refused_not_a_crash() {
    // Deep enough to overflow a recursive renderer's stack, yet under the parse's own depth
    // limit, so the cap on the sanitized markup refuses them.
    for source in [
        "<b>".repeat(200),
        "<div>".repeat(PARSE_DEPTH),
        // Four levels each: the parser adds the `tbody`.
        format!("{}x", "<table><tr><td>".repeat(60)),
    ] {
        let blocks = || vec![text("Hi"), html(&source)];
        assert_eq!(
            try_compile(blocks()).unwrap_err(),
            RenderError::HtmlTooDeep {
                path: "email.blocks[1].html".to_owned(),
                max_depth: MAX_DEPTH,
            }
        );
        let found = violations(blocks()).await;
        assert_eq!(found.len(), 1, "{found:?}");
        assert_eq!(found[0].code, ViolationCode::AgentRule);
        assert_eq!(found[0].path.as_deref(), Some("email.blocks[1].html"));
        assert_eq!(found[0].params["max_depth"], json!(MAX_DEPTH));
        assert!(
            found[0].params["message"]["key"]
                .as_str()
                .unwrap()
                .ends_with("html_too_deep"),
            "{found:?}"
        );
    }
}

#[test]
fn html_block_nesting_at_the_limit_renders() {
    let at_limit = format!(
        "{}Deep{}",
        "<div>".repeat(MAX_DEPTH),
        "</div>".repeat(MAX_DEPTH)
    );
    let mail = mail_for(vec![html(&at_limit)], &[]);
    assert!(mail.html.contains("Deep"), "{}", mail.html);
    assert!(mail.text.contains("Deep"), "{}", mail.text);
    // Void elements open nothing, so they never count.
    let with_voids = format!(
        "{}<br><hr><img src=\"https://img.example/a.png\" alt=\"\">",
        "<div>".repeat(MAX_DEPTH)
    );
    assert!(try_compile(vec![html(&with_voids)]).is_ok());

    let over = format!("{}Deep", "<div>".repeat(MAX_DEPTH + 1));
    assert!(matches!(
        try_compile(vec![html(&over)]),
        Err(RenderError::HtmlTooDeep { .. })
    ));
}

/// The parse's limits, as the renderer fixes them.
const MAX_ELEMENTS: usize = 50_000;
const MAX_ATTRIBUTES: usize = 500_000;
const MAX_ATTRIBUTE_BYTES: usize = 1_000_000;
const PARSE_DEPTH: usize = 256;
const MAX_ELEMENT_ATTRIBUTES: usize = 1_000;
/// The most sanitized markup one block may make: three times the rendered size limit.
const MAX_SANITIZED_BYTES: usize = 3 * CAP;

/// A loose bound on the time a refusal, or an accepted input built to be costly, takes in a
/// test build.
const QUICK: Duration = Duration::from_secs(2);

/// `unit` repeated to fill the raw-input cap after `head`.
fn fill(head: &str, unit: &str) -> String {
    let mut s = head.to_owned();
    while s.len() + unit.len() <= CAP {
        s.push_str(unit);
    }
    s
}

/// `unit(i)` for `i` from 0, to fill the raw-input cap after `head`.
fn fill_with(head: &str, unit: impl Fn(usize) -> String) -> String {
    let mut s = head.to_owned();
    for i in 0.. {
        let next = unit(i);
        if s.len() + next.len() > CAP {
            break;
        }
        s.push_str(&next);
    }
    s
}

/// `count` distinct `b` elements, each with `attributes` more.
fn bold(count: usize, attributes: usize, extra: &str) -> String {
    let attributes = (0..attributes).fold(String::new(), |mut s, i| {
        let _ = write!(s, " a{i}");
        s
    });
    (0..count).fold(String::new(), |mut s, i| {
        let _ = write!(s, "<b{attributes}{extra} id={i}>");
        s
    })
}

/// Asserts `source` is refused for the parse's work, quickly.
fn assert_too_complex(source: &str) {
    assert!(source.len() <= CAP, "{}", source.len());
    let started = std::time::Instant::now();
    let result = try_compile(vec![html(source)]);
    let took = started.elapsed();
    assert!(
        matches!(result, Err(RenderError::HtmlTooComplex { .. })),
        "{:?} for {}",
        result.map(|_| ()),
        &source[..60]
    );
    assert!(took < QUICK, "took {took:?} for {}", &source[..60]);
}

/// Asserts the parse's limits let `source` through, and that compiling it is quick whatever
/// the sanitizer and the depth cap make of it.
fn assert_not_too_complex(source: &str) {
    assert!(source.len() <= CAP, "{}", source.len());
    let started = std::time::Instant::now();
    let result = try_compile(vec![html(source)]);
    let took = started.elapsed();
    assert!(
        !matches!(result, Err(RenderError::HtmlTooComplex { .. })),
        "refused {}",
        &source[..60]
    );
    assert!(took < QUICK, "took {took:?} for {}", &source[..60]);
}

#[tokio::test]
async fn html_block_deep_or_wide_parses_are_refused_before_sanitizing() {
    // However the parser nests what it reads: deep, rebuilt, foreign, or after a broken comment.
    for source in [
        "<div>".repeat(20_000),
        "<b>".repeat(9_000),
        fill("", "<span><li><dd></span>"),
        fill("", "<b><li><dd></b>"),
        fill("", "<b><i></b>"),
        fill("", "<b><div></b>"),
        fill("", "<div-x>"),
        fill("<svg>", "<area>"),
        fill("<svg>", "<g>"),
        fill("<!-->", "<div>"),
        fill("", "<table><tr><td>"),
        fill("", "<template>"),
    ] {
        assert_too_complex(&source);
    }
    let found = violations(vec![html(&"<div>".repeat(20_000))]).await;
    assert_eq!(found.len(), 1, "{found:?}");
    let found = &found[0];
    assert_eq!(found.code, ViolationCode::AgentRule);
    assert_eq!(found.path.as_deref(), Some("email.blocks[0].html"));
    assert_eq!(found.params["max_elements"], json!(MAX_ELEMENTS));
    assert_eq!(found.params["max_attributes"], json!(MAX_ATTRIBUTES));
    assert_eq!(
        found.params["max_attribute_bytes"],
        json!(MAX_ATTRIBUTE_BYTES)
    );
    assert_eq!(found.params["max_parse_depth"], json!(PARSE_DEPTH));
    assert!(found.params.get("max_depth").is_none(), "{found:?}");
    assert!(
        found.params["message"]["key"]
            .as_str()
            .unwrap()
            .ends_with("html_too_complex"),
        "{found:?}"
    );
}

#[test]
fn html_block_tags_in_comments_and_attributes_are_not_elements() {
    let divs = "<div>".repeat(20_000);
    assert_not_too_complex(&format!("<!-- {divs} -->"));
    assert_not_too_complex(&format!("<p title=\"{divs}\">x</p>"));
}

#[test]
fn html_block_formatting_left_open_before_many_tags_is_refused() {
    // Each formatting element left open is reopened in every later paragraph: eight before
    // 25,000 paragraphs would make 200,000 elements.
    assert_too_complex(&fill(&format!("<p>{}</p>", bold(8, 0, "")), "<p>x"));
    assert_too_complex(&fill(&format!("<p>{}</p>", bold(32, 0, "")), "<p>x"));
    assert_too_complex(&format!(
        "<p>{}</p>{}",
        bold(2_000, 0, ""),
        "<p>x</p>".repeat(2_000)
    ));
    // End tags in a comment close nothing.
    assert_too_complex(&format!(
        "<p>{}</p><!-- {} -->{}",
        bold(32, 0, ""),
        "</b>".repeat(32),
        "<p>x".repeat(2_000)
    ));
    // Distinct `font` colors left open in each paragraph.
    assert_too_complex(&fill_with("", |i| {
        format!("<p><font color=\"#{i:06x}\">Item {i}</p>")
    }));
    // The same element left open is reopened at most three times, so this is cheap.
    assert_not_too_complex(&fill("", "<p><b>x</p>"));
}

#[test]
fn html_block_quoted_angle_bracket_in_formatting_left_open_is_refused() {
    // A `>` inside a quoted attribute value does not end the tag: distinct `b`s left open in a
    // closed paragraph, then paragraphs that reopen them all. 200 stay under the depth limit,
    // so their copies are what is refused.
    for (open, size) in [(200, 44_000), (300, 44_000), (1_000, CAP)] {
        let mut source = format!("<p>{}</p>", bold(open, 0, " title=\">\""));
        while source.len() + 4 <= size {
            source.push_str("<p>x");
        }
        assert_too_complex(&source);
    }
}

#[test]
fn html_block_costly_attributes_are_refused() {
    // Formatting elements with many attributes left open: each later `b` is compared with
    // every one, attribute by attribute.
    assert_too_complex(&fill(&bold(100, 100, ""), "<b></b>"));
    assert_too_complex(&fill(&bold(20, 500, ""), "<b></b>"));
    // One formatting element with thousands of attributes, copied into every paragraph.
    assert_too_complex(&fill(&format!("<p>{}</p>", bold(1, 5_000, "")), "<p>x"));
    // Stray `<html>` tags, each adding an attribute the root compares with all it has.
    assert_too_complex(&fill_with("", |i| format!("<html z{i}>")));
    // A long value copied into every paragraph: the sanitizer filters and writes each copy.
    for attribute in ["title", "style"] {
        let value = "x".repeat(20_000);
        assert_too_complex(&fill(
            &format!("<p><b {attribute}=\"{value}\"></p>"),
            "<p>x",
        ));
    }
}

#[test]
fn html_block_mending_that_moves_many_children_is_refused() {
    // Each `</b>` (or second `<a>`) closing over a block moves all the block's children into a
    // new copy: few elements are created, but every move is counted.
    let breaks = "<br>".repeat(100);
    assert_too_complex(&fill("", &format!("<b><div>{breaks}</b>")));
    assert_too_complex(&fill("", &format!("<b><i><div>{breaks}</b></i>")));
    assert_too_complex(&fill("", &format!("<a><div>{breaks}<a>")));
}

#[test]
fn html_block_rowspans_are_quick_for_the_plain_text() {
    // The plain-text converter adds a cell per row for each overhanging cell, so the sanitizer
    // keeps spans small.
    let source = format!("<table>{}</table>", "<tr><td rowspan=65534>x".repeat(2_500));
    assert_not_too_complex(&source);
    let source = fill("<table>", "<tr><td rowspan=65534 colspan=1000>x");
    assert_not_too_complex(&source);
    // A `>` in an earlier attribute value changes nothing.
    let source = format!(
        "<table>{}</table>",
        "<tr><td title=\">\" rowspan=65534>x".repeat(2_500)
    );
    assert_not_too_complex(&source);
    // Spans are kept up to 64, lowered past it, and dropped when not a number.
    let mail = mail_for(
        vec![html(
            "<table><tr><td rowspan=\"2\" colspan=\"3\">Rye</td>\
             <td rowspan=\"65534\" colspan=\" 99 \">Wheat</td>\
             <td rowspan=\"x\" colspan=\"-1\">Oat</td></tr></table>",
        )],
        &[],
    );
    assert!(
        mail.html.contains("rowspan=\"2\" colspan=\"3\"")
            && mail.html.contains("rowspan=\"64\" colspan=\"64\""),
        "{}",
        mail.html
    );
    assert_eq!(mail.html.matches("rowspan=").count(), 2, "{}", mail.html);
    assert_eq!(mail.html.matches("colspan=").count(), 2, "{}", mail.html);
    assert!(mail.text.contains("Rye"), "{}", mail.text);
}

#[test]
fn html_block_spans_hanging_past_the_table_do_not_crash_the_plain_text() {
    // Two cells hanging past the last row by different counts made the plain-text converter
    // panic.
    let mail = mail_for(
        vec![html(
            "<table><tr><td rowspan=2 colspan=3>Rye</td><td rowspan=5 colspan=4>Wheat</td>\
             <td>Oat</td></tr></table>",
        )],
        &[],
    );
    for word in ["Rye", "Wheat", "Oat"] {
        assert!(mail.text.contains(word), "{word} in {}", mail.text);
    }
}

#[tokio::test]
async fn html_block_sanitized_markup_over_its_limit_is_refused() {
    // Copies that each carry every allowed attribute: 66 KB written, megabytes sanitized.
    let all = "style=\"color:red\" align=left valign=top width=1 height=1 bgcolor=red border=0 \
               cellpadding=0 cellspacing=0 colspan=1 rowspan=1 title=t dir=ltr";
    let mut source = format!("<p><font {all}><b {all}>x</p>");
    for _ in 0..16_600 {
        source.push_str("<p>x");
    }
    assert!(source.len() <= CAP);
    let started = std::time::Instant::now();
    let result = try_compile(vec![html(&source)]);
    assert!(started.elapsed() < QUICK, "took {:?}", started.elapsed());
    assert!(
        matches!(
            &result,
            Err(RenderError::HtmlSanitizedTooLarge { path, max_bytes, actual_bytes })
                if path == "email.blocks[0].html"
                    && *max_bytes == MAX_SANITIZED_BYTES
                    && *actual_bytes > MAX_SANITIZED_BYTES
        ),
        "{:?}",
        result.map(|_| ())
    );
    let found = violations(vec![html(&source)]).await;
    assert_eq!(found.len(), 1, "{found:?}");
    assert_eq!(found[0].code, ViolationCode::EmailTooLarge);
    assert_eq!(found[0].path.as_deref(), Some("email.blocks[0].html"));
    assert_eq!(found[0].params["max_bytes"], json!(MAX_SANITIZED_BYTES));

    // The limit is the document's: blocks that each fit are refused together.
    let mut block = format!("<p><font {all}><b {all}>x</p>");
    for _ in 0..800 {
        block.push_str("<p>x");
    }
    assert!(try_compile(vec![html(&block)]).is_ok());
    let result = try_compile((0..10).map(|_| html(&block)).collect());
    assert!(
        matches!(
            &result,
            Err(RenderError::HtmlSanitizedTooLarge { path, .. }) if path != "email.blocks[0].html"
        ),
        "{:?}",
        result.map(|_| ())
    );
}

#[test]
fn html_block_element_with_too_many_attributes_is_refused() {
    // Distinct names of one to four characters: the tokenizer's duplicate check is quadratic.
    let names = |count: usize| {
        let alphabet: Vec<char> = "abcdefghijklmnopqrstuvwxyz0123456789-_.".chars().collect();
        (0..count).fold(String::new(), |mut s, mut i| {
            s.push(' ');
            loop {
                s.push(alphabet[i % alphabet.len()]);
                i /= alphabet.len();
                if i == 0 {
                    break;
                }
                i -= 1;
            }
            s
        })
    };
    // The tokenizer reads the whole tag before the parse can be stopped: about 0.5 s in a
    // release build, so the bound here is looser than [`QUICK`].
    let wide = format!("<p{}", names(26_600));
    let wide = format!("{}>", &wide[..CAP - 1]);
    let started = std::time::Instant::now();
    assert!(matches!(
        try_compile(vec![html(&wide)]),
        Err(RenderError::HtmlTooComplex { .. })
    ));
    assert!(
        started.elapsed() < Duration::from_secs(10),
        "{:?}",
        started.elapsed()
    );
    // At the limit, a tag is read.
    assert_not_too_complex(&format!("<p{}>x</p>", names(MAX_ELEMENT_ATTRIBUTES)));
    assert_too_complex(&format!("<p{}>x</p>", names(MAX_ELEMENT_ATTRIBUTES + 1)));
}

#[tokio::test]
async fn raw_html_across_blocks_over_the_cap_is_refused() {
    let block = format!("<p>{}</p>", "a".repeat(20_000));
    let blocks = || (0..6).map(|_| html(&block)).collect::<Vec<_>>();
    let total = 6 * block.len();
    assert_eq!(
        try_compile(blocks()).unwrap_err(),
        RenderError::HtmlTooLarge {
            path: "email.blocks".to_owned(),
            actual_bytes: total,
        }
    );
    let found = violations(blocks()).await;
    assert_eq!(found.len(), 1, "{found:?}");
    assert_eq!(found[0].code, ViolationCode::EmailTooLarge);
    assert_eq!(found[0].path.as_deref(), Some("email.blocks"));
    assert_eq!(found[0].params["max_bytes"], json!(CAP));
    assert_eq!(found[0].params["actual_bytes"], json!(total));
    // Five fit.
    assert!(try_compile((0..5).map(|_| html(&block)).collect()).is_ok());
}

#[test]
fn html_block_costly_inputs_under_the_limits_are_quick() {
    // Unknown end tags, each searched for through the deepest nesting allowed.
    for open in ["<span>", "<b>", "<x-y>"] {
        assert_not_too_complex(&fill(&open.repeat(PARSE_DEPTH), "</x>"));
    }
}

#[test]
fn html_block_unclosed_inline_tags_pass_the_parse_limits() {
    // Paragraphs and list items that leave an inline tag open.
    for unit in ["<p><b>x</p>", "<li><a>x</li>"] {
        assert_not_too_complex(&unit.repeat(512));
        assert!(try_compile(vec![html(&unit.repeat(512))]).is_ok());
    }
    // `td` outside a table is ignored, so these `span`s really do nest: the depth cap refuses
    // them after sanitizing, and the parse's own limit at more than 256.
    assert!(matches!(
        try_compile(vec![html(&"<td><span>x</td>".repeat(200))]),
        Err(RenderError::HtmlTooDeep { .. })
    ));
    assert_too_complex(&"<td><span>x</td>".repeat(512));
}

#[test]
fn html_block_misnested_inline_tags_are_accepted() {
    // Editors leave inline tags crossed; the parser closes them.
    let mut source = String::new();
    while source.len() < CAP - 100 {
        source.push_str("<b><i>Rye</b> bread</i> ");
    }
    let mut spans = String::new();
    while spans.len() < CAP - 100 {
        spans.push_str("<b><span style=\"color:red\">Rye</b> bread</span> ");
    }
    for source in [source, spans] {
        let result = try_compile(vec![html(&source)]);
        assert!(result.is_ok(), "{:?}", result.map(|_| ()));
    }
}

#[test]
fn html_block_large_legitimate_pastes_are_accepted() {
    // 100 KiB of what newsletters and Word paste: tables, lists, unclosed `p`, `li`, `td`, and
    // inline tags, comments and quoted attributes holding `<`.
    let fill = |head: &str, unit: &str, tail: &str| {
        let mut s = head.to_owned();
        while s.len() + unit.len() + tail.len() <= CAP {
            s.push_str(unit);
        }
        s + tail
    };
    let sources = [
        fill(
            "<!-- <div><div><div> --><table title=\"a <div> b\">",
            "<tr><td>Rye bread, sliced<td align=\"right\">4.00<th>Daily",
            "</table>",
        ),
        fill(
            "<ul>",
            "<li>Bread, fresh daily<p>Baked at dawn<li>Rolls",
            "</ul>",
        ),
        fill(
            "<table>",
            "<tr><td><p><b>Rye bread</b></p></td><td>4.00 a loaf</td></tr>",
            "</table>",
        ),
        fill("", "<p>Fresh bread <span>daily</span><br>", ""),
        fill(
            "",
            "<ul><li>Bread<ul><li>Rye, sliced<li>Wheat</ul><li>Rolls, soft<p>Ask in store</ul>",
            "",
        ),
        fill(
            "<table width=600>",
            "<tr><td style=\"padding:8px\"><font face=Arial size=2><span style=\"color:#333\">\
             <b>Fresh</b> <i>rye</i> <a href=\"https://b.example/x\">Shop</a></span></font></td></tr>",
            "</table>",
        ),
        // Unclosed `font` and crossed `b` and `i` in every cell.
        fill(
            "<table width=600>",
            "<tr><td><font face=Arial size=2><span style=\"color:#333\"><b>Fresh <i>rye</b> \
             <a href=\"https://b.example/x\">Shop</a><td>4.00",
            "</table>",
        ),
        // Legacy tables with several `font`s left open in every cell.
        fill(
            "<table width=600 border=0 cellpadding=4>",
            "<tr><td><font face=Arial><font size=2><font color=#333333>Rye bread, sliced\
             <td align=right><font face=Arial><font size=2><b>4.00",
            "</table>",
        ),
        fill(
            "",
            "<p><font face=Arial><font size=2><b>Fresh rye</b> baked daily",
            "",
        ),
        // A grid of linked images, and tables nested in tables.
        fill(
            "<table>",
            "<tr><td><a href=\"https://shop.example/a\"><img src=\"https://img.example/a.png\" \
             alt=\"Rye\" width=120></a><td><a href=\"https://shop.example/b\">\
             <img src=\"https://img.example/b.png\" alt=\"Wheat\" width=120></a></tr>",
            "</table>",
        ),
        fill(
            "<table width=100%><tr><td align=center><table width=600><tr><td><table>",
            "<tr><td><table><tr><td><font face=Arial size=2>Fresh</font></td></tr></table></td></tr>",
            "</table></td></tr></table></td></tr></table>",
        ),
        // What Word puts on the clipboard: conditional comments holding markup, `o:p` tags.
        fill(
            "<!--[if gte mso 9]><xml><o:OfficeDocumentSettings><o:AllowPNG/>\
             </o:OfficeDocumentSettings></xml><![endif]--><style><!-- p.MsoNormal {margin:0} --></style>",
            "<p class=MsoNormal><span lang=EN-US style='font-size:11.0pt'>Fresh<o:p></o:p></span></p>\
             <!--[if !supportLists]--><span>-</span><!--[endif]-->",
            "",
        ),
    ];
    for source in sources {
        assert!(source.len() <= CAP);
        let result = try_compile(vec![html(&source)]);
        assert!(
            result.is_ok(),
            "{:?} for {}",
            result.map(|_| ()),
            &source[..80]
        );
    }
}

#[test]
fn html_block_style_position_is_refused() {
    let mail = mail_for(
        vec![html(
            "<div style=\"position:absolute;top:0\">Over</div>\
             <div style=\"color:red; POSITION : fixed\">Fixed</div>\
             <div style=\"posit\\69 on:fixed\">Escaped</div>\
             <div style=\"background-position:center;color:blue\">Kept</div>",
        )],
        &[],
    );
    let out = &mail.html;
    for gone in ["absolute", "fixed", "posit\\69"] {
        assert!(!out.contains(gone), "{gone} in {out}");
    }
    assert!(
        out.contains("style=\"background-position:center;color:blue\""),
        "{out}"
    );
    for kept in ["Over", "Fixed", "Escaped", "Kept"] {
        assert!(out.contains(kept), "{kept} in {out}");
    }
}

#[test]
fn html_block_style_moving_a_block_over_the_footer_is_refused() {
    // A transform or a negative margin can draw a block over the footer and its unsubscribe
    // link: only that `style` goes, the content stays.
    let mail = mail_for(
        vec![html(
            "<div style=\"transform:translateY(200px)\">T1</div>\
             <div style=\"color:red; -webkit-transform : scale(9)\">T2</div>\
             <div style=\"translate:0 300px\">T3</div>\
             <div style=\"margin-bottom:-400px\">M1</div>\
             <div style=\"margin: 0 0 -4em 0\">M2</div>\
             <div style=\"MARGIN-TOP:\\2d 9px\">M3</div>\
             <div style=\"margin-left:-.5in;color:blue\">M4</div>\
             <div style=\"margin-right:-1px\">M5</div>\
             <div style=\"text-transform:uppercase;margin:0 auto 12px 4px\">Kept</div>",
        )],
        &[],
    );
    let out = &mail.html;
    for gone in [
        "translateY",
        "scale(9)",
        "300px",
        "-400px",
        "-4em",
        "\\2d",
        "-.5in",
        "-1px",
    ] {
        assert!(!out.contains(gone), "{gone} in {out}");
    }
    assert!(
        out.contains("style=\"text-transform:uppercase;margin:0 auto 12px 4px\""),
        "{out}"
    );
    for kept in ["T1", "T2", "T3", "M1", "M2", "M3", "M4", "M5", "Kept"] {
        assert!(out.contains(kept), "{kept} in {out}");
    }
}

#[tokio::test]
async fn html_block_merge_tag_only_the_plain_text_would_fill_is_refused() {
    // The HTML shows `{{first_name}}` as written; the plain text would join it into a tag.
    let blocks = || vec![html("<p><b>{</b>{first_name}}</p>")];
    assert!(matches!(
        try_compile(blocks()),
        Err(RenderError::MergeTag { .. })
    ));
    let found = violations(blocks()).await;
    assert_eq!(found.len(), 1, "{found:?}");
    assert_eq!(found[0].code, ViolationCode::EmailMergeTagInvalid);
    assert_eq!(found[0].path.as_deref(), Some("email.blocks[0].html"));
}

#[test]
fn html_block_angle_brackets_in_an_alt_fallback_are_text() {
    let mail = mail_for(
        vec![html(
            "<img src=\"https://img.example/a.png\" alt=\"{{first_name|a<b}}\" \
             title=\"{{last_name|c>d}}\">",
        )],
        &[],
    );
    assert!(mail.html.contains("alt=\"a&lt;b\""), "{}", mail.html);
    assert!(mail.html.contains("title=\"c&gt;d\""), "{}", mail.html);
}

#[test]
fn html_block_spans_are_read_as_browsers_read_them() {
    // Leading whitespace, then leading digits: `2px` and `2.5` are 2, as the HTML spec's rules
    // for parsing non-negative integers read them. `rowspan=0` (to the end of the row group)
    // stays; `colspan=0` is 1. Past 64 is 64, however many digits.
    let cell = |rowspan: &str, colspan: &str| {
        let mail = mail_for(
            vec![html(&format!(
                "<table><tr><td rowspan=\"{rowspan}\" colspan=\"{colspan}\">Rye</td></tr></table>"
            ))],
            &[],
        );
        let get = |name: &str| {
            let at = mail.html.find(&format!("{name}=\""))?;
            let value = &mail.html[at + name.len() + 2..];
            Some(value[..value.find('"').unwrap()].to_owned())
        };
        (get("rowspan"), get("colspan"))
    };
    let some = |s: &str| Some(s.to_owned());
    assert_eq!(cell("2px", "2.5"), (some("2"), some("2")));
    assert_eq!(cell("\t\n 3x", "+4"), (some("3"), some("4")));
    assert_eq!(cell("0", "0"), (some("0"), some("1")));
    assert_eq!(cell("-0", "00"), (some("0"), some("1")));
    assert_eq!(
        cell("99999999999999999999999", "65"),
        (some("64"), some("64"))
    );
    assert_eq!(cell("-1", "px2"), (None, None));
    assert_eq!(cell("", "+"), (None, None));
}

#[test]
fn an_oversized_block_does_not_switch_off_the_document_cap() {
    // Nine blocks that each take long to sanitize, then one past the per-block cap: refused at
    // that block before any block is sanitized.
    let slow = fill("", "<p><b>x</p>");
    let big = format!("<p>{}</p>", "a".repeat(CAP + 1 - 7));
    assert_eq!(big.len(), CAP + 1);
    let mut blocks: Vec<_> = (0..9).map(|_| html(&slow)).collect();
    blocks.push(html(&big));
    let started = std::time::Instant::now();
    assert_eq!(
        try_compile(blocks).unwrap_err(),
        RenderError::HtmlTooLarge {
            path: "email.blocks[9].html".to_owned(),
            actual_bytes: CAP + 1,
        }
    );
    assert!(
        started.elapsed() < Duration::from_millis(100),
        "{:?}",
        started.elapsed()
    );
    // Blocks that each fit, over the cap together, are refused before any is sanitized, and
    // before a later block's bad merge tag is read.
    let mut blocks: Vec<_> = (0..9).map(|_| html(&slow)).collect();
    blocks.push(text("{{first_name"));
    let started = std::time::Instant::now();
    assert!(matches!(
        try_compile(blocks).unwrap_err(),
        RenderError::HtmlTooLarge { path, .. } if path == "email.blocks"
    ));
    assert!(
        started.elapsed() < Duration::from_millis(100),
        "{:?}",
        started.elapsed()
    );
}

/// The most merge tags a document may hold, as the renderer fixes it.
const MAX_MERGE_TAGS: usize = 500;

/// A newsletter: a heading, `paragraphs` paragraphs of `per` merge tags each, a raw HTML block
/// with two, and a button with one.
fn newsletter(paragraphs: usize, per: usize) -> Vec<EmailBlock> {
    let tags = ["{{first_name|Friend}}", "{{plan|plan}}", "{{city|town}}"];
    let mut blocks = vec![EmailBlock::Heading {
        text: "Hi {{first_name|there}}, spring is here".to_owned(),
        level: postit_core::HeadingLevel::H1,
    }];
    for i in 0..paragraphs {
        let mut p = format!("Paragraph {i}: ");
        for j in 0..per {
            let _ = write!(p, "{} gets fresh bread every morning. ", tags[j % 3]);
        }
        blocks.push(text(&p));
    }
    blocks.push(html(
        "<table width=\"100%\"><tr><td style=\"padding:8px\"><h2>Our hours</h2>\
         <p>Dear {{first_name}} {{last_name}}, we open at 7.</p>\
         <p><a href=\"https://bakery.example/menu\">See the menu</a></p></td></tr></table>",
    ));
    blocks.push(EmailBlock::Button {
        label: "Order, {{first_name|friend}}".to_owned(),
        url: url("https://bakery.example/order"),
    });
    blocks
}

fn tags_in(blocks: &[EmailBlock]) -> usize {
    blocks
        .iter()
        .map(|b| format!("{b:?}").matches("{{").count())
        .sum()
}

#[tokio::test]
async fn realistic_newsletters_with_many_merge_tags_pass() {
    for (paragraphs, per) in [(10, 3), (13, 3), (15, 4), (20, 5)] {
        let blocks = newsletter(paragraphs, per);
        let tags = tags_in(&blocks);
        let found = violations(blocks).await;
        assert!(found.is_empty(), "{tags} tags: {found:?}");
    }
    assert!(tags_in(&newsletter(20, 5)) >= 100);
}

#[tokio::test]
async fn merge_tags_past_the_cap_are_refused() {
    // Tags count wherever they are: subject, preheader, text, headings, button labels, and a
    // raw HTML block's text, `alt`, and `title`.
    let document = |extra: usize| {
        let html_block = format!(
            "<p>{}</p><img src=\"https://img.example/a.png\" alt=\"{{{{first_name}}}}\" \
             title=\"{{{{last_name}}}}\">",
            "{{first_name}} ".repeat(100)
        );
        let blocks = vec![
            EmailBlock::Heading {
                text: "{{first_name}}".repeat(50),
                level: postit_core::HeadingLevel::H2,
            },
            html(&html_block),
            EmailBlock::Button {
                label: "{{first_name}}".repeat(46),
                url: url("https://bakery.example/order"),
            },
            text(&"{{first_name}} ".repeat(300 + extra)),
        ];
        EmailDocument {
            subject: "News for {{first_name}}".to_owned(),
            preheader: Some("Hi {{first_name}}".to_owned()),
            language: EmailLanguage::EnUs,
            blocks,
        }
    };
    // 2 + 50 + 102 + 46 + 300 = 500.
    assert!(Skeleton::compile(&document(0), &HashMap::new(), &sender()).is_ok());
    assert_eq!(
        Skeleton::compile(&document(1), &HashMap::new(), &sender()).unwrap_err(),
        RenderError::TooManyMergeTags {
            max: MAX_MERGE_TAGS,
            actual: MAX_MERGE_TAGS + 1,
        }
    );

    // About 6,800 tags in one HTML block, and 66,000 in a text block: refused at once.
    for blocks in [
        vec![html(&fill("<p>", "{{first_name}}"))],
        vec![text(&"{{first_name}}".repeat(66_000))],
    ] {
        let started = std::time::Instant::now();
        let found = violations(blocks).await;
        assert!(started.elapsed() < QUICK, "{:?}", started.elapsed());
        assert_eq!(found.len(), 1, "{found:?}");
        assert_eq!(found[0].code, ViolationCode::AgentRule);
        assert_eq!(found[0].path.as_deref(), Some("email"));
        assert_eq!(found[0].params["max_merge_tags"], json!(MAX_MERGE_TAGS));
        assert!(
            found[0].params["message"]["key"]
                .as_str()
                .unwrap()
                .ends_with("merge_tags_too_many"),
            "{found:?}"
        );
    }
}

#[tokio::test(flavor = "current_thread")]
async fn validate_compiles_off_the_runtime_thread() {
    // A costly document that is still read: on a one-thread runtime a timer due early fires
    // long before the compile ends only when the compile runs elsewhere.
    let slow = fill("", "<p><b>x</p>");
    let started = std::time::Instant::now();
    let (_, ticked) = tokio::join!(violations(vec![html(&slow)]), async {
        tokio::time::sleep(Duration::from_millis(1)).await;
        started.elapsed()
    });
    let total = started.elapsed();
    assert!(ticked < total / 2, "timer at {ticked:?} of {total:?}");
}

/// Signs as [`FakeLinkSigner`] does, noting the thread each link is signed on.
#[derive(Default)]
struct ThreadSigner(Mutex<Vec<ThreadId>>);

impl ThreadSigner {
    fn note(&self) {
        self.0.lock().unwrap().push(std::thread::current().id());
    }
}

impl LinkSigner for ThreadSigner {
    fn unsubscribe_url(&self, recipient: &DirectRecipient, language: EmailLanguage) -> Url {
        self.note();
        FakeLinkSigner.unsubscribe_url(recipient, language)
    }

    fn click_url(&self, send_id: DirectSendId, destination: &Url) -> Url {
        self.note();
        FakeLinkSigner.click_url(send_id, destination)
    }

    fn open_pixel_url(&self, send_id: DirectSendId) -> Url {
        self.note();
        FakeLinkSigner.open_pixel_url(send_id)
    }
}

#[tokio::test(flavor = "current_thread")]
async fn validate_measures_the_mail_off_the_runtime_thread() {
    // Measuring a document fills one mail, signing its links; none of it may run on the
    // runtime's one thread.
    let signer = Arc::new(ThreadSigner::default());
    let found = violations_signed(
        vec![
            text("Hello {{first_name}}"),
            html("<a href=\"https://a.example/\">a</a>"),
        ],
        signer.clone(),
    )
    .await;
    assert!(found.is_empty(), "{found:?}");
    let threads = signer.0.lock().unwrap().clone();
    assert!(!threads.is_empty(), "the measure signed links");
    let runtime = std::thread::current().id();
    assert!(threads.iter().all(|t| *t != runtime), "{threads:?}");
}
