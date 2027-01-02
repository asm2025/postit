//! Settings sections for plan 03. `[publishing]` is read by the publishing engine; the
//! sections marked reserved are validated at load and read by later phases.

use std::path::PathBuf;
use std::time::Duration;

use serde::{Deserialize, Serialize};

/// Publishing engine settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PublishingSettings {
    /// Whether live publishing starts on. Seeds the runtime switch (`app_settings`
    /// `publishing.live`) when it was never set; while the switch is off, live deliveries park
    /// with `live_publish_disabled` and dry runs still run. It never forces dry runs.
    pub live: bool,
    /// Attempts made to publish one delivery before it fails for good.
    pub max_attempts: u32,
    /// How long a worker holds a delivery before another may take it.
    #[serde(with = "crate::duration")]
    pub lease: Duration,
    /// How long past its lease a delivery waits before the sweep reclaims it.
    #[serde(with = "crate::duration")]
    pub sweep_grace: Duration,
    /// How long a delivery may sit parked before it is surfaced to the owner.
    #[serde(with = "crate::duration")]
    pub park_grace: Duration,
    /// How far after its job's scheduled time a quota park's reset may fall and still resume
    /// by itself. Past it the delivery stays parked and the owner is asked.
    #[serde(with = "crate::duration")]
    pub quota_grace: Duration,
    /// How long a platform may take to process an uploaded post.
    #[serde(with = "crate::duration")]
    pub processing_timeout: Duration,
}

/// OAuth redirect settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct OAuthSettings {
    /// Extra URLs an account connection may return to; each is an absolute URL without a
    /// query or fragment. Empty means only `app.public_url` and the app's custom URL scheme.
    #[serde(default)]
    pub return_to_allowlist: Vec<String>,
}

/// AI drafter settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AiSettings {
    /// The deadline of one AI service call: a generation, a connection test, or a model list,
    /// attempts and waits between them included.
    #[serde(with = "crate::duration")]
    pub request_timeout: Duration,
    /// Whether a provider's endpoint may be a private or loopback host. Off in production;
    /// on for a local model server in development.
    pub allow_private_endpoints: bool,
}

/// Per-deployment caps. Reserved: validated at load, not yet read. `0` means unlimited.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct LimitsSettings {
    /// Reserved: emails one user may send per day; 0 means unlimited.
    pub email_daily_cap: u32,
    /// Reserved: contacts one user may keep; 0 means unlimited.
    pub contacts_cap: u32,
    /// Reserved: per-user storage quota in bytes; 0 means unlimited, unset uses
    /// `media.user_quota_bytes`.
    #[serde(default)]
    pub storage_quota_bytes: Option<u64>,
}

/// Recurring-post settings. Reserved: validated at load, not yet read.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RecurrenceSettings {
    /// Reserved: how far ahead of its time an occurrence is materialized.
    #[serde(with = "crate::duration")]
    pub lead: Duration,
}

/// Inbox polling settings. Reserved: validated at load, not yet read.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct InboxSettings {
    /// Reserved: polling interval for an account with recent activity.
    #[serde(with = "crate::duration")]
    pub active_interval: Duration,
    /// Reserved: polling interval for an idle account.
    #[serde(with = "crate::duration")]
    pub idle_interval: Duration,
}

/// Legal pages served by the app. Each path is optional; a blank value counts as unset.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct LegalSettings {
    /// Markdown file served as the privacy policy.
    #[serde(default, deserialize_with = "blank_path_as_none")]
    pub privacy_path: Option<PathBuf>,
    /// Markdown file served as the terms of service.
    #[serde(default, deserialize_with = "blank_path_as_none")]
    pub terms_path: Option<PathBuf>,
    /// Markdown file served as the data-deletion instructions.
    #[serde(default, deserialize_with = "blank_path_as_none")]
    pub data_deletion_path: Option<PathBuf>,
}

/// Deserializes an optional path, mapping a blank value to `None`.
fn blank_path_as_none<'de, D>(deserializer: D) -> Result<Option<PathBuf>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = Option::<String>::deserialize(deserializer)?;
    Ok(value.filter(|s| !s.trim().is_empty()).map(PathBuf::from))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(value: serde_json::Value) -> LegalSettings {
        serde_json::from_value(value)
            .unwrap_or_else(|err| unreachable!("legal settings should deserialize: {err}"))
    }

    #[test]
    fn blank_legal_paths_deserialize_as_none() {
        let settings = parse(serde_json::json!({
            "privacy_path": "",
            "terms_path": "   ",
            "data_deletion_path": null
        }));
        assert!(settings.privacy_path.is_none());
        assert!(settings.terms_path.is_none());
        assert!(settings.data_deletion_path.is_none());
    }

    #[test]
    fn non_empty_legal_path_deserializes_as_some() {
        let settings = parse(serde_json::json!({
            "privacy_path": " ../docs/legal/privacy.md "
        }));
        assert_eq!(
            settings.privacy_path,
            Some(PathBuf::from(" ../docs/legal/privacy.md "))
        );
        assert!(settings.terms_path.is_none());
        assert!(settings.data_deletion_path.is_none());
    }
}
