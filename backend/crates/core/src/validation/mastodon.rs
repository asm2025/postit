//! Mastodon's weighted text count: links and mentions count by Mastodon's own grammar.

use unicode_segmentation::UnicodeSegmentation;

use super::text::is_url_trailing;

/// A clear link counts this much, whichever link grammar a server uses.
const LINK_WEIGHT: u32 = 23;
/// The most a server's link grammar can add over the text counted as it is.
const UNCLEAR_LINK_EXTRA: u32 = 12;
/// Longest token checked as a clear link, in characters.
const MAX_LINK_CHARS: usize = 2_000;

/// Common top-level domains both Mastodon link grammars see as the end of a host.
pub const COMMON_TLDS: &[&str] = &[
    "com",
    "org",
    "net",
    "edu",
    "gov",
    "mil",
    "int",
    "info",
    "biz",
    "name",
    "pro",
    "aero",
    "coop",
    "museum",
    "jobs",
    "mobi",
    "travel",
    "cat",
    "tel",
    "asia",
    "post",
    "io",
    "ai",
    "app",
    "dev",
    "tech",
    "online",
    "site",
    "website",
    "blog",
    "shop",
    "store",
    "news",
    "media",
    "social",
    "cloud",
    "host",
    "space",
    "live",
    "world",
    "life",
    "today",
    "email",
    "design",
    "studio",
    "agency",
    "digital",
    "network",
    "solutions",
    "services",
    "systems",
    "software",
    "group",
    "company",
    "center",
    "uk",
    "us",
    "ca",
    "au",
];

/// Labels that, before a two-letter domain, form a public suffix Mastodon 5.0 does not link.
const PUBLIC_SUFFIX_LABELS: &[&str] = &[
    "co", "com", "net", "org", "gov", "edu", "ac", "ne", "or", "go",
];

struct Scheme {
    len: usize,
    lowercase: bool,
}

/// The link scheme at `text`'s start, in any case.
fn scheme_at(text: &str) -> Option<Scheme> {
    let bytes = text.as_bytes();
    if bytes.len() >= 8 && bytes[..8].eq_ignore_ascii_case(b"https://") {
        Some(Scheme {
            len: 8,
            lowercase: &bytes[..8] == b"https://",
        })
    } else if bytes.len() >= 7 && bytes[..7].eq_ignore_ascii_case(b"http://") {
        Some(Scheme {
            len: 7,
            lowercase: &bytes[..7] == b"http://",
        })
    } else {
        None
    }
}

fn graphemes(text: &str) -> u32 {
    u32::try_from(text.graphemes(true).count()).unwrap_or(u32::MAX)
}

/// Whether `c` may appear in a clear link's path or query.
fn is_rest_char(c: char) -> bool {
    c.is_ascii_alphanumeric()
        || matches!(
            c,
            '/' | '_' | '-' | '.' | '=' | '&' | '?' | '%' | '+' | '~' | '#'
        )
}

fn rest_is_clear(rest: &str) -> bool {
    let mut chars = rest.chars();
    let Some(first) = chars.next() else {
        return true;
    };
    if first != '/' && first != '?' {
        return false;
    }
    let mut previous = first;
    for c in chars {
        if c == '@' {
            if previous != '/' {
                return false;
            }
        } else if !is_rest_char(c) {
            return false;
        }
        previous = c;
    }
    true
}

fn host_is_clear(host: &str) -> bool {
    let labels: Vec<&str> = host.split('.').collect();
    if !(2..=5).contains(&labels.len()) {
        return false;
    }
    for label in &labels {
        if label.is_empty()
            || label.starts_with('-')
            || label.ends_with('-')
            || !label
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-')
            || label[..4.min(label.len())].eq_ignore_ascii_case("xn--")
        {
            return false;
        }
    }
    let Some(last) = labels.last() else {
        return false;
    };
    if !COMMON_TLDS.iter().any(|tld| last.eq_ignore_ascii_case(tld)) {
        return false;
    }
    if labels.len() == 2
        && labels[1].len() == 2
        && labels[1].bytes().all(|b| b.is_ascii_alphabetic())
    {
        let first = labels[0];
        if PUBLIC_SUFFIX_LABELS
            .iter()
            .any(|label| first.eq_ignore_ascii_case(label))
        {
            return false;
        }
    }
    true
}

/// The trailing punctuation of a clear link token, or `None` when the token is not clear.
fn clear_link_trailing(token: &str) -> Option<&str> {
    let bytes = token.as_bytes();
    let scheme_len = if bytes.starts_with(b"https://") {
        8
    } else if bytes.starts_with(b"http://") {
        7
    } else {
        return None;
    };
    let mut trimmed_end = token.len();
    while let Some((at, c)) = token[..trimmed_end].char_indices().next_back() {
        if is_url_trailing(c) {
            trimmed_end = at;
        } else {
            break;
        }
    }
    let trimmed = &token[..trimmed_end];
    let trailing = &token[trimmed_end..];
    if trimmed.len() < scheme_len {
        return None;
    }
    let after_scheme = &trimmed[scheme_len..];
    let authority_end = after_scheme.find(['/', '?']).unwrap_or(after_scheme.len());
    let authority = &after_scheme[..authority_end];
    let rest = &after_scheme[authority_end..];
    let host = match authority.split_once(':') {
        Some((host, port)) => {
            if port.is_empty() || !port.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            let port: u32 = port.parse().ok()?;
            if !(1..=65_535).contains(&port) {
                return None;
            }
            host
        }
        None => authority,
    };
    if !host_is_clear(host) || !rest_is_clear(rest) {
        return None;
    }
    if !trimmed
        .chars()
        .next_back()
        .is_some_and(|c| c.is_ascii_alphanumeric() || c == '/')
    {
        return None;
    }
    Some(trailing)
}

/// The end of the whole mention and the end of its `@user` part, when a mention is clear at `at`.
fn clear_mention(text: &str, at: usize) -> Option<(usize, usize)> {
    let before = text[..at].chars().next_back();
    let boundary = match before {
        None => true,
        Some(c) => c.is_whitespace() || c == '(',
    };
    if !boundary {
        return None;
    }
    let bytes = text.as_bytes();
    if bytes.get(at) != Some(&b'@') {
        return None;
    }
    let mut cursor = at + 1;
    let user_start = cursor;
    while cursor < bytes.len() && (bytes[cursor].is_ascii_alphanumeric() || bytes[cursor] == b'_') {
        cursor += 1;
    }
    let user_end = cursor;
    if user_end == user_start || bytes.get(cursor) != Some(&b'@') {
        return None;
    }
    cursor += 1;
    loop {
        let word_start = cursor;
        while cursor < bytes.len() && bytes[cursor].is_ascii_alphanumeric() {
            cursor += 1;
        }
        if cursor == word_start {
            return None;
        }
        if cursor + 1 < bytes.len()
            && matches!(bytes[cursor], b'.' | b'-')
            && bytes[cursor + 1].is_ascii_alphanumeric()
        {
            cursor += 1;
            continue;
        }
        break;
    }
    let end = cursor;
    let rest = &text[end..];
    let clear = match rest.chars().next() {
        None => true,
        Some(c) if c.is_whitespace() => true,
        Some(c) if matches!(c, '.' | ',' | '!' | '?' | ';' | ':' | ')' | '"' | '\'') => {
            match rest[c.len_utf8()..].chars().next() {
                None => true,
                Some(next) => next.is_whitespace(),
            }
        }
        Some(_) => false,
    };
    clear.then_some((end, user_end))
}

/// Mastodon's weighted count: grapheme clusters after a clear link counts 23, a clear
/// mention `@user@domain` counts as `@user`, and any other `http://` or `https://` adds 12.
///
/// Where the two Mastodon link grammars may disagree, the text counts as it is plus 12, so the
/// count may be too high but never too low.
#[must_use]
pub fn mastodon_weighted(text: &str) -> u32 {
    let mut total: u32 = 0;
    let mut plain_start = 0usize;
    let mut at = 0usize;
    while at < text.len() {
        if let Some(scheme) = scheme_at(&text[at..]) {
            let boundary = match text[..at].chars().next_back() {
                None => true,
                Some(c) => c.is_whitespace() || matches!(c, '(' | '"'),
            };
            let token_end = text[at..]
                .find(char::is_whitespace)
                .map_or(text.len(), |n| at + n);
            let token = &text[at..token_end];
            if boundary
                && scheme.lowercase
                && token.chars().count() <= MAX_LINK_CHARS
                && let Some(trailing) = clear_link_trailing(token)
            {
                total = total.saturating_add(graphemes(&text[plain_start..at]));
                total = total.saturating_add(LINK_WEIGHT);
                total = total.saturating_add(graphemes(trailing));
                at = token_end;
                plain_start = token_end;
                continue;
            }
            total = total.saturating_add(UNCLEAR_LINK_EXTRA);
            at += scheme.len;
            continue;
        }
        if let Some((end, user_end)) = clear_mention(text, at) {
            total = total.saturating_add(graphemes(&text[plain_start..at]));
            total = total.saturating_add(graphemes(&text[at..user_end]));
            at = end;
            plain_start = end;
            continue;
        }
        at += text[at..].chars().next().map_or(1, char::len_utf8);
    }
    total.saturating_add(graphemes(&text[plain_start..]))
}
