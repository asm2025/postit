//! Link cards: the title, description, and picture a linked page declares.
//!
//! [`link_card`] reads a page through the `web_pages` client, which always applies the strict
//! address policy and the link-card URL rules. Each redirect is a new request through the same
//! client; no cookies, credentials, or retries are sent. The page is parsed with `html5ever`
//! and decoded with the character set its header or `meta` tag declares. Failures are logged
//! with their reason only, never the page's content.

use std::borrow::Cow;
use std::cell::RefCell;
use std::fmt;
use std::rc::{Rc, Weak};
use std::time::Duration;

use bytes::Bytes;
use html5ever::driver::{self, ParseOpts};
use html5ever::interface::{
    Attribute, ElementFlags, ExpandedName, NodeOrText, QuirksMode, TreeSink,
};
use html5ever::tendril::{StrTendril, TendrilSink};
use html5ever::{QualName, local_name, ns};
use postit_core::HttpHandles;
use postit_http::{HttpError, PublicClient, execute_public};
use reqwest::header::{CONTENT_TYPE, LOCATION};
use reqwest::{Method, Response};
use url::Url;

use crate::web_pages;

/// How long the page may take, redirects and body included.
const PAGE_TIMEOUT: Duration = Duration::from_secs(10);
/// How long the picture may take, redirects and body included.
const PICTURE_TIMEOUT: Duration = Duration::from_secs(10);
/// At most this many redirects are followed.
const MAX_REDIRECTS: usize = 5;
/// At most this much of a page is read.
const PAGE_MAX_BYTES: usize = 1024 * 1024;
/// At most this much of a picture is read.
const PICTURE_MAX_BYTES: usize = 10 * 1024 * 1024;
/// A title is trimmed to this many characters.
const TITLE_MAX_CHARS: usize = 300;
/// A description is trimmed to this many characters.
const DESCRIPTION_MAX_CHARS: usize = 1_000;

/// The metadata of a page a post links to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LinkCard {
    /// The page's title, plain text, at most 300 characters.
    pub title: String,
    /// The page's description, plain text, at most 1,000 characters; empty when it has none.
    pub description: String,
    /// The page's picture, at most 10 MiB; `None` when it has none or reading it failed.
    pub picture: Option<Bytes>,
}

/// Reads `url` as a link card, or returns `None` when it has no usable title or cannot be read.
///
/// The page is fetched through `http`'s `web_pages` client, with the strict address policy and
/// the link-card URL rules.
pub async fn link_card(http: &HttpHandles, url: &Url) -> Option<LinkCard> {
    let Ok(client) = web_pages(http) else {
        tracing::warn!(reason = %Failure::WrongHandle, "link card failed");
        return None;
    };
    match fetch_card(client, url).await {
        Ok(card) => Some(card),
        Err(reason) => {
            tracing::warn!(reason = %reason, "link card failed");
            None
        }
    }
}

/// Why a link card could not be made. Each reason is static or a number, never page content.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Failure {
    WrongHandle,
    WrongScheme,
    CredentialsInUrl,
    NoHost,
    Timeout,
    TooManyRedirects,
    BadRedirect,
    RequestFailed,
    AddressRejected,
    Status(u16),
    NotHtml,
    PictureTooLarge,
    NoTitle,
}

impl fmt::Display for Failure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::WrongHandle => f.write_str("the web-pages handle is not a public client"),
            Self::WrongScheme => f.write_str("the URL is not http or https"),
            Self::CredentialsInUrl => f.write_str("the URL carries credentials"),
            Self::NoHost => f.write_str("the URL names no host"),
            Self::Timeout => f.write_str("timed out"),
            Self::TooManyRedirects => f.write_str("too many redirects"),
            Self::BadRedirect => f.write_str("redirect without a usable location"),
            Self::RequestFailed => f.write_str("the request failed"),
            Self::AddressRejected => f.write_str("the address policy refused the host"),
            Self::Status(status) => write!(f, "status {status}"),
            Self::NotHtml => f.write_str("the response is not HTML"),
            Self::PictureTooLarge => f.write_str("the picture is over 10 MiB"),
            Self::NoTitle => f.write_str("the page has no title"),
        }
    }
}

fn map_http_error(err: &HttpError) -> Failure {
    match err {
        HttpError::AddressRejected { .. } => Failure::AddressRejected,
        _ => Failure::RequestFailed,
    }
}

/// Refuses anything but an `http` or `https` URL with a host and no credentials. The default
/// port rule belongs to the web-pages client, so a test client may reach wiremock's port.
fn check_page_url(url: &Url) -> Result<(), Failure> {
    if !matches!(url.scheme(), "http" | "https") {
        return Err(Failure::WrongScheme);
    }
    if url.host_str().is_none() {
        return Err(Failure::NoHost);
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err(Failure::CredentialsInUrl);
    }
    Ok(())
}

async fn fetch_card(client: &PublicClient, url: &Url) -> Result<LinkCard, Failure> {
    check_page_url(url)?;
    let page = tokio::time::timeout(PAGE_TIMEOUT, fetch_page(client, url))
        .await
        .map_err(|_| Failure::Timeout)??;
    let charset = charset_parameter(&page.content_type);
    let html = decode_html(&page.body, charset);
    let meta = parse_page(&html);
    let title = meta
        .title_candidates()
        .map(|text| clean_text(text, TITLE_MAX_CHARS))
        .find(|text| !text.is_empty())
        .ok_or(Failure::NoTitle)?;
    let description = meta
        .description_candidates()
        .map(|text| clean_text(text, DESCRIPTION_MAX_CHARS))
        .find(|text| !text.is_empty())
        .unwrap_or_default();
    let picture = match meta.picture() {
        Some(raw) => fetch_picture_or_log(client, &page.final_url, raw).await,
        None => None,
    };
    Ok(LinkCard {
        title,
        description,
        picture,
    })
}

struct Page {
    body: Vec<u8>,
    content_type: String,
    final_url: Url,
}

/// Sends a `GET`, following up to [`MAX_REDIRECTS`] redirects, each as a new request through
/// the same client.
async fn request_following(client: &PublicClient, url: &Url) -> Result<(Response, Url), Failure> {
    let mut current = url.clone();
    let mut redirects = 0_usize;
    loop {
        check_page_url(&current)?;
        let request = reqwest::Request::new(Method::GET, current.clone());
        let response = execute_public(client, request)
            .await
            .map_err(|err| map_http_error(&err))?;
        if response.status().is_redirection() {
            if redirects >= MAX_REDIRECTS {
                return Err(Failure::TooManyRedirects);
            }
            let location = response
                .headers()
                .get(LOCATION)
                .and_then(|value| value.to_str().ok())
                .ok_or(Failure::BadRedirect)?;
            let next = current
                .join(location.trim())
                .map_err(|_| Failure::BadRedirect)?;
            check_page_url(&next)?;
            redirects += 1;
            current = next;
            continue;
        }
        return Ok((response, current));
    }
}

async fn fetch_page(client: &PublicClient, url: &Url) -> Result<Page, Failure> {
    let (mut response, final_url) = request_following(client, url).await?;
    let status = response.status();
    if !status.is_success() {
        return Err(Failure::Status(status.as_u16()));
    }
    let content_type = response
        .headers()
        .get(CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
        .map(str::to_owned)
        .ok_or(Failure::NotHtml)?;
    let mime = content_type.split(';').next().unwrap_or_default().trim();
    if !mime.eq_ignore_ascii_case("text/html")
        && !mime.eq_ignore_ascii_case("application/xhtml+xml")
    {
        return Err(Failure::NotHtml);
    }
    let body = read_page_body(&mut response).await?;
    Ok(Page {
        body,
        content_type,
        final_url,
    })
}

/// Reads at most [`PAGE_MAX_BYTES`]; anything after the cut is left unread and the connection
/// is dropped.
async fn read_page_body(response: &mut Response) -> Result<Vec<u8>, Failure> {
    let mut body = Vec::new();
    while body.len() < PAGE_MAX_BYTES {
        let Some(chunk) = response.chunk().await.map_err(|_| Failure::RequestFailed)? else {
            break;
        };
        let remaining = PAGE_MAX_BYTES - body.len();
        let take = remaining.min(chunk.len());
        body.extend_from_slice(&chunk[..take]);
        if take < chunk.len() {
            break;
        }
    }
    Ok(body)
}

async fn fetch_picture_or_log(client: &PublicClient, page_url: &Url, raw: &str) -> Option<Bytes> {
    match fetch_picture(client, page_url, raw).await {
        Ok(bytes) => Some(bytes),
        Err(reason) => {
            tracing::warn!(reason = %reason, "link card picture failed");
            None
        }
    }
}

async fn fetch_picture(client: &PublicClient, page_url: &Url, raw: &str) -> Result<Bytes, Failure> {
    let url = page_url
        .join(raw.trim())
        .map_err(|_| Failure::RequestFailed)?;
    check_page_url(&url)?;
    let result = tokio::time::timeout(PICTURE_TIMEOUT, fetch_picture_bytes(client, &url))
        .await
        .map_err(|_| Failure::Timeout)?;
    result.map(Bytes::from)
}

async fn fetch_picture_bytes(client: &PublicClient, url: &Url) -> Result<Vec<u8>, Failure> {
    let (mut response, _) = request_following(client, url).await?;
    let status = response.status();
    if !status.is_success() {
        return Err(Failure::Status(status.as_u16()));
    }
    if response
        .content_length()
        .is_some_and(|length| length > PICTURE_MAX_BYTES as u64)
    {
        return Err(Failure::PictureTooLarge);
    }
    let mut body = Vec::new();
    loop {
        let Some(chunk) = response.chunk().await.map_err(|_| Failure::RequestFailed)? else {
            break;
        };
        if body.len() + chunk.len() > PICTURE_MAX_BYTES {
            return Err(Failure::PictureTooLarge);
        }
        body.extend_from_slice(&chunk);
    }
    Ok(body)
}

// --- character set and HTML metadata ------------------------------------------------------

/// The `charset` parameter of a `Content-Type` value (or a `meta` `content` attribute).
fn charset_parameter(value: &str) -> Option<&str> {
    let mut parts = value.split(';');
    let _media_type = parts.next()?;
    for part in parts {
        let Some((name, raw)) = part.split_once('=') else {
            continue;
        };
        if !name.trim().eq_ignore_ascii_case("charset") {
            continue;
        }
        let raw = raw.trim();
        let unquoted = ['"', '\'']
            .iter()
            .find_map(|quote| raw.strip_prefix(*quote)?.strip_suffix(*quote))
            .unwrap_or(raw)
            .trim();
        if !unquoted.is_empty() {
            return Some(unquoted);
        }
    }
    None
}

/// Decodes `bytes` with the BOM when present, else the header's charset, else the first
/// `meta` charset declaration in the first 1024 bytes, else UTF-8.
fn decode_html(bytes: &[u8], header_charset: Option<&str>) -> String {
    if let Some((encoding, bom_len)) = encoding_rs::Encoding::for_bom(bytes) {
        let (text, _) = encoding.decode_without_bom_handling(&bytes[bom_len..]);
        return text.into_owned();
    }
    let encoding = header_charset
        .and_then(|label| encoding_rs::Encoding::for_label_no_replacement(label.as_bytes()))
        .or_else(|| {
            prescan_meta_charset(bytes)
                .and_then(|label| encoding_rs::Encoding::for_label_no_replacement(label.as_bytes()))
        })
        .unwrap_or(encoding_rs::UTF_8);
    let (text, _) = encoding.decode_without_bom_handling(bytes);
    text.into_owned()
}

/// Finds a declared character set in the first 1024 bytes: `<meta charset>` or a
/// `http-equiv="Content-Type"` `meta` tag's `content`.
fn prescan_meta_charset(bytes: &[u8]) -> Option<String> {
    let window = &bytes[..bytes.len().min(1024)];
    let mut i = 0_usize;
    while i + 5 <= window.len() {
        if window[i] == b'<'
            && window[i + 1..i + 5].eq_ignore_ascii_case(b"meta")
            && window
                .get(i + 5)
                .is_none_or(|b| b.is_ascii_whitespace() || *b == b'/' || *b == b'>')
        {
            let (attrs, end) = parse_meta_attributes(window, i + 5);
            if let Some((_, label)) = attrs.iter().find(|(name, _)| name == "charset")
                && !label.trim().is_empty()
            {
                return Some(label.clone());
            }
            let is_content_type = attrs.iter().any(|(name, value)| {
                name == "http-equiv" && value.trim().eq_ignore_ascii_case("content-type")
            });
            if is_content_type
                && let Some((_, content)) = attrs.iter().find(|(name, _)| name == "content")
                && let Some(label) = charset_parameter(content)
            {
                return Some(label.to_owned());
            }
            i = end.max(i + 1);
            continue;
        }
        i += 1;
    }
    None
}

/// Reads attributes from a `meta` tag's bytes starting just after `<meta`, stopping after `>`.
fn parse_meta_attributes(bytes: &[u8], mut i: usize) -> (Vec<(String, String)>, usize) {
    let mut attrs = Vec::new();
    while i < bytes.len() {
        while i < bytes.len() && (bytes[i].is_ascii_whitespace() || bytes[i] == b'/') {
            i += 1;
        }
        if i >= bytes.len() {
            break;
        }
        if bytes[i] == b'>' {
            return (attrs, i + 1);
        }
        let name_start = i;
        while i < bytes.len()
            && !bytes[i].is_ascii_whitespace()
            && bytes[i] != b'='
            && bytes[i] != b'>'
            && bytes[i] != b'/'
        {
            i += 1;
        }
        if i == name_start {
            i += 1;
            continue;
        }
        let name = String::from_utf8_lossy(&bytes[name_start..i]).to_ascii_lowercase();
        while i < bytes.len() && bytes[i].is_ascii_whitespace() {
            i += 1;
        }
        let mut value = String::new();
        if i < bytes.len() && bytes[i] == b'=' {
            i += 1;
            while i < bytes.len() && bytes[i].is_ascii_whitespace() {
                i += 1;
            }
            if i < bytes.len() && (bytes[i] == b'"' || bytes[i] == b'\'') {
                let quote = bytes[i];
                i += 1;
                let start = i;
                while i < bytes.len() && bytes[i] != quote {
                    i += 1;
                }
                value = String::from_utf8_lossy(&bytes[start..i]).into_owned();
                if i < bytes.len() {
                    i += 1;
                }
            } else {
                let start = i;
                while i < bytes.len() && !bytes[i].is_ascii_whitespace() && bytes[i] != b'>' {
                    i += 1;
                }
                value = String::from_utf8_lossy(&bytes[start..i]).into_owned();
            }
        }
        attrs.push((name, value));
    }
    (attrs, i)
}

/// The metadata the parser keeps: the recognized `meta` pairs and each `<title>`'s text.
struct PageMeta {
    metas: Vec<(String, String)>,
    titles: Vec<String>,
}

impl PageMeta {
    fn meta(&self, key: &str) -> Option<&str> {
        self.metas
            .iter()
            .filter(|(name, _)| name == key)
            .map(|(_, value)| value.trim())
            .find(|value| !value.is_empty())
    }

    fn title_candidates(&self) -> impl Iterator<Item = &str> {
        [self.meta("og:title"), self.meta("twitter:title")]
            .into_iter()
            .flatten()
            .chain(self.titles.iter().map(String::as_str))
    }

    fn description_candidates(&self) -> impl Iterator<Item = &str> {
        [
            self.meta("og:description"),
            self.meta("twitter:description"),
            self.meta("description"),
        ]
        .into_iter()
        .flatten()
    }

    fn picture(&self) -> Option<&str> {
        self.meta("og:image").or_else(|| self.meta("twitter:image"))
    }
}

/// Collapses whitespace, trims, and cuts `text` to at most `max` characters.
fn clean_text(text: &str, max: usize) -> String {
    let collapsed = text.split_whitespace().collect::<Vec<_>>().join(" ");
    let mut out: String = collapsed.chars().take(max).collect();
    let trimmed = out.trim_end().len();
    out.truncate(trimmed);
    out
}

fn parse_page(html: &str) -> PageMeta {
    driver::parse_document(Extractor::new(), ParseOpts::default()).one(StrTendril::from_slice(html))
}

/// A node as the metadata reader needs it: its name, text, recognized meta pairs, and tree
/// links. The walk at the end is iterative, so a deep document does not recurse on drop or
/// traversal.
struct Node {
    name: Option<QualName>,
    meta: Vec<(String, String)>,
    parent: RefCell<Weak<Node>>,
    children: RefCell<Vec<Weak<Node>>>,
    text: Option<String>,
    template_contents: Option<Rc<Node>>,
    integration_point: bool,
}

impl Node {
    fn plain(name: Option<QualName>, meta: Vec<(String, String)>, integration_point: bool) -> Self {
        Self {
            name,
            meta,
            parent: RefCell::new(Weak::new()),
            children: RefCell::new(Vec::new()),
            text: None,
            template_contents: None,
            integration_point,
        }
    }
}

type Handle = Rc<Node>;

/// The tree sink: keeps recognized metadata and title text, and a weak-parent tree so it
/// drops without recursion.
struct Extractor {
    document: Handle,
    nodes: RefCell<Vec<Handle>>,
}

impl Extractor {
    fn new() -> Self {
        let document = Rc::new(Node::plain(None, Vec::new(), false));
        Self {
            document,
            nodes: RefCell::new(vec![]),
        }
    }

    fn keep(&self, node: Node) -> Handle {
        let node = Rc::new(node);
        self.nodes.borrow_mut().push(Rc::clone(&node));
        node
    }

    fn text_node(&self, text: &StrTendril) -> Handle {
        let mut node = Node::plain(None, Vec::new(), false);
        node.text = Some(text.to_string());
        self.keep(node)
    }
}

fn detach(node: &Handle) {
    let Some(parent) = node.parent.replace(Weak::new()).upgrade() else {
        return;
    };
    let mut children = parent.children.borrow_mut();
    if let Some(at) = children
        .iter()
        .position(|child| child.as_ptr() == Rc::as_ptr(node))
    {
        children.remove(at);
    }
}

fn attach(parent: &Handle, child: &Handle) {
    detach(child);
    *child.parent.borrow_mut() = Rc::downgrade(parent);
    parent.children.borrow_mut().push(Rc::downgrade(child));
}

fn insert_before(parent: &Handle, sibling: &Handle, child: &Handle) {
    detach(child);
    *child.parent.borrow_mut() = Rc::downgrade(parent);
    let mut children = parent.children.borrow_mut();
    let at = children
        .iter()
        .position(|existing| existing.as_ptr() == Rc::as_ptr(sibling))
        .unwrap_or(children.len());
    children.insert(at, Rc::downgrade(child));
}

/// The meta keys the card reads. Other `meta` tags are ignored.
fn is_recognized_meta(key: &str) -> bool {
    matches!(
        key,
        "og:title"
            | "twitter:title"
            | "og:description"
            | "twitter:description"
            | "description"
            | "og:image"
            | "twitter:image"
    )
}

fn meta_pairs(attrs: &[Attribute]) -> Vec<(String, String)> {
    let mut property = None;
    let mut name = None;
    let mut content = None;
    for attr in attrs {
        match attr.name.local.as_ref() {
            "property" => property = Some(attr.value.to_string()),
            "name" => name = Some(attr.value.to_string()),
            "content" => content = Some(attr.value.to_string()),
            _ => {}
        }
    }
    let Some(content) = content else {
        return Vec::new();
    };
    let mut pairs = Vec::new();
    for key in [property, name].into_iter().flatten() {
        let key = key.trim().to_ascii_lowercase();
        if is_recognized_meta(&key) {
            pairs.push((key, content.clone()));
        }
    }
    pairs
}

impl TreeSink for Extractor {
    type Handle = Handle;
    type Output = PageMeta;
    type ElemName<'a> = ExpandedName<'a>;

    fn finish(self) -> PageMeta {
        let Self { document, nodes } = self;
        let _keep = nodes.into_inner();
        let mut metas = Vec::new();
        let mut titles = Vec::new();
        let mut stack = vec![document];
        while let Some(node) = stack.pop() {
            if let Some(name) = &node.name
                && *name.ns == ns!(html)
            {
                if name.local == local_name!("meta") {
                    metas.extend(node.meta.iter().cloned());
                } else if name.local == local_name!("title") {
                    let mut text = String::new();
                    for child in node.children.borrow().iter().filter_map(Weak::upgrade) {
                        if let Some(part) = &child.text {
                            text.push_str(part);
                        }
                    }
                    titles.push(text);
                }
            }
            let children: Vec<Handle> = node
                .children
                .borrow()
                .iter()
                .filter_map(Weak::upgrade)
                .collect();
            for child in children.into_iter().rev() {
                stack.push(child);
            }
        }
        PageMeta { metas, titles }
    }

    fn parse_error(&self, _msg: Cow<'static, str>) {}

    fn get_document(&self) -> Handle {
        Rc::clone(&self.document)
    }

    fn elem_name<'a>(&'a self, target: &'a Handle) -> ExpandedName<'a> {
        #[allow(clippy::expect_used)]
        target
            .name
            .as_ref()
            .expect("the tree builder names elements only")
            .expanded()
    }

    fn create_element(&self, name: QualName, attrs: Vec<Attribute>, flags: ElementFlags) -> Handle {
        let meta = if *name.ns == ns!(html) && name.local == local_name!("meta") {
            meta_pairs(&attrs)
        } else {
            Vec::new()
        };
        let mut node = Node::plain(
            Some(name),
            meta,
            flags.mathml_annotation_xml_integration_point,
        );
        if flags.template {
            node.template_contents = Some(self.keep(Node::plain(None, Vec::new(), false)));
        }
        self.keep(node)
    }

    fn create_comment(&self, _text: StrTendril) -> Handle {
        self.keep(Node::plain(None, Vec::new(), false))
    }

    fn create_pi(&self, _target: StrTendril, _data: StrTendril) -> Handle {
        self.keep(Node::plain(None, Vec::new(), false))
    }

    fn append(&self, parent: &Handle, child: NodeOrText<Handle>) {
        match child {
            NodeOrText::AppendNode(node) => attach(parent, &node),
            NodeOrText::AppendText(text) => {
                let node = self.text_node(&text);
                attach(parent, &node);
            }
        }
    }

    fn append_based_on_parent_node(
        &self,
        element: &Handle,
        prev_element: &Handle,
        child: NodeOrText<Handle>,
    ) {
        let has_parent = element.parent.borrow().upgrade().is_some();
        if has_parent {
            self.append_before_sibling(element, child);
        } else {
            self.append(prev_element, child);
        }
    }

    fn append_before_sibling(&self, sibling: &Handle, new_node: NodeOrText<Handle>) {
        let Some(parent) = sibling.parent.borrow().upgrade() else {
            return;
        };
        match new_node {
            NodeOrText::AppendNode(node) => insert_before(&parent, sibling, &node),
            NodeOrText::AppendText(text) => {
                let node = self.text_node(&text);
                insert_before(&parent, sibling, &node);
            }
        }
    }

    fn append_doctype_to_document(
        &self,
        _name: StrTendril,
        _public_id: StrTendril,
        _system_id: StrTendril,
    ) {
    }

    fn get_template_contents(&self, target: &Handle) -> Handle {
        #[allow(clippy::expect_used)]
        Rc::clone(
            target
                .template_contents
                .as_ref()
                .expect("the tree builder asks templates only"),
        )
    }

    fn same_node(&self, x: &Handle, y: &Handle) -> bool {
        Rc::ptr_eq(x, y)
    }

    fn set_quirks_mode(&self, _mode: QuirksMode) {}

    fn add_attrs_if_missing(&self, _target: &Handle, _attrs: Vec<Attribute>) {}

    fn remove_from_parent(&self, target: &Handle) {
        detach(target);
    }

    fn reparent_children(&self, node: &Handle, new_parent: &Handle) {
        let children = std::mem::take(&mut *node.children.borrow_mut());
        for child in children.into_iter().filter_map(|child| child.upgrade()) {
            *child.parent.borrow_mut() = Weak::new();
            attach(new_parent, &child);
        }
    }

    fn is_mathml_annotation_xml_integration_point(&self, handle: &Handle) -> bool {
        handle.integration_point
    }
}
