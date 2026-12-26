//! The account's credentials: the server address and the access token.
//!
//! The server accepts a host name or any `https://` address on that server, and keeps only its
//! host and port. A bare `http://` address is refused before any call. The access token is
//! kept secret and never reaches a log, error, or `Debug` output.

use std::fmt;

use postit_core::{AgentError, CredentialFields, Message};
use secrecy::{ExposeSecret, SecretString};
use serde_json::Value;
use url::{Host, Url};

/// The parsed credentials, with the token kept secret.
pub struct Parsed {
    /// The server's `https` origin.
    pub server: Url,
    /// The access token.
    pub access_token: SecretString,
}

impl fmt::Debug for Parsed {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Parsed")
            .field("server", &self.server)
            .field("access_token", &"[redacted]")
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
        Some(Value::String(raw)) => trim_invisible(raw),
        _ => return Err(invalid("server")),
    };
    if raw.is_empty() {
        return Err(invalid("server"));
    }
    parse_server_text(raw).ok_or_else(|| invalid("server"))
}

/// Reads the account from its stored fields.
///
/// # Errors
/// [`AgentError::InvalidCredentials`] naming `server` or `access_token`.
pub fn parse(fields: &CredentialFields) -> Result<Parsed, AgentError> {
    let server = server(fields)?;
    let token = fields
        .get_secret("access_token")
        .ok_or_else(|| invalid("access_token"))?;
    let token = trim_invisible(token.expose_secret());
    if token.is_empty() || !token.bytes().all(|byte| (0x21..=0x7E).contains(&byte)) {
        return Err(invalid("access_token"));
    }
    let access_token = SecretString::from(token.to_owned());
    Ok(Parsed {
        server,
        access_token,
    })
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::panic)]
mod tests {
    use std::collections::BTreeMap;

    use serde_json::Map;

    use super::*;

    fn fields(server: &str, token: &str) -> CredentialFields {
        let plain = Map::from_iter([("server".to_owned(), serde_json::json!(server))]);
        let secret = BTreeMap::from([(
            "access_token".to_owned(),
            SecretString::from(token.to_owned()),
        )]);
        CredentialFields::from_parts(plain, secret)
    }

    #[test]
    fn debug_hides_the_token() {
        let parsed = parse(&fields("mastodon.social", "secret-token")).unwrap();
        let shown = format!("{parsed:?}");
        assert!(!shown.contains("secret-token"), "{shown}");
        assert!(shown.contains("[redacted]"), "{shown}");
    }

    #[test]
    fn token_must_be_visible_ascii() {
        for bad in ["", "  ", "tok en", "tok\u{200B}en", "tök", "tok\nen"] {
            let err = parse(&fields("mastodon.social", bad))
                .err()
                .unwrap_or_else(|| panic!("{bad:?} was accepted"));
            assert_eq!(super::invalid("access_token"), err);
        }
        let parsed = parse(&fields("mastodon.social", "\u{202A}abc_123-XYZ\u{202C}")).unwrap();
        assert_eq!(parsed.access_token.expose_secret(), "abc_123-XYZ");
    }
}
