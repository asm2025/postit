//! The raw HTML block: sanitized with `ammonia`, its links and merge tags found, and its plain
//! text derived with `html2text`.
//!
//! The renderer's sentinels are chosen per compile attempt, after this runs, so the sanitizer
//! writes none. It hands the renderer [`HtmlPart`]s instead: sanitized markup written as is,
//! links (checked like every other block's, so a campaign send tracks them), and merge tags.
//! `ammonia`'s attribute filter cannot fail, so it records each link and each refused merge
//! tag in a side list and puts an index marker in the link's place, which the second pass
//! splits on.

use std::borrow::Cow;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::{Arc, Mutex, PoisonError};

use ammonia::{Builder, UrlRelative};
use url::Url;

use super::merge::{MergeError, MergeTemplate, Part};
use super::parse_cost::{Limits, parse_work};
use super::{LINK_SCHEMES, RenderError, checked_url};
use crate::descriptor::MAX_HTML_BYTES;

/// The most a raw HTML block may hold as written, in bytes. A larger block is refused before
/// it is sanitized; the rendered size limit still applies to the whole mail afterwards.
pub const HTML_BLOCK_MAX_BYTES: usize = 102_400;

/// The scheme of a link marker, which never leaves the sanitizer.
const MARKER_SCHEME: &str = "x-postit-link";
/// The deepest tag nesting a block may have. `mrml` recurses once per element when it parses
/// and renders `mj-raw`, so a paste of thousands of nested tags would overflow its stack.
const MAX_DEPTH: usize = 64;
/// The most parsing work a block may take, counted by [`parse_work`] before it is sanitized,
/// in a dry run of exactly the parse `ammonia` does. Measured in release on 100 KiB inputs:
/// realistic newsletter, legacy table, Word, and link-grid HTML counts 2,500 to 16,800
/// elements with at most 154,000 attribute work, 53 KB of attribute values, and depth 17. With
/// these limits, [`MAX_SANITIZED_BYTES`], and the document's raw HTML cap, and with merge values
/// within [`MERGE_VALUE_MAX_CHARS`](postit_core::MERGE_VALUE_MAX_CHARS), the costliest input
/// measured took about 0.5 s (a refused tag of 26,600 attributes, read whole by the tokenizer)
/// and at most 67 MB to compile and render for one recipient, refused or not. The final depth
/// cap, [`MAX_DEPTH`], is separate.
const PARSE_LIMITS: Limits = Limits {
    elements: 50_000,
    attributes: 500_000,
    element_attributes: 1_000,
    attribute_bytes: 1_000_000,
    depth: 256,
};

/// The most sanitized markup a document's raw HTML blocks may make together, checked after each
/// block is sanitized and before its plain text is derived or it is rendered: three times the
/// rendered mail's limit. That leaves room for link markers and for a legacy paste whose
/// unclosed tags the parser reopens (one measured at 233 KB from 100 KiB written), while a mail
/// holding that much could never be sent anyway.
pub(crate) const MAX_SANITIZED_BYTES: usize = 3 * MAX_HTML_BYTES;

/// The most rows or columns a table cell may span; a larger `rowspan` or `colspan` is
/// lowered to it, and one with no number is dropped ([`span`]), so no mail client is asked to lay
/// out a 65,534-row cell. The plain text reads no spans at all ([`plain_text`]).
const MAX_SPAN: u32 = 64;

/// The kept tags that are void: they open no element.
const VOID: [&str; 4] = ["br", "col", "hr", "img"];

/// Marker attempts before giving up; a collision on the first is already about 2^-64.
const ATTEMPTS: usize = 4;

/// The tags an email may use. Everything else is removed and its text kept, except the
/// [`CLEAN_CONTENT`] tags, which go with their content.
const TAGS: [&str; 33] = [
    "table", "caption", "colgroup", "col", "thead", "tbody", "tfoot", "tr", "td", "th", "p", "div",
    "span", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "a", "img", "br", "hr", "strong",
    "em", "b", "i", "u", "center", "font",
];

/// The attributes any kept tag may carry. `href` (on `a`) and `src` and `alt` (on `img`) are
/// allowed on their tags only.
const ATTRIBUTES: [&str; 13] = [
    "style",
    "align",
    "valign",
    "width",
    "height",
    "bgcolor",
    "border",
    "cellpadding",
    "cellspacing",
    "colspan",
    "rowspan",
    "title",
    "dir",
];

/// Tags removed together with everything inside them.
const CLEAN_CONTENT: [&str; 15] = [
    "script", "style", "iframe", "frame", "frameset", "noframes", "object", "applet", "noscript",
    "template", "title", "textarea", "select", "svg", "math",
];

/// What a `style` attribute must not hold, once CSS-unescaped, lowercased, and stripped of
/// comments and whitespace: anything that loads a resource or runs code. Such a `style` is
/// dropped whole, so a background image cannot get around the `https` image rule.
/// [`STYLE_PROPERTY_REFUSED`] and [`moves_over_footer`] name the declarations refused the same
/// way.
const STYLE_REFUSED: [&str; 10] = [
    "url(",
    "image(",
    "image-set(",
    "cross-fade(",
    "element(",
    "src(",
    "expression(",
    "@import",
    "behavior:",
    "-moz-binding",
];

/// The properties a `style` attribute must not set, matched as a declaration's whole property
/// name: each could move a block over the footer and its unsubscribe link. A `margin` property
/// with a negative value is refused for the same reason ([`moves_over_footer`]).
const STYLE_PROPERTY_REFUSED: [&str; 9] = [
    "position",
    "transform",
    "-webkit-transform",
    "-moz-transform",
    "-ms-transform",
    "-o-transform",
    "translate",
    "rotate",
    "scale",
];

/// One piece of a sanitized block, in document order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum HtmlPart {
    /// Sanitized markup (or, in the text part, plain text), written as is.
    Markup(String),
    /// A link, tracked on a campaign send.
    Link(Url),
    /// A merge tag, its name and fallback decoded once so the renderer escapes them once.
    Field {
        name: String,
        fallback: Option<String>,
    },
}

/// A raw HTML block, sanitized: the parts of its HTML and of its plain text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct SanitizedHtml {
    pub html: Vec<HtmlPart>,
    pub text: Vec<HtmlPart>,
}

/// What the attribute filter found.
#[derive(Default)]
struct Found {
    links: Vec<Url>,
    refused: bool,
}

/// Sanitizes `input`, the raw HTML of the block at `path` (such as `email.blocks[2].html`).
///
/// # Errors
/// [`RenderError::HtmlTooLarge`] for input over [`HTML_BLOCK_MAX_BYTES`], before anything
/// else; [`RenderError::HtmlTooComplex`] for raw input whose parse passes [`PARSE_LIMITS`],
/// before it is sanitized; [`RenderError::MergeTagInUrl`] for a merge tag in any attribute but
/// `alt` and `title` (raw, percent-encoded, or CSS-escaped); [`RenderError::MergeTag`] for a
/// merge tag that does not parse or that spans markup, or one the plain text would fill but
/// the HTML shows as written; [`RenderError::HtmlSanitizedTooLarge`] once the document's
/// sanitized markup passes [`MAX_SANITIZED_BYTES`]; [`RenderError::HtmlTooDeep`] for tags nested
/// deeper than [`MAX_DEPTH`].
///
/// `sanitized` is the markup the document's earlier blocks made; this block's is added to it.
pub(crate) fn sanitize(
    input: &str,
    path: &str,
    sanitized: &mut usize,
) -> Result<SanitizedHtml, RenderError> {
    sanitize_with(input, path, sanitized, super::mjml::random_prefix)
}

/// [`sanitize`], with the marker's random part from `random`.
fn sanitize_with(
    input: &str,
    path: &str,
    sanitized: &mut usize,
    mut random: impl FnMut() -> String,
) -> Result<SanitizedHtml, RenderError> {
    if input.len() > HTML_BLOCK_MAX_BYTES {
        return Err(RenderError::HtmlTooLarge {
            path: path.to_owned(),
            actual_bytes: input.len(),
        });
    }
    let too_deep = || RenderError::HtmlTooDeep {
        path: path.to_owned(),
        max_depth: MAX_DEPTH,
    };
    if parse_work(input, &PARSE_LIMITS).exceeds(&PARSE_LIMITS) {
        return Err(RenderError::HtmlTooComplex {
            path: path.to_owned(),
            max_elements: PARSE_LIMITS.elements,
            max_attributes: PARSE_LIMITS.attributes,
            max_element_attributes: PARSE_LIMITS.element_attributes,
            max_attribute_bytes: PARSE_LIMITS.attribute_bytes,
            max_parse_depth: PARSE_LIMITS.depth,
        });
    }
    for _ in 0..ATTEMPTS {
        // A marker is an absolute URL, or `ammonia` would drop it as a relative link.
        let prefix = format!("{MARKER_SCHEME}:{}", random());
        let found = Arc::new(Mutex::new(Found::default()));
        let markup = builder(&prefix, Arc::clone(&found))
            .clean(input)
            .to_string();
        let found = std::mem::take(&mut *found.lock().unwrap_or_else(PoisonError::into_inner));
        if found.refused {
            return Err(RenderError::MergeTagInUrl {
                path: path.to_owned(),
            });
        }
        let total = *sanitized + markup.len();
        if total > MAX_SANITIZED_BYTES {
            return Err(RenderError::HtmlSanitizedTooLarge {
                path: path.to_owned(),
                max_bytes: MAX_SANITIZED_BYTES,
                actual_bytes: total,
            });
        }
        // `mrml` parses and renders `mj-raw` content recursively, so deep nesting would
        // overflow its stack; nothing that deep reaches it.
        if depth(&markup) > MAX_DEPTH {
            return Err(too_deep());
        }
        if markup.matches(&prefix).count() != found.links.len() {
            // The input itself holds the marker prefix: try another.
            continue;
        }
        let markup = drop_bare_images(&markup);
        let text = plain_text(&markup)?;
        let split = Split {
            prefix: &prefix,
            links: &found.links,
            path,
        };
        let html = split.parts(&markup, true)?;
        let text = split.parts(&text, false)?;
        // Markup between two braces (`<b>{</b>{name}}`) shows a tag as written in the HTML, but
        // the plain text joins it into one it would fill: the two parts would differ.
        let fields = |parts: &[HtmlPart]| {
            parts
                .iter()
                .filter(|p| matches!(p, HtmlPart::Field { .. }))
                .count()
        };
        if fields(&text) > fields(&html) {
            return Err(RenderError::MergeTag {
                path: path.to_owned(),
                error: MergeError::BadName { at: 0 },
            });
        }
        *sanitized = total;
        return Ok(SanitizedHtml { html, text });
    }
    Err(RenderError::Compile)
}

/// The sanitizer: [`TAGS`] and [`ATTRIBUTES`], links in [`LINK_SCHEMES`] only (relative ones
/// dropped), comments stripped, and [`filter`] over every attribute left.
fn builder(prefix: &str, found: Arc<Mutex<Found>>) -> Builder<'static> {
    let mut builder = Builder::empty();
    builder
        .tags(HashSet::from(TAGS))
        .clean_content_tags(HashSet::from(CLEAN_CONTENT))
        .generic_attributes(HashSet::from(ATTRIBUTES))
        .tag_attributes(HashMap::from([
            ("a", HashSet::from(["href"])),
            ("img", HashSet::from(["src", "alt"])),
        ]))
        .url_schemes(HashSet::from(LINK_SCHEMES))
        .url_relative(UrlRelative::Deny)
        .link_rel(None)
        .strip_comments(true);
    let prefix = prefix.to_owned();
    builder.attribute_filter(move |_element, attribute, value| {
        let mut found = found.lock().unwrap_or_else(PoisonError::into_inner);
        filter(&prefix, &mut found, attribute, value)
    });
    builder
}

/// One attribute that passed the tag and scheme rules. Merge tags stay in `alt` and `title`
/// and are refused everywhere else; an `href` becomes a marker for the link it records; an
/// `img src` must be `https`; a `style` that loads anything goes; a `rowspan` or `colspan` is
/// kept to a number up to [`MAX_SPAN`].
fn filter<'v>(
    prefix: &str,
    found: &mut Found,
    attribute: &str,
    value: &'v str,
) -> Option<Cow<'v, str>> {
    match attribute {
        "alt" | "title" => Some(Cow::Borrowed(value)),
        _ if holds_merge_tag(value) => {
            found.refused = true;
            None
        }
        "href" => {
            // Checked as every other block's link is; a refusal here only drops the `href`.
            let url = Url::parse(value)
                .ok()
                .and_then(|url| checked_url(&url, String::new).ok())?;
            let index = found.links.len();
            found.links.push(url);
            Some(Cow::Owned(format!("{prefix}{index}_")))
        }
        "src" => Url::parse(value)
            .ok()
            .filter(|url| url.scheme() == "https")
            .map(|url| Cow::Owned(url.as_str().to_owned())),
        "style" if loads_anything(value) => None,
        "rowspan" | "colspan" => span(attribute, value).map(|span| Cow::Owned(span.to_string())),
        _ => Some(Cow::Borrowed(value)),
    }
}

/// A `rowspan` or `colspan` value read as browsers read it, by the HTML spec's rules for
/// parsing non-negative integers (ASCII whitespace, an optional sign, then the leading digits:
/// `2px` and `2.5` are 2), then kept to 1 to [`MAX_SPAN`]. `rowspan=0`, which spans to the end
/// of the row group, stays 0; `colspan=0` is 1, as browsers read it. `None` when the value has
/// no digits or is negative, so the attribute is dropped.
fn span(attribute: &str, value: &str) -> Option<u32> {
    let rest = value.trim_start_matches(['\t', '\n', '\u{c}', '\r', ' ']);
    let (negative, rest) = match rest.as_bytes().first() {
        Some(b'-') => (true, &rest[1..]),
        Some(b'+') => (false, &rest[1..]),
        _ => (false, rest),
    };
    let digits = &rest[..rest.bytes().take_while(u8::is_ascii_digit).count()];
    if digits.is_empty() {
        return None;
    }
    // Every digit past the first non-zero one only makes the number larger.
    let significant = digits.trim_start_matches('0');
    if negative && !significant.is_empty() {
        return None;
    }
    // Too many digits for a `u32` is past the cap anyway.
    let read = match significant {
        "" => 0,
        number => number.parse::<u32>().unwrap_or(u32::MAX),
    };
    Some(match (attribute, read) {
        ("rowspan", 0) => 0,
        (_, read) => read.clamp(1, MAX_SPAN),
    })
}

/// Whether `value` holds `{{`, as written, percent-decoded (which also catches mixed forms
/// such as `%7B{`), or CSS-unescaped.
fn holds_merge_tag(value: &str) -> bool {
    let decoded = urlencoding::decode_binary(value.as_bytes());
    decoded.windows(2).any(|pair| pair == b"{{") || css_unescape(value).contains("{{")
}

/// Whether a `style` value holds one of [`STYLE_REFUSED`], read with its comments stripped
/// and as written. Comment stripping ignores CSS strings, so a `/*` inside a string could hide
/// what follows it; reading the value both ways leaves nothing to hide behind.
fn loads_anything(style: &str) -> bool {
    let unescaped = css_unescape(style);
    [css_unescape(&strip_css_comments(style)), unescaped]
        .iter()
        .any(|form| {
            let normalized: String = form
                .chars()
                .filter(|c| !c.is_whitespace())
                .flat_map(char::to_lowercase)
                .collect();
            STYLE_REFUSED
                .iter()
                .any(|refused| normalized.contains(refused))
                || normalized.split([';', '{']).any(moves_over_footer)
        })
}

/// Whether one normalized declaration (lowercase, no whitespace) sets a property in
/// [`STYLE_PROPERTY_REFUSED`] or gives any `margin` property a negative value. With the
/// whitespace gone a `-` in a margin value can only be a sign or arithmetic, so any `-` counts.
fn moves_over_footer(declaration: &str) -> bool {
    let Some((property, value)) = declaration.split_once(':') else {
        return false;
    };
    STYLE_PROPERTY_REFUSED.contains(&property)
        || (property.starts_with("margin") && value.contains('-'))
}

fn strip_css_comments(css: &str) -> String {
    let mut out = String::with_capacity(css.len());
    let mut rest = css;
    while let Some(start) = rest.find("/*") {
        out.push_str(&rest[..start]);
        match rest[start + 2..].find("*/") {
            Some(end) => rest = &rest[start + 2 + end + 2..],
            None => return out,
        }
    }
    out.push_str(rest);
    out
}

/// Undoes CSS escapes: `\` and up to six hex digits (and one whitespace after them) is that
/// code point, `\` and any other character is the character.
fn css_unescape(css: &str) -> String {
    let mut out = String::with_capacity(css.len());
    let mut chars = css.chars().peekable();
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        let mut code = 0_u32;
        let mut digits = 0;
        while digits < 6 {
            let Some(digit) = chars.peek().and_then(|d| d.to_digit(16)) else {
                break;
            };
            code = code * 16 + digit;
            digits += 1;
            chars.next();
        }
        if digits == 0 {
            if let Some(next) = chars.next() {
                out.push(next);
            }
            continue;
        }
        out.push(
            char::from_u32(code)
                .filter(|&c| c != '\0')
                .unwrap_or('\u{FFFD}'),
        );
        if chars.peek().is_some_and(char::is_ascii_whitespace) {
            chars.next();
        }
    }
    out
}

/// The deepest tag nesting in sanitized `markup`. The serializer escapes every `<` and `>`
/// in text and attribute values, so each `<` opens a tag; void elements open nothing.
fn depth(markup: &str) -> usize {
    let mut depth = 0_usize;
    let mut deepest = 0;
    for tag in markup.split('<').skip(1) {
        if tag.starts_with('/') {
            depth = depth.saturating_sub(1);
            continue;
        }
        let name_len = tag
            .find(|c: char| !c.is_ascii_alphanumeric())
            .unwrap_or(tag.len());
        if !VOID.contains(&&tag[..name_len]) {
            depth += 1;
            deepest = deepest.max(depth);
        }
    }
    deepest
}

/// `markup` without the `img` elements the sanitizer left with no `src` (an `http` or `data`
/// image), which would show as a broken image. Attribute values never hold `"`, `<`, or `>`
/// once serialized, so a tag's attributes are read by their quotes.
fn drop_bare_images(markup: &str) -> String {
    let mut out = String::with_capacity(markup.len());
    let mut rest = markup;
    while let Some(start) = rest.find("<img") {
        let Some(len) = rest[start..].find('>') else {
            break;
        };
        let tag = &rest[start..=start + len];
        out.push_str(&rest[..start]);
        if has_attribute(&tag[4..tag.len() - 1], "src") {
            out.push_str(tag);
        }
        rest = &rest[start + len + 1..];
    }
    out.push_str(rest);
    out
}

/// Whether serialized attributes (` a="x" b="y"`) name `wanted`.
fn has_attribute(mut attributes: &str, wanted: &str) -> bool {
    loop {
        attributes = attributes.trim_start_matches([' ', '/']);
        let name_len = attributes.find(['=', ' ', '/']).unwrap_or(attributes.len());
        if name_len == 0 {
            return false;
        }
        if &attributes[..name_len] == wanted {
            return true;
        }
        attributes = &attributes[name_len..];
        if let Some(value) = attributes.strip_prefix("=\"") {
            match value.find('"') {
                Some(end) => attributes = &value[end + 1..],
                None => return false,
            }
        }
    }
}

/// The plain text of sanitized `markup`, link markers still in place: links as footnotes,
/// tables cell by cell, and no line wrapped. No line can be longer than the markup itself, so
/// a width of its length never wraps one, which keeps a marker or a merge tag on one line.
///
/// `html2text` parses the markup, then its cells lose their `rowspan` and `colspan` before it
/// lays out tables: in raw mode the spans change no text, but `html2text` 0.17 adds a cell to
/// every row a span covers, and panics on spans that hang past a table's last row by
/// different counts.
fn plain_text(markup: &str) -> Result<String, RenderError> {
    let config = html2text::config::plain_no_decorate()
        .link_footnotes(true)
        .raw_mode(true)
        .no_link_wrapping()
        .allow_width_overflow();
    let dom = config
        .parse_html(markup.as_bytes())
        .map_err(|_| RenderError::Compile)?;
    let mut nodes = vec![Rc::clone(&dom.document)];
    while let Some(node) = nodes.pop() {
        if let html2text::Element { attrs, .. } = &node.data {
            attrs
                .borrow_mut()
                .retain(|attribute| !matches!(&*attribute.name.local, "rowspan" | "colspan"));
        }
        nodes.extend(node.children.borrow().iter().cloned());
    }
    let tree = config
        .dom_to_render_tree(&dom)
        .map_err(|_| RenderError::Compile)?;
    let text = config
        .render_to_string(tree, markup.len() + 80)
        .map_err(|_| RenderError::Compile)?;
    Ok(text.trim_matches('\n').to_owned())
}

/// Splits sanitized markup, or its text, into parts.
struct Split<'a> {
    prefix: &'a str,
    links: &'a [Url],
    path: &'a str,
}

impl Split<'_> {
    /// `source` cut at each link marker, and each piece between them at its merge tags. In
    /// markup (`html`), a tag spanning markup is refused, and a tag's name and fallback are
    /// decoded from the serializer's entities, so the renderer escapes them once.
    fn parts(&self, source: &str, html: bool) -> Result<Vec<HtmlPart>, RenderError> {
        let mut parts = Vec::new();
        let mut at = 0;
        while let Some(found) = source[at..].find(self.prefix) {
            let start = at + found;
            self.fields(&source[at..start], at, html, &mut parts)?;
            let digits_at = start + self.prefix.len();
            let digits = source[digits_at..]
                .bytes()
                .take_while(u8::is_ascii_digit)
                .count();
            let end = digits_at + digits;
            let link = source[digits_at..end]
                .parse::<usize>()
                .ok()
                .and_then(|index| self.links.get(index))
                .filter(|_| source.as_bytes().get(end) == Some(&b'_'))
                .ok_or(RenderError::Compile)?;
            parts.push(HtmlPart::Link(link.clone()));
            at = end + 1;
        }
        self.fields(&source[at..], at, html, &mut parts)?;
        Ok(parts)
    }

    fn fields(
        &self,
        chunk: &str,
        offset: usize,
        html: bool,
        parts: &mut Vec<HtmlPart>,
    ) -> Result<(), RenderError> {
        let error = |error| RenderError::MergeTag {
            path: self.path.to_owned(),
            error,
        };
        let template = MergeTemplate::parse(chunk).map_err(|e| {
            error(match e {
                MergeError::Unclosed { at } => MergeError::Unclosed { at: offset + at },
                MergeError::BadName { at } => MergeError::BadName { at: offset + at },
            })
        })?;
        for part in template.parts() {
            match part {
                Part::Literal(text) => {
                    if let Some(HtmlPart::Markup(last)) = parts.last_mut() {
                        last.push_str(text);
                    } else {
                        parts.push(HtmlPart::Markup(text.clone()));
                    }
                }
                Part::Field { name, fallback } if html => {
                    let spans_markup = |s: &str| s.contains(['<', '>']);
                    if spans_markup(name) || fallback.as_deref().is_some_and(spans_markup) {
                        return Err(error(MergeError::BadName { at: offset }));
                    }
                    parts.push(HtmlPart::Field {
                        name: decode_entities(name),
                        fallback: fallback.as_deref().map(decode_entities),
                    });
                }
                Part::Field { name, fallback } => parts.push(HtmlPart::Field {
                    name: name.clone(),
                    fallback: fallback.clone(),
                }),
            }
        }
        Ok(())
    }
}

/// Undoes the entities the HTML serializer writes in text and attribute values.
fn decode_entities(text: &str) -> String {
    const ENTITIES: [(&str, char); 6] = [
        ("&amp;", '&'),
        ("&lt;", '<'),
        ("&gt;", '>'),
        ("&quot;", '"'),
        ("&nbsp;", '\u{a0}'),
        ("&#39;", '\''),
    ];
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        rest = &rest[amp..];
        if let Some((entity, c)) = ENTITIES.iter().find(|(entity, _)| rest.starts_with(entity)) {
            out.push(*c);
            rest = &rest[entity.len()..];
        } else {
            out.push('&');
            rest = &rest[1..];
        }
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    #[test]
    fn css_escapes_are_undone() {
        assert_eq!(css_unescape(r"u\72 l("), "url(");
        assert_eq!(css_unescape(r"u\000072l("), "url(");
        assert_eq!(css_unescape(r"\u\r\l("), "url(");
        assert_eq!(css_unescape(r"\7b\7b x"), "{{x");
        assert!(loads_anything("background: U/**/RL (x)"));
        assert!(loads_anything(
            r"background-image:-webkit-image-set('a.png' 1x)"
        ));
        assert!(!loads_anything("color: red; font-weight: bold"));
    }

    #[test]
    fn entities_are_decoded_once() {
        assert_eq!(decode_entities("Tom &amp;amp; Jerry"), "Tom &amp; Jerry");
        assert_eq!(
            decode_entities("a &lt;b&gt; &quot;c&quot; & d"),
            "a <b> \"c\" & d"
        );
    }

    #[test]
    fn merge_tags_are_found_in_every_form() {
        assert!(holds_merge_tag("https://x.example/{{id}}"));
        assert!(holds_merge_tag("https://x.example/%7B%7Bid%7D%7D"));
        assert!(holds_merge_tag("https://x.example/%7b{id}}"));
        assert!(holds_merge_tag(r"color:\7b\7b c}}"));
        assert!(!holds_merge_tag("https://x.example/{id}"));
    }

    #[test]
    fn a_link_marker_in_the_input_is_retried() {
        // The input spells the first marker tried, link and all.
        let input = "<p>x-postit-link:zkaaaa_0_ <a href=\"https://a.example/\">a</a></p>";
        let mut tries = vec!["zkbbbb_".to_owned(), "zkaaaa_".to_owned()];
        let html = sanitize_with(input, "email.blocks[0].html", &mut 0, || {
            tries.pop().unwrap()
        })
        .unwrap();
        assert!(tries.is_empty(), "the second prefix was used");
        let links: Vec<_> = html
            .html
            .iter()
            .filter(|p| matches!(p, HtmlPart::Link(_)))
            .collect();
        assert_eq!(
            links,
            [&HtmlPart::Link(Url::parse("https://a.example/").unwrap())]
        );
        assert!(
            matches!(&html.html[0], HtmlPart::Markup(m) if m.contains("x-postit-link:zkaaaa_0_ ")),
            "{:?}",
            html.html
        );
        assert!(!format!("{:?}", html.text).contains("zkbbbb_"));
    }

    #[test]
    fn a_marker_that_keeps_colliding_fails_closed() {
        let input = "<p>x-postit-link:zkaaaa_0_ <a href=\"https://a.example/\">a</a></p>";
        assert_eq!(
            sanitize_with(input, "email.blocks[0].html", &mut 0, || "zkaaaa_"
                .to_owned()),
            Err(RenderError::Compile)
        );
    }

    #[test]
    fn a_comment_opened_in_a_string_hides_nothing() {
        assert!(loads_anything(
            "font-family:'/*';background:url(http://x.example/p.png)"
        ));
        assert!(loads_anything(
            "content:'/*';background:url(http://x.example/p.png);content:'*/'"
        ));
    }

    #[test]
    fn depth_counts_open_tags_only() {
        assert_eq!(
            depth("<p><b>x</b><br><img src=\"a\"></p><div><hr></div>"),
            2
        );
        assert_eq!(depth("text"), 0);
    }

    #[test]
    fn images_without_src_are_dropped() {
        assert_eq!(
            drop_bare_images("<p><img alt=\"a src=\"><img src=\"https://x/\" alt=\"\">b</p>"),
            "<p><img src=\"https://x/\" alt=\"\">b</p>"
        );
    }
}
