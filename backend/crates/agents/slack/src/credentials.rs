//! The account's credentials: one pasted Slack incoming webhook URL and the channel name.
//!
//! Only the webhook's workspace, hook, and token parts are kept. Every address is built from
//! those and the configured API base, so a pasted host is never called and the URL never
//! appears in an error, log, or `Debug` output.

use std::fmt;

use postit_core::{AgentError, CredentialFields};
use secrecy::{ExposeSecret, SecretString};
use serde_json::Value;
use url::Url;

/// A Slack incoming webhook, parsed from its URL and the typed channel name.
#[derive(Clone)]
pub struct Webhook {
    /// The workspace ID, starting with `T`.
    pub workspace: String,
    /// The hook ID, starting with `B`.
    pub hook: String,
    /// The webhook token.
    pub token: SecretString,
    /// The channel name, lowercased, with any leading `#` and spaces dropped.
    pub channel: String,
}

impl Webhook {
    /// The account's remote ID: `{workspace}/{channel}`.
    #[must_use]
    pub fn remote_id(&self) -> String {
        format!("{}/{}", self.workspace, self.channel)
    }
}

impl fmt::Debug for Webhook {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Webhook")
            .field("workspace", &"[redacted]")
            .field("hook", &"[redacted]")
            .field("token", &"[redacted]")
            .field("channel", &self.channel)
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

/// Chromium-style check: no ports or userinfo survive in `Url`.
fn raw_authority_has_port_or_user(url: &str) -> bool {
    let authority = url.split_once("://").map_or("", |(_, rest)| {
        rest.split(['/', '?', '#']).next().unwrap_or("")
    });
    authority.contains(':') || authority.contains('@')
}

fn webhook_parts(path: &str) -> Option<(&str, &str, &str)> {
    let parts: Vec<&str> = path.split('/').collect();
    let ["", "services", workspace, hook, token] = parts.as_slice() else {
        return None;
    };
    let valid_id = |id: &str, prefix: char| {
        id.starts_with(prefix) && id.len() > 1 && id.bytes().all(|b| b.is_ascii_alphanumeric())
    };
    let valid_token = !token.is_empty()
        && token
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-');
    (valid_id(workspace, 'T') && valid_id(hook, 'B') && valid_token)
        .then_some((*workspace, *hook, *token))
}

/// Normalizes a typed channel name, or `None` when it is not a usable name.
fn channel_name(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    let rest = trimmed.strip_prefix('#').unwrap_or(trimmed).trim();
    let channel = rest.to_lowercase();
    let count = channel.chars().count();
    let valid = (1..=80).contains(&count)
        && channel
            .chars()
            .all(|c| !c.is_whitespace() && !c.is_control() && c != ',' && c != '.' && c != '#');
    valid.then_some(channel)
}

/// Reads the account from its stored fields.
///
/// # Errors
/// [`AgentError::InvalidCredentials`] naming `webhook_url` or `channel` when the fields are
/// missing or unusable.
pub fn parse(fields: &CredentialFields) -> Result<Webhook, AgentError> {
    let raw = fields
        .get_secret("webhook_url")
        .map(|secret| secret.expose_secret().trim().to_owned())
        .filter(|raw| !raw.is_empty())
        .ok_or_else(|| invalid("webhook_url"))?;
    if raw_authority_has_port_or_user(&raw) {
        return Err(invalid("webhook_url"));
    }
    let url = Url::parse(&raw).map_err(|_| invalid("webhook_url"))?;
    let host = url.host_str().ok_or_else(|| invalid("webhook_url"))?;
    let valid = url.scheme() == "https"
        && url.username().is_empty()
        && url.password().is_none()
        && host.eq_ignore_ascii_case("hooks.slack.com");
    if !valid {
        return Err(invalid("webhook_url"));
    }
    let path = url.path().trim_end_matches('/');
    let (workspace, hook, token) = webhook_parts(path).ok_or_else(|| invalid("webhook_url"))?;
    let channel = match fields.get_plain("channel") {
        Some(Value::String(raw)) => channel_name(raw).ok_or_else(|| invalid("channel"))?,
        _ => return Err(invalid("channel")),
    };
    Ok(Webhook {
        workspace: workspace.to_owned(),
        hook: hook.to_owned(),
        token: SecretString::from(token.to_owned()),
        channel,
    })
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::panic)]
mod tests {
    use std::collections::BTreeMap;

    use serde_json::Map;

    use super::*;

    const WORKSPACE: &str = "T12345678";
    const HOOK: &str = "B12345678";
    const TOKEN: &str = "abcdefghijklmnopqrstuvwx";

    fn fields(url: &str, channel: &str) -> CredentialFields {
        let mut plain = Map::new();
        plain.insert("channel".to_owned(), serde_json::json!(channel));
        let secret =
            BTreeMap::from([("webhook_url".to_owned(), SecretString::from(url.to_owned()))]);
        CredentialFields::from_parts(plain, secret)
    }

    fn field_of(err: AgentError) -> Option<String> {
        match err {
            AgentError::InvalidCredentials { field, .. } => field,
            other => panic!("unexpected error: {other:?}"),
        }
    }

    fn url() -> String {
        format!("https://hooks.slack.com/services/{WORKSPACE}/{HOOK}/{TOKEN}")
    }

    #[test]
    fn webhook_urls() {
        for raw in [
            url(),
            format!("  {}  ", url()),
            format!("{}/", url()),
            format!("https://HOOKS.SLACK.COM/services/{WORKSPACE}/{HOOK}/{TOKEN}"),
            format!("{}?x=1", url()),
        ] {
            let parsed = parse(&fields(&raw, "general")).unwrap_or_else(|e| panic!("{raw}: {e:?}"));
            assert_eq!(parsed.workspace, WORKSPACE);
            assert_eq!(parsed.hook, HOOK);
            assert_eq!(parsed.token.expose_secret(), TOKEN);
        }
        for raw in [
            format!("http://hooks.slack.com/services/{WORKSPACE}/{HOOK}/{TOKEN}"),
            format!("https://hooks.slack.com/workflows/{WORKSPACE}/{HOOK}/{TOKEN}"),
            format!("https://hooks.slack.com/triggers/{WORKSPACE}/{HOOK}/{TOKEN}"),
            format!("https://hooks.slack-gov.com/services/{WORKSPACE}/{HOOK}/{TOKEN}"),
            format!("https://hooks.slack.com.evil.example/services/{WORKSPACE}/{HOOK}/{TOKEN}"),
            format!("https://hooks.slack.com/services/{WORKSPACE}/{HOOK}"),
            format!("https://hooks.slack.com/services/X12345678/{HOOK}/{TOKEN}"),
            format!("https://hooks.slack.com/services/{WORKSPACE}/X12345678/{TOKEN}"),
            format!("https://hooks.slack.com/services/{WORKSPACE}/{HOOK}/tok%2Fen"),
        ] {
            let err = parse(&fields(&raw, "general"))
                .err()
                .unwrap_or_else(|| panic!("{raw} was accepted"));
            assert_eq!(field_of(err).as_deref(), Some("webhook_url"), "{raw}");
        }
    }

    #[test]
    fn channel_names() {
        let id = |raw: &str| parse(&fields(&url(), raw)).unwrap().remote_id();
        assert_eq!(id("#General"), "T12345678/general");
        assert_eq!(id("general"), "T12345678/general");
        assert_eq!(id(" general "), "T12345678/general");
        assert_eq!(id("équipe"), "T12345678/équipe");
        assert_eq!(id("فريق"), "T12345678/فريق");
        let eighty = "a".repeat(80);
        assert_eq!(id(&eighty), format!("T12345678/{eighty}"));

        for bad in [
            "",
            "   ",
            "#",
            "#   ",
            "##general",
            "a#b",
            "a b",
            "a,b",
            "a.b",
        ] {
            let err = parse(&fields(&url(), bad))
                .err()
                .unwrap_or_else(|| panic!("{bad:?} was accepted"));
            assert_eq!(field_of(err).as_deref(), Some("channel"), "{bad:?}");
        }
        let too_long = "a".repeat(81);
        let err = parse(&fields(&url(), &too_long)).err().unwrap();
        assert_eq!(field_of(err).as_deref(), Some("channel"));
    }

    #[test]
    fn debug_hides_the_url() {
        let webhook = parse(&fields(&url(), "general")).unwrap();
        let shown = format!("{webhook:?}");
        assert!(!shown.contains(TOKEN), "{shown}");
        assert!(!shown.contains(&url()), "{shown}");
        assert!(!shown.contains("hooks.slack.com"), "{shown}");
        assert!(shown.contains("general"), "{shown}");
        assert!(shown.contains("[redacted]"), "{shown}");
    }
}
