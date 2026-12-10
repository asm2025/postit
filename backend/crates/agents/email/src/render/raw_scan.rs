//! A cheap read of a raw HTML block before the sanitizer parses it, so a paste built to make the
//! parser slow is refused first.
//!
//! The parser's work grows with the number of start tags it reads, and with the formatting
//! elements it reopens: a formatting element left open (`<b id=1>` with no `</b>`) is copied
//! into every later block, so `k` of them before `m` paragraphs make `k × m` elements. This
//! counts both without building a tree, and errs toward counting more, never less.

use std::collections::HashMap;

/// The formatting elements the parser reopens inside later content.
const FORMATTING: [&str; 14] = [
    "a", "b", "big", "code", "em", "font", "i", "nobr", "s", "small", "strike", "strong", "tt", "u",
];

/// The non-void elements HTML parsing calls special. One open inside a formatting element makes
/// its end tag restructure the tree rather than close it, so after one of these starts, an end
/// tag is not trusted to close the formatting elements opened before it.
const SPECIAL: [&str; 73] = [
    "address",
    "applet",
    "article",
    "aside",
    "blockquote",
    "body",
    "button",
    "caption",
    "center",
    "colgroup",
    "dd",
    "details",
    "dir",
    "div",
    "dl",
    "dt",
    "fieldset",
    "figcaption",
    "figure",
    "footer",
    "form",
    "frameset",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "head",
    "header",
    "hgroup",
    "html",
    "iframe",
    "li",
    "listing",
    "main",
    "marquee",
    "menu",
    "nav",
    "noembed",
    "noframes",
    "noscript",
    "object",
    "ol",
    "p",
    "plaintext",
    "pre",
    "script",
    "search",
    "section",
    "select",
    "style",
    "summary",
    "table",
    "tbody",
    "td",
    "template",
    "textarea",
    "tfoot",
    "th",
    "thead",
    "title",
    "tr",
    "ul",
    "xmp",
    "mi",
    "mo",
    "mn",
    "ms",
    "mtext",
    "annotation-xml",
    "foreignobject",
    "desc",
];

/// Elements whose content the parser reads as text, up to their end tag.
const RAW_TEXT: [&str; 9] = [
    "script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "noscript",
];

/// How often the parser keeps the same formatting element (same name and attributes) open at
/// once: a fourth drops the first.
const SAME_KEPT: usize = 3;

/// What [`raw_counts`] found.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct RawCounts {
    /// Start tags: a `<` followed by an ASCII letter, wherever it stands (text, comments, and
    /// attribute values included), so never fewer than the parser reads.
    pub(crate) tags: usize,
    /// The most formatting elements left open at any point that the parser could reopen.
    pub(crate) open_formatting: usize,
}

enum Event<'a> {
    Start { name: &'a str, attributes: &'a str },
    End { name: &'a str },
}

fn is_one_of(list: &[&str], name: &str) -> bool {
    list.iter().any(|n| n.eq_ignore_ascii_case(name))
}

/// The tag name starting at `at`: up to whitespace, `/`, or `>`, as the parser reads it.
fn name_at(input: &str, at: usize) -> &str {
    let rest = &input[at..];
    &rest[..rest
        .find(|c: char| c.is_ascii_whitespace() || c == '/' || c == '>')
        .unwrap_or(rest.len())]
}

/// Counts `input`'s start tags and the formatting elements it leaves open.
///
/// Start tags come from every `<` followed by a letter. End tags are read only where the parser
/// surely reads markup: comments (to their first `-->` or `--!>`), CDATA, doctypes, quoted
/// attribute values (by the tokenizer's rules), and the text of `script`, `style`, and the
/// other raw-text elements are skipped, so an end tag hidden in any of them never closes
/// anything here. An end tag closes the latest formatting element of its name only when no
/// special element ([`SPECIAL`]) started since it did; the same element counts at most
/// [`SAME_KEPT`] times; and a new `a` closes the last open `a`, as the parser does.
pub(crate) fn raw_counts(input: &str) -> RawCounts {
    let bytes = input.as_bytes();
    let mut events: Vec<(usize, Event<'_>)> = Vec::new();
    for (at, _) in input.match_indices('<') {
        if bytes.get(at + 1).is_some_and(u8::is_ascii_alphabetic) {
            let name = name_at(input, at + 1);
            let after = at + 1 + name.len();
            let end = input[after..].find('>').map_or(input.len(), |e| after + e);
            let attributes = input[after..end].trim().trim_end_matches('/').trim_end();
            events.push((at, Event::Start { name, attributes }));
        }
    }
    let tags = events.len();
    for (at, name) in markup_end_tags(input) {
        events.push((at, Event::End { name }));
    }
    events.sort_by_key(|(at, _)| *at);

    let mut specials = 0_usize;
    // Per formatting name, the open elements in order: their identity and `specials` then.
    let mut open: HashMap<String, Vec<(String, usize)>> = HashMap::new();
    let mut same: HashMap<String, usize> = HashMap::new();
    let mut counted = 0_usize;
    let mut peak = 0_usize;
    let close = |identity: &str, same: &mut HashMap<String, usize>, counted: &mut usize| {
        if let Some(n) = same.get_mut(identity) {
            if *n <= SAME_KEPT {
                *counted -= 1;
            }
            *n -= 1;
        }
    };
    for (_, event) in events {
        match event {
            Event::Start { name, attributes } => {
                if is_one_of(&SPECIAL, name) {
                    specials += 1;
                }
                if !is_one_of(&FORMATTING, name) {
                    continue;
                }
                let name = name.to_ascii_lowercase();
                let stack = open.entry(name.clone()).or_default();
                if name == "a"
                    && let Some((identity, _)) = stack.pop()
                {
                    close(&identity, &mut same, &mut counted);
                }
                let identity = format!("{name} {attributes}");
                let n = same.entry(identity.clone()).or_default();
                *n += 1;
                if *n <= SAME_KEPT {
                    counted += 1;
                    peak = peak.max(counted);
                }
                stack.push((identity, specials));
            }
            Event::End { name } => {
                let Some(stack) = open.get_mut(&name.to_ascii_lowercase()) else {
                    continue;
                };
                if stack.last().is_some_and(|(_, since)| *since == specials)
                    && let Some((identity, _)) = stack.pop()
                {
                    close(&identity, &mut same, &mut counted);
                }
            }
        }
    }
    RawCounts {
        tags,
        open_formatting: peak,
    }
}

/// The formatting end tags (position and name) in `input` that stand where the parser surely
/// reads markup; anything that may be a comment, a value, or raw text is skipped.
fn markup_end_tags(input: &str) -> Vec<(usize, &str)> {
    let lower = input.to_ascii_lowercase();
    let bytes = input.as_bytes();
    let after = |from: usize, pattern: &str| {
        lower[from..]
            .find(pattern)
            .map_or(input.len(), |e| from + e + pattern.len())
    };
    let mut found = Vec::new();
    let mut at = 0;
    while let Some(off) = input[at..].find('<') {
        let start = at + off;
        let rest = &lower[start..];
        if rest.starts_with("<!--") {
            let ends = [
                lower[start + 4..].find("-->"),
                lower[start + 4..].find("--!>"),
            ];
            at = ends
                .iter()
                .flatten()
                .min()
                .map_or(input.len(), |e| start + 4 + e + 3);
            continue;
        }
        if rest.starts_with("<![cdata[") {
            at = after(start, "]]>");
            continue;
        }
        let closing = rest.starts_with("</");
        let name_start = start + 1 + usize::from(closing);
        if !bytes.get(name_start).is_some_and(u8::is_ascii_alphabetic) {
            at = if closing || rest.starts_with("<!") || rest.starts_with("<?") {
                after(start, ">")
            } else {
                start + 1
            };
            continue;
        }
        let name = name_at(input, name_start);
        at = tag_end(bytes, name_start + name.len());
        if closing {
            if is_one_of(&FORMATTING, name) {
                found.push((start, name));
            }
        } else if name.eq_ignore_ascii_case("plaintext") {
            break;
        } else if is_one_of(&RAW_TEXT, name) {
            // The text runs to the element's end tag; a script's escapes can carry it past the
            // first one, so for a script, to the last.
            let close = format!("</{}", name.to_ascii_lowercase());
            let text = &lower[at..];
            let found_at = if name.eq_ignore_ascii_case("script") {
                text.rfind(&close)
            } else {
                text.find(&close)
            };
            at = found_at.map_or(input.len(), |e| at + e);
        }
    }
    found
}

/// Just past the `>` that ends the tag whose name ends at `from`, read by the tokenizer's
/// attribute rules: a quote opens a value only where a value may start.
fn tag_end(bytes: &[u8], from: usize) -> usize {
    #[derive(Clone, Copy)]
    enum State {
        BeforeName,
        Name,
        AfterName,
        BeforeValue,
        Quoted(u8),
        AfterQuoted,
        Unquoted,
        SelfClosing,
    }
    let mut state = State::BeforeName;
    let mut i = from;
    while let Some(&b) = bytes.get(i) {
        let space = b.is_ascii_whitespace();
        state = match (state, b) {
            (State::Quoted(q), _) if b == q => State::AfterQuoted,
            (State::Quoted(q), _) => State::Quoted(q),
            (_, b'>') if !matches!(state, State::Quoted(_)) => return i + 1,
            (State::BeforeName | State::AfterName | State::AfterQuoted, _) if space => {
                if matches!(state, State::AfterName) {
                    State::AfterName
                } else {
                    State::BeforeName
                }
            }
            (State::Name, _) if space => State::AfterName,
            (State::Unquoted, _) if space => State::BeforeName,
            (State::BeforeValue, _) if space => State::BeforeValue,
            (State::BeforeName | State::Name | State::AfterName | State::AfterQuoted, b'/') => {
                State::SelfClosing
            }
            (State::Name | State::AfterName, b'=') => State::BeforeValue,
            (State::BeforeValue, b'"' | b'\'') => State::Quoted(b),
            (State::BeforeValue | State::Unquoted, _) => State::Unquoted,
            // `=` before a name starts one; a stray `/` or a character after a quoted value
            // starts the next attribute.
            (
                State::BeforeName
                | State::Name
                | State::AfterName
                | State::AfterQuoted
                | State::SelfClosing,
                _,
            ) => State::Name,
        };
        i += 1;
    }
    bytes.len()
}

#[cfg(test)]
mod tests {
    use std::fmt::Write as _;

    use super::*;

    /// `k` formatting elements, each its own.
    fn open_distinct(k: usize) -> String {
        (0..k).fold(String::new(), |mut s, i| {
            let _ = write!(s, "<b id={i}>");
            s
        })
    }

    fn counts(input: &str) -> (usize, usize) {
        let c = raw_counts(input);
        (c.tags, c.open_formatting)
    }

    #[test]
    fn start_tags_count_wherever_they_stand() {
        assert_eq!(
            counts("<p>a < b</p><!-- <div> --><i title=\"<b>\">x</i>").0,
            4
        );
        assert_eq!(counts("<B/><Font size=2><b-x><strong\n>").0, 4);
        assert_eq!(counts("<"), (0, 0));
    }

    #[test]
    fn closed_formatting_is_not_left_open() {
        assert_eq!(
            counts(&"<p><b>x</b> <font face=a>y</font></p>".repeat(50)).1,
            1
        );
        // Misnested inline tags close too.
        assert_eq!(counts(&"<b><i>x</b></i>".repeat(50)).1, 2);
        // A void element inside does not stop the end tag.
        assert_eq!(counts(&"<b id=1>x<br>y</b>".repeat(50)).1, 1);
    }

    #[test]
    fn the_same_element_left_open_counts_three_times() {
        assert_eq!(counts(&"<p><b>x</p>".repeat(50)).1, 3);
        assert_eq!(counts(&"<p><font face=a>x</p>".repeat(50)).1, 3);
    }

    #[test]
    fn a_new_link_closes_the_last() {
        assert_eq!(counts(&"<a href=x><img src=y>".repeat(50)).1, 1);
    }

    #[test]
    fn distinct_elements_left_open_all_count() {
        let open = open_distinct(40);
        assert_eq!(counts(&format!("<p>{open}</p>")).1, 40);
    }

    #[test]
    fn end_tags_the_parser_may_not_read_close_nothing() {
        let open = open_distinct(10);
        for hidden in [
            "<!-- </b> -->",
            "<!--></b>-->",
            "<p title=\"</b>\">",
            "<p a\"=\"></b>\">",
            "<style></b></style>",
            "<script></script></b></script>",
            "<![CDATA[</b>]]>",
        ] {
            let input = format!("{open}{}", hidden.repeat(10));
            assert_eq!(counts(&input).1, 10, "{hidden}");
        }
        // After a block element starts, an end tag may restructure rather than close.
        assert_eq!(counts(&format!("{open}<div>{}", "</b>".repeat(10))).1, 10);
    }
}
