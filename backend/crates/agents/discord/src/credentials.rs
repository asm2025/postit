//! The account's credentials: one pasted Discord webhook URL.
//!
//! Only the webhook's ID and token are kept. Every address is built from those and the
//! configured API base, so a pasted host is never called and the URL never appears in an
//! error, log, or `Debug` output.

use std::fmt;

use postit_core::{AgentError, CredentialFields};
use secrecy::{ExposeSecret, SecretString};
use url::Url;

/// A Discord incoming webhook, parsed from its URL.
#[derive(Clone)]
pub struct Webhook {
    /// The webhook's numeric ID.
    pub id: String,
    /// The webhook's token.
    pub token: SecretString,
}

impl fmt::Debug for Webhook {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Webhook")
            .field("id", &self.id)
            .field("token", &"[redacted]")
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

const HOSTS: &[&str] = &[
    "discord.com",
    "discordapp.com",
    "canary.discord.com",
    "canary.discordapp.com",
    "ptb.discord.com",
    "ptb.discordapp.com",
];

/// Whether `path` is `/api/webhooks/{id}/{token}` or `/api/v{n}/webhooks/{id}/{token}`,
/// with a trailing slash already trimmed.
fn webhook_parts(path: &str) -> Option<(&str, &str)> {
    let parts: Vec<&str> = path.split('/').collect();
    let (id, token) = match parts.as_slice() {
        ["", "api", "webhooks", id, token] => (*id, *token),
        ["", "api", version, "webhooks", id, token]
            if version
                .strip_prefix('v')
                .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit())) =>
        {
            (*id, *token)
        }
        _ => return None,
    };
    let valid_id = !id.is_empty() && id.bytes().all(|b| b.is_ascii_digit());
    let valid_token = !token.is_empty()
        && token
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-');
    (valid_id && valid_token).then_some((id, token))
}

/// Reads the account from its stored fields.
///
/// # Errors
/// [`AgentError::InvalidCredentials`] naming `webhook_url` when the URL is missing or not a
/// Discord incoming webhook URL.
pub fn parse(fields: &CredentialFields) -> Result<Webhook, AgentError> {
    let raw = fields
        .get_secret("webhook_url")
        .map(|secret| secret.expose_secret().trim().to_owned())
        .filter(|raw| !raw.is_empty())
        .ok_or_else(|| invalid("webhook_url"))?;
    // An explicit default port is normalized away by `Url`, so check the raw authority.
    let authority = raw.split_once("://").map_or("", |(_, rest)| {
        rest.split(['/', '?', '#']).next().unwrap_or("")
    });
    if authority.contains(':') || authority.contains('@') {
        return Err(invalid("webhook_url"));
    }
    let url = Url::parse(&raw).map_err(|_| invalid("webhook_url"))?;
    let host = url.host_str().ok_or_else(|| invalid("webhook_url"))?;
    let valid = url.scheme() == "https"
        && url.username().is_empty()
        && url.password().is_none()
        && HOSTS.contains(&host.to_ascii_lowercase().as_str());
    if !valid {
        return Err(invalid("webhook_url"));
    }
    let path = url.path().trim_end_matches('/');
    let (id, token) = webhook_parts(path).ok_or_else(|| invalid("webhook_url"))?;
    Ok(Webhook {
        id: id.to_owned(),
        token: SecretString::from(token.to_owned()),
    })
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::panic)]
mod tests {
    use std::collections::BTreeMap;

    use serde_json::Map;

    use super::*;

    const TAIL: &str = "123456789012345678/abcdefABCDEF_-1234567890";

    fn fields(url: &str) -> CredentialFields {
        let secret =
            BTreeMap::from([("webhook_url".to_owned(), SecretString::from(url.to_owned()))]);
        CredentialFields::from_parts(Map::new(), secret)
    }

    fn field_of(err: AgentError) -> Option<String> {
        match err {
            AgentError::InvalidCredentials { field, .. } => field,
            other => panic!("unexpected error: {other:?}"),
        }
    }

    #[test]
    fn webhook_urls() {
        let accepted = [
            format!("https://discord.com/api/webhooks/{TAIL}"),
            format!("https://discordapp.com/api/webhooks/{TAIL}"),
            format!("https://canary.discord.com/api/webhooks/{TAIL}"),
            format!("https://ptb.discord.com/api/webhooks/{TAIL}"),
            format!("https://discord.com/api/v9/webhooks/{TAIL}"),
            format!("  https://discord.com/api/webhooks/{TAIL}  "),
            format!("https://discord.com/api/webhooks/{TAIL}/"),
            format!("https://DISCORD.COM/api/webhooks/{TAIL}"),
            format!("https://discord.com/api/webhooks/{TAIL}?wait=true"),
        ];
        for url in accepted {
            let webhook = parse(&fields(&url)).unwrap_or_else(|e| panic!("{url}: {e:?}"));
            assert_eq!(webhook.id, "123456789012345678", "{url}");
            assert_eq!(
                webhook.token.expose_secret(),
                "abcdefABCDEF_-1234567890",
                "{url}"
            );
        }

        let refused = [
            format!("http://discord.com/api/webhooks/{TAIL}"),
            format!("https://example.com/api/webhooks/{TAIL}"),
            format!("https://discord.com.evil.example/api/webhooks/{TAIL}"),
            format!("https://user@discord.com/api/webhooks/{TAIL}"),
            format!("https://discord.com:443/api/webhooks/{TAIL}"),
            "https://discord.com/api/webhooks/123456789012345678".to_owned(),
            "https://discord.com/api/webhooks/notdigits/abcdef".to_owned(),
            "https://discord.com/api/webhooks/123/abc%2Fdef".to_owned(),
            format!("https://discord.com/api/webhooks/{TAIL}/slack"),
            format!("https://discord.com/api/webhooks/{TAIL}/github"),
        ];
        for url in refused {
            let err = parse(&fields(&url))
                .err()
                .unwrap_or_else(|| panic!("{url} was accepted"));
            assert_eq!(field_of(err).as_deref(), Some("webhook_url"), "{url}");
        }
        let err = parse(&fields("   ")).err().unwrap();
        assert_eq!(field_of(err).as_deref(), Some("webhook_url"));
    }

    #[test]
    fn debug_hides_the_token() {
        let webhook = parse(&fields(&format!("https://discord.com/api/webhooks/{TAIL}"))).unwrap();
        let shown = format!("{webhook:?}");
        assert!(shown.contains("123456789012345678"), "{shown}");
        assert!(!shown.contains("abcdefABCDEF_-1234567890"), "{shown}");
        assert!(shown.contains("[redacted]"), "{shown}");
    }
}
