//! The account's credentials: the handle, the app password, and the server.
//!
//! The app password must have the form Bluesky's app passwords have, `xxxx-xxxx-xxxx-xxxx`.
//! Anything else is refused before any call, so an account password never reaches a server.
//! The server is kept as its `https` origin; a pasted address is reduced to its host.

use std::fmt;

use postit_core::{AgentError, CredentialFields, Message};
use secrecy::{ExposeSecret, SecretString};
use serde_json::Value;
use url::{Host, Url};

/// The default server.
pub const DEFAULT_SERVER: &str = "bsky.social";

/// The parsed credentials, with the password kept secret.
pub struct Parsed {
    /// The tidied handle, lowercased and without a leading `@`.
    pub handle: String,
    /// The app password.
    pub app_password: SecretString,
    /// The typed server's `https` origin.
    pub server: Url,
}

impl fmt::Debug for Parsed {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Parsed")
            .field("handle", &self.handle)
            .field("app_password", &"[redacted]")
            .field("server", &self.server)
            .finish()
    }
}

/// The error for a field that cannot be used; it names the field, never its value.
pub(crate) fn invalid(field: &str) -> AgentError {
    AgentError::InvalidCredentials {
        field: Some(field.to_owned()),
        reason: None,
    }
}

/// The error for a field with the agent's own explanation.
pub(crate) fn invalid_with_reason(field: &str, reason: Message) -> AgentError {
    AgentError::InvalidCredentials {
        field: Some(field.to_owned()),
        reason: Some(reason),
    }
}

/// Whether `c` is a Unicode bidirectional formatting mark, often carried by text copied from a
/// right-to-left interface.
fn is_direction_mark(c: char) -> bool {
    matches!(
        c,
        '\u{200E}' | '\u{200F}' | '\u{202A}'..='\u{202E}' | '\u{2066}'..='\u{2069}'
    )
}

fn trim_invisible(text: &str) -> &str {
    text.trim_matches(|c: char| c.is_whitespace() || is_direction_mark(c))
}

fn tidy_handle(raw: &str) -> String {
    let mut rest = trim_invisible(raw);
    if let Some(after_at) = rest.strip_prefix('@') {
        rest = trim_invisible(after_at);
    }
    rest.to_owned()
}

/// Whether `handle` has the form of a Bluesky handle: a domain name of two or more labels whose
/// last one starts with a letter, so `7.30pm` is not a handle.
pub(crate) fn valid_handle(handle: &str) -> bool {
    if handle.is_empty() || handle.len() > 253 || !handle.is_ascii() {
        return false;
    }
    let labels: Vec<&str> = handle.split('.').collect();
    if labels.len() < 2 {
        return false;
    }
    if !labels
        .last()
        .and_then(|label| label.bytes().next())
        .is_some_and(|first| first.is_ascii_alphabetic())
    {
        return false;
    }
    labels.iter().all(|label| {
        !label.is_empty()
            && label.len() <= 63
            && label
                .as_bytes()
                .first()
                .is_some_and(u8::is_ascii_alphanumeric)
            && label
                .as_bytes()
                .last()
                .is_some_and(u8::is_ascii_alphanumeric)
            && label
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-')
    })
}

fn app_password_shape(password: &str) -> bool {
    let groups: Vec<&str> = password.split('-').collect();
    groups.len() == 4
        && groups
            .iter()
            .all(|group| group.len() == 4 && group.bytes().all(|b| b.is_ascii_alphanumeric()))
}

/// The message for a password that is not an app password.
pub(crate) fn app_password_form() -> Message {
    crate::message(
        "app_password_form",
        "Use an app password, not your account password.",
    )
}

fn default_server() -> Url {
    Url::parse(&format!("https://{DEFAULT_SERVER}"))
        .unwrap_or_else(|e| unreachable!("the default server URL parses: {e}"))
}

/// The `https` origin of an absolute URL: scheme, host, and explicit non-default port only.
pub(crate) fn https_origin(url: &Url) -> Option<Url> {
    if url.scheme() != "https"
        || url.host().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
    {
        return None;
    }
    let mut text = String::from("https://");
    match url.host()? {
        Host::Domain(domain) => text.push_str(domain),
        Host::Ipv4(ip) => text.push_str(&ip.to_string()),
        Host::Ipv6(ip) => {
            text.push('[');
            text.push_str(&ip.to_string());
            text.push(']');
        }
    }
    if let Some(port) = url.port() {
        text.push(':');
        text.push_str(&port.to_string());
    }
    Url::parse(&text).ok()
}

fn parse_server_text(raw: &str) -> Option<Url> {
    let lower = raw.to_ascii_lowercase();
    let parsed = if lower.starts_with("https://") {
        Url::parse(raw).ok()?
    } else if raw.contains("://") {
        return None;
    } else {
        if raw
            .chars()
            .any(|c| c.is_whitespace() || matches!(c, '/' | '?' | '#' | '@'))
        {
            return None;
        }
        Url::parse(&format!("https://{raw}")).ok()?
    };
    https_origin(&parsed)
}

fn server(fields: &CredentialFields) -> Result<Url, AgentError> {
    let raw = match fields.get_plain("server") {
        None | Some(Value::Null) => return Ok(default_server()),
        Some(Value::String(raw)) => trim_invisible(raw),
        Some(_) => return Err(invalid("server")),
    };
    if raw.is_empty() {
        return Ok(default_server());
    }
    parse_server_text(raw).ok_or_else(|| invalid("server"))
}

/// Reads the account from its stored fields.
///
/// # Errors
/// [`AgentError::InvalidCredentials`] naming `handle`, `app_password`, or `server`.
pub fn parse(fields: &CredentialFields) -> Result<Parsed, AgentError> {
    let handle = fields
        .get_plain("handle")
        .and_then(Value::as_str)
        .map(tidy_handle)
        .filter(|handle| valid_handle(handle))
        .map(|handle| handle.to_ascii_lowercase())
        .ok_or_else(|| invalid("handle"))?;

    let app_password = fields
        .get_secret("app_password")
        .ok_or_else(|| invalid_with_reason("app_password", app_password_form()))?;
    let password = trim_invisible(app_password.expose_secret());
    if !app_password_shape(password) {
        return Err(invalid_with_reason("app_password", app_password_form()));
    }
    let app_password = SecretString::from(password.to_owned());

    let server = server(fields)?;
    Ok(Parsed {
        handle,
        app_password,
        server,
    })
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use std::collections::BTreeMap;

    use serde_json::Map;

    use super::*;

    fn fields(handle: &str, password: &str, server: Option<&str>) -> CredentialFields {
        let mut plain = Map::new();
        plain.insert("handle".to_owned(), serde_json::json!(handle));
        if let Some(server) = server {
            plain.insert("server".to_owned(), serde_json::json!(server));
        }
        let secret = BTreeMap::from([(
            "app_password".to_owned(),
            SecretString::from(password.to_owned()),
        )]);
        CredentialFields::from_parts(plain, secret)
    }

    #[test]
    fn debug_hides_the_password() {
        let parsed = parse(&fields("ann.bsky.social", "abcd-efgh-ijkl-mnop", None)).unwrap();
        let shown = format!("{parsed:?}");
        assert!(!shown.contains("abcd-efgh-ijkl-mnop"), "{shown}");
        assert!(shown.contains("[redacted]"), "{shown}");
    }

    #[test]
    fn a_handle_ends_in_a_label_that_starts_with_a_letter() {
        for handle in ["ann.bsky.social", "7eleven.com", "shop.x1"] {
            assert!(valid_handle(handle), "{handle}");
        }
        for text in ["7.30", "7.30pm", "ann.bsky.1st", "ann", "ann."] {
            assert!(!valid_handle(text), "{text}");
        }
    }
}
