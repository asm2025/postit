//! Rich-text facets: links, hashtags, and mention candidates, with UTF-8 byte ranges.
//!
//! [`find_facets`] reads the text alone. Mentions are resolved to DIDs separately, before
//! anything is posted; a handle that does not exist stays plain text.

use std::collections::HashMap;

use serde_json::{Value, json};

use crate::credentials::valid_handle;

/// What a raw facet marks in the text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FacetKind {
    /// An `http://` or `https://` URL.
    Link,
    /// An `@handle.domain` mention, with the handle without its leading `@`.
    Mention { handle: String },
    /// A `#tag`, with the tag without its leading `#`.
    Tag { tag: String },
}

/// A facet's byte range in the text and what it marks.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawFacet {
    /// The first byte of the marked text.
    pub start: usize,
    /// The byte just after the marked text.
    pub end: usize,
    /// What the range marks.
    pub kind: FacetKind,
}

fn starts_with_link_scheme(rest: &str) -> Option<usize> {
    if rest
        .get(..7)
        .is_some_and(|head| head.eq_ignore_ascii_case("http://"))
    {
        Some(7)
    } else if rest
        .get(..8)
        .is_some_and(|head| head.eq_ignore_ascii_case("https://"))
    {
        Some(8)
    } else {
        None
    }
}

fn link_boundary_before(text: &str, index: usize) -> bool {
    match text[..index].chars().next_back() {
        None => true,
        Some(c) => !(c.is_ascii_alphanumeric() || c == '_'),
    }
}

/// Whether a character ends a link without a space: punctuation, CJK text, and fullwidth
/// forms (Japanese text often follows a URL directly).
fn ends_link(ch: char) -> bool {
    let code = ch as u32;
    ch.is_whitespace()
        || matches!(ch, '。' | '、' | '，' | '．' | '）' | '<' | '>' | '"' | '`')
        || matches!(
            code,
            0x3040..=0x30FF
                | 0x31F0..=0x31FF
                | 0x3400..=0x4DBF
                | 0x4E00..=0x9FFF
                | 0xAC00..=0xD7AF
                | 0xF900..=0xFAFF
                | 0x20000..=0x2A6DF
                | 0xFF00..=0xFFEF
        )
}

fn scan_link(text: &str, start: usize, scheme_len: usize) -> Option<usize> {
    let mut end = start;
    while end < text.len() {
        let ch = text[end..].chars().next()?;
        if ends_link(ch) {
            break;
        }
        end += ch.len_utf8();
    }
    loop {
        let candidate = &text[start..end];
        let Some(last) = candidate.chars().next_back() else {
            break;
        };
        if matches!(
            last,
            ',' | '.' | ';' | ':' | '!' | '?' | '。' | '、' | '，' | '）' | '．' | '\''
        ) {
            end -= last.len_utf8();
            continue;
        }
        if last == ')' {
            let opens = candidate.matches('(').count();
            let closes = candidate.matches(')').count();
            if closes > opens {
                end -= 1;
                continue;
            }
        }
        break;
    }
    (end > start + scheme_len).then_some(end)
}

fn mention_boundary_before(text: &str, index: usize) -> bool {
    match text[..index].chars().next_back() {
        None => true,
        Some(c) => !(c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '.' | '%' | '+')),
    }
}

fn scan_mention(text: &str, at: usize) -> Option<(usize, String)> {
    let mut end = at;
    while end < text.len() {
        let ch = text[end..].chars().next()?;
        if ch.is_ascii_alphanumeric() || matches!(ch, '.' | '-' | '_') {
            end += ch.len_utf8();
        } else {
            break;
        }
    }
    loop {
        let candidate = &text[at..end];
        let last = candidate.chars().next_back()?;
        if matches!(last, '.' | '-' | '_') {
            end -= last.len_utf8();
        } else {
            break;
        }
    }
    let handle = &text[at..end];
    valid_handle(handle).then(|| (end, handle.to_owned()))
}

fn tag_boundary_before(text: &str, index: usize) -> bool {
    match text[..index].chars().next_back() {
        None => true,
        Some(c) => !(c.is_alphanumeric() || c == '_' || c == '#'),
    }
}

fn is_mark(c: char) -> bool {
    matches!(c, '\u{0300}'..='\u{036F}' | '\u{1AB0}'..='\u{1AFF}' | '\u{1DC0}'..='\u{1DFF}' | '\u{FE20}'..='\u{FE2F}')
}

fn scan_tag(text: &str, at: usize) -> Option<(usize, String)> {
    let mut end = at;
    while end < text.len() {
        let ch = text[end..].chars().next()?;
        if ch.is_alphanumeric() || ch == '_' || is_mark(ch) {
            end += ch.len_utf8();
        } else {
            break;
        }
    }
    let tag = &text[at..end];
    if tag.is_empty() || tag.chars().all(char::is_numeric) {
        return None;
    }
    Some((end, tag.to_owned()))
}

/// Finds the link, mention, and tag candidates in `text` with UTF-8 byte ranges.
#[must_use]
pub fn find_facets(text: &str) -> Vec<RawFacet> {
    let mut facets = Vec::new();
    let mut index = 0;
    while index < text.len() {
        let rest = &text[index..];
        if let Some(scheme_len) = starts_with_link_scheme(rest)
            && link_boundary_before(text, index)
            && let Some(end) = scan_link(text, index, scheme_len)
        {
            facets.push(RawFacet {
                start: index,
                end,
                kind: FacetKind::Link,
            });
            index = end;
            continue;
        }
        let Some(ch) = rest.chars().next() else {
            break;
        };
        if ch == '@'
            && mention_boundary_before(text, index)
            && let Some((end, handle)) = scan_mention(text, index + 1)
        {
            facets.push(RawFacet {
                start: index,
                end,
                kind: FacetKind::Mention { handle },
            });
            index = end;
            continue;
        }
        if ch == '#'
            && tag_boundary_before(text, index)
            && let Some((end, tag)) = scan_tag(text, index + 1)
        {
            facets.push(RawFacet {
                start: index,
                end,
                kind: FacetKind::Tag { tag },
            });
            index = end;
            continue;
        }
        index += ch.len_utf8();
    }
    facets
}

fn facet(byte_start: usize, byte_end: usize, feature: &Value) -> Value {
    json!({
        "$type": "app.bsky.richtext.facet",
        "index": {
            "byteStart": byte_start,
            "byteEnd": byte_end,
        },
        "features": [feature.clone()],
    })
}

/// Builds the record's `facets` array. Mentions that did not resolve are left plain text.
pub(crate) fn render(
    text: &str,
    raw: &[RawFacet],
    resolved: &HashMap<String, Option<String>>,
) -> Vec<Value> {
    raw.iter()
        .filter_map(|raw| match &raw.kind {
            FacetKind::Link => Some(facet(
                raw.start,
                raw.end,
                &json!({
                    "$type": "app.bsky.richtext.facet#link",
                    "uri": &text[raw.start..raw.end],
                }),
            )),
            FacetKind::Mention { handle } => {
                let did = resolved.get(handle)?.as_deref()?;
                Some(facet(
                    raw.start,
                    raw.end,
                    &json!({
                        "$type": "app.bsky.richtext.facet#mention",
                        "did": did,
                    }),
                ))
            }
            FacetKind::Tag { tag } => Some(facet(
                raw.start,
                raw.end,
                &json!({
                    "$type": "app.bsky.richtext.facet#tag",
                    "tag": tag,
                }),
            )),
        })
        .collect()
}
