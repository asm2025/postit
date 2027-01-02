use std::path::Path;

use figment::providers::{Format, Toml};
use figment::value::{Dict, Map, Tag, Value};
use figment::{Figment, Metadata, Profile, Provider};

use crate::environment::Environment;
use crate::error::ConfigError;
use crate::settings::Settings;

const ENV_PREFIX: &str = "POSTIT__";
const FILE_SUFFIX: &str = "_FILE";
const SECRETS_FILE_VAR: &str = "POSTIT_SECRETS_FILE";

/// Loads and validates `Settings` for `env` from `config_dir`, applying the layering
/// documented in plan 02: `default.toml`, `{env}.toml`, `local.toml` (development only),
/// the `POSTIT_SECRETS_FILE` dotenv file, `POSTIT__SECTION__KEY` env vars, then their
/// `_FILE` counterparts.
///
/// # Errors
///
/// Returns a [`ConfigError`] when a config file can't be read, a value doesn't match the
/// `Settings` schema (including unknown keys), or [`Settings::validate`] rejects the result.
pub fn load(env: Environment, config_dir: &Path) -> Result<Settings, ConfigError> {
    load_with(env, config_dir, std::env::vars())
}

/// Like [`load`], with the environment variables supplied explicitly.
///
/// # Errors
///
/// The same as [`load`].
pub fn load_with(
    env: Environment,
    config_dir: &Path,
    vars: impl IntoIterator<Item = (String, String)>,
) -> Result<Settings, ConfigError> {
    let vars: Vec<(String, String)> = vars.into_iter().collect();
    let figment = build_figment(env, config_dir, &vars);
    // Lossy: env and secrets-file values are strings, and figment parses them into the
    // numeric and bool fields they target instead of this loader guessing a type.
    let settings: Settings = figment.extract_lossy()?;
    settings.validate(env)?;
    Ok(settings)
}

fn build_figment(env: Environment, config_dir: &Path, vars: &[(String, String)]) -> Figment {
    let mut figment = Figment::new()
        .merge(Toml::file(config_dir.join("default.toml")))
        .merge(Toml::file(config_dir.join(format!("{env}.toml"))));

    if env == Environment::Development {
        figment = figment.merge(Toml::file(config_dir.join("local.toml")));
    }

    if let Some((_, path)) = vars.iter().find(|(key, _)| key == SECRETS_FILE_VAR) {
        figment = figment.merge(SecretsFile(path.clone()));
    }

    figment
        .merge(EnvVars {
            vars: vars.to_vec(),
            lists: true,
        })
        .merge(FileSecrets(vars.to_vec()))
}

/// The file named by `POSTIT_SECRETS_FILE`: one environment's vault file
/// (`!ref/vault/<environment>/postit.env`), holding `POSTIT__SECTION__KEY=value` lines in
/// the same format Compose reads through `env_file:`. It lets a natively run server read
/// the same secrets a container gets as env vars; real env vars still override it.
struct SecretsFile(String);

impl Provider for SecretsFile {
    fn metadata(&self) -> Metadata {
        Metadata::named(format!("secrets file {} ({SECRETS_FILE_VAR})", self.0))
    }

    fn data(&self) -> Result<Map<Profile, Dict>, figment::Error> {
        let content = std::fs::read_to_string(&self.0).map_err(|err| -> figment::Error {
            format!("reading {SECRETS_FILE_VAR} {}: {err}", self.0).into()
        })?;
        EnvVars {
            vars: parse_dotenv(&content),
            lists: false,
        }
        .data()
    }
}

/// `KEY=value` lines; blank lines and `#` comments are skipped, and one pair of
/// matching quotes around a value is removed, as Compose's `env_file:` parser does.
fn parse_dotenv(content: &str) -> Vec<(String, String)> {
    content
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty() && !line.starts_with('#'))
        .filter_map(|line| line.split_once('='))
        .map(|(key, value)| {
            let value = value.trim();
            let unquoted = ['"', '\'']
                .iter()
                .find_map(|q| value.strip_prefix(*q)?.strip_suffix(*q))
                .unwrap_or(value);
            (key.trim().to_string(), unquoted.to_string())
        })
        .collect()
}

/// `POSTIT__SECTION__KEY=value` entries, split into the nested settings path they
/// override. Keys ending in `_FILE` are left to [`FileSecrets`], which wins over both
/// this layer and the file layers.
struct EnvVars {
    vars: Vec<(String, String)>,
    /// Real env vars accept `[a, b]` lists; secrets-file values are opaque strings.
    lists: bool,
}

impl Provider for EnvVars {
    fn metadata(&self) -> Metadata {
        Metadata::named("environment variables (POSTIT__*)")
    }

    fn data(&self) -> Result<Map<Profile, Dict>, figment::Error> {
        let mut dict = Dict::new();

        for (key, raw) in &self.vars {
            let Some(rest) = key.strip_prefix(ENV_PREFIX) else {
                continue;
            };
            if rest.ends_with(FILE_SUFFIX) {
                continue;
            }

            let segments: Vec<String> = rest.split("__").map(str::to_lowercase).collect();
            let value = if self.lists {
                list_or_string(raw)
            } else {
                Value::from(raw.clone())
            };
            insert_nested(&mut dict, &segments, value);
        }

        Ok(Map::from([(Profile::Default, dict)]))
    }
}

/// Every `POSTIT__…__KEY_FILE` entry, inserted from its file contents at the path
/// `POSTIT__…__KEY` would occupy, so it overrides both the plain env var and the file layers.
struct FileSecrets(Vec<(String, String)>);

impl Provider for FileSecrets {
    fn metadata(&self) -> Metadata {
        Metadata::named("environment variable file secrets (POSTIT__*_FILE)")
    }

    fn data(&self) -> Result<Map<Profile, Dict>, figment::Error> {
        let mut dict = Dict::new();

        for (key, path) in &self.0 {
            let Some(rest) = key.strip_prefix(ENV_PREFIX) else {
                continue;
            };
            let Some(rest) = rest.strip_suffix(FILE_SUFFIX) else {
                continue;
            };

            let content = std::fs::read_to_string(path)
                .map_err(|err| -> figment::Error {
                    format!("reading secret file {path} for {key}: {err}").into()
                })?
                .trim()
                .to_string();

            let segments: Vec<String> = rest.split("__").map(str::to_lowercase).collect();
            insert_nested(&mut dict, &segments, Value::from(content));
        }

        Ok(Map::from([(Profile::Default, dict)]))
    }
}

/// A bracketed value (`[a, b]`) becomes an array of strings; anything else is one string.
/// Items are never type-guessed: a numeric password or audience must stay the text it was.
fn list_or_string(raw: &str) -> Value {
    let trimmed = raw.trim();
    if let Some(inner) = trimmed.strip_prefix('[').and_then(|r| r.strip_suffix(']')) {
        let items: Vec<Value> = inner
            .split(',')
            .map(str::trim)
            .filter(|item| !item.is_empty())
            .map(|item| {
                let unquoted = ['"', '\'']
                    .iter()
                    .find_map(|q| item.strip_prefix(*q)?.strip_suffix(*q))
                    .unwrap_or(item);
                Value::from(unquoted.to_string())
            })
            .collect();
        return Value::from(items);
    }
    Value::from(raw.to_string())
}

fn insert_nested(dict: &mut Dict, segments: &[String], value: Value) {
    let [head, tail @ ..] = segments else {
        return;
    };

    if tail.is_empty() {
        dict.insert(head.clone(), value);
        return;
    }

    let entry = dict
        .entry(head.clone())
        .or_insert_with(|| Value::Dict(Tag::Default, Dict::new()));

    if let Value::Dict(_, nested) = entry {
        insert_nested(nested, tail, value);
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use tempfile::tempdir;

    use super::*;
    use crate::settings::DEVELOPMENT_KEYS;

    /// A minimal but complete config satisfying every required field in `Settings`.
    const BASELINE: &str = r#"
[server]
host = "0.0.0.0"
api_port = 44310
worker_port = 44311
public_url = "https://postit.local:44310"
shutdown_timeout = "10s"
[server.tls]
enabled = false
[server.web]
enabled = false

[database]
url = "postgres://localhost/postit"
username = "postit"
password = "baseline-db-password"
max_connections = 10

[auth.oidc]
issuer = "https://postit.local:44300"
audiences = ["postit"]
client_id = "postit-app"
scopes = ["openid"]
accepted_algorithms = ["RS256"]
leeway = "1min"
jwks_refresh_interval = "1h"
userinfo = "fallback"
[auth.oidc.claim_names]
email = "email"
email_verified = "email_verified"
name = "name"
preferred_username = "preferred_username"
client_id = "client_id"
[auth.bootstrap]
admin_email = "admin@postit.com"
[auth]
pending_ttl = "30days"
principal_cache_ttl = "5min"
approval_email_interval = "1h"

[audit]
retention = "365days"
ip_retention = "90days"
pseudonym_key = "baseline-pseudonym-key"

[retention]
notifications_read_after = "90days"
delivery_attempts_after = "180days"
ai_generation_prompt_after = "30days"
ai_generation_row_after = "365days"
inbox_items = "180days"
direct_sends = "180days"
email_events = "180days"
contact_imports = "30days"
account_imports = "30days"

[ops]
check_interval = "5min"
due_delivery_overdue_after = "5min"

[rate_limit.unauthenticated]
rate_per_minute = 60
burst = 20
[rate_limit.provisioning]
rate_per_minute = 10
burst = 5
[rate_limit.authenticated]
rate_per_minute = 300
burst = 60

[rate_limit.credential_checks]
rate_per_minute = 500
burst = 50

[rate_limit.lookup]
rate_per_minute = 10
burst = 5

[rate_limit.contact_transfers]
rate_per_minute = 10
burst = 5

[rate_limit.email_checks]
rate_per_minute = 10
burst = 5

[rate_limit.ai_requests]
rate_per_minute = 20
burst = 5

[rate_limit.uploads]
rate_per_minute = 30
burst = 10

[rate_limit.publish_actions]
rate_per_minute = 60
burst = 20

[rate_limit.email_previews]
rate_per_minute = 60
burst = 20

[mail]
transport = "smtp"
from_address = "noreply@postit.com"
send_email_max_attempts = 8
[mail.smtp]
host = "localhost"
port = 25
tls = "none"

[jobs]
outbox_poll_interval = "5s"
unknown_type_max_age = "7days"
[jobs.concurrency]
mail = 4
maintenance = 1
default = 4
publishing = 4
contacts = 2
[jobs.history_retention]
succeeded = "7days"
failed = "30days"
[jobs.schedules]
job_history_purge = "0 10 3 * * *"
purge_pending_users = "0 20 3 * * *"
audit_retention = "0 30 3 * * *"
data_retention = "0 40 3 * * *"
media_gc = "0 50 3 * * *"
delegation_expiry = "0 */5 * * * *"
refresh_credentials = "0 */5 * * * *"
oauth_state_purge = "0 0 * * * *"
delivery_due_sweep = "0 * * * * *"
account_preflight = "0 */10 * * * *"
notification_digest = "0 0 * * * *"

[http]
connect_timeout = "5s"
request_timeout = "30s"
user_agent = "postit/test"

[app]
public_url = "https://postit.local:44315"

[cors]
allowed_origins = ["https://postit.local:44315"]

[vault.keys]

[accounts]
csv_max_bytes = 5242880
csv_max_rows = 1000
csv_concurrency = 4
csv_timeout = "5min"
allow_private_hosts = false

[contacts]
csv_max_bytes = 52428800
csv_max_rows = 200000

[media]
storage_root = "/var/lib/postit/media"
single_request_max = 20000000
chunk_max = 16000000
upload_session_ttl = "24h"
view_url_ttl = "10min"
public_url_ttl = "1h"
user_quota_bytes = 21474836480
fit_concurrency = 1
fit_max_duration = "10min"
ffmpeg_path = "ffmpeg"
image_max_bytes = 52428800
video_max_bytes = 4294967296
thumbnail_max_pixels = 40000000
shrink_max_pixels = 64000000
ffprobe_path = "ffprobe"
idle_timeout = "60s"
complete_timeout = "10min"

[email]
batch_size = 50
image_url_ttl = "365days"
allow_private_hosts = false
command_timeout = "30s"

[push]
enabled = false
allow_private_endpoints = false

[publishing]
live = true
max_attempts = 5
lease = "5min"
sweep_grace = "2min"
park_grace = "15min"
quota_grace = "24h"
processing_timeout = "24h"

[oauth]

[ai]
request_timeout = "120s"
allow_private_endpoints = false

[limits]
email_daily_cap = 500
contacts_cap = 10000

[recurrence]
lead = "10min"

[inbox]
active_interval = "5min"
idle_interval = "1h"

[legal]

[identity_mail]
enabled = false
signature_tolerance = "5m"
max_body_bytes = 65536
"#;

    fn write(dir: &std::path::Path, name: &str, contents: &str) {
        std::fs::write(dir.join(name), contents).unwrap_or_default();
    }

    fn open_tempdir() -> tempfile::TempDir {
        tempdir().unwrap_or_else(|err| {
            eprintln!("could not create tempdir: {err}");
            std::process::exit(97)
        })
    }

    fn ok_settings(result: Result<Settings, ConfigError>) -> Settings {
        result.unwrap_or_else(|err| {
            eprintln!("unexpected config error: {err}");
            std::process::exit(98)
        })
    }

    #[test]
    fn loads_a_complete_baseline() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");

        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(settings.server.api_port, 44310);
    }

    #[test]
    fn per_environment_file_overrides_default() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[server]\napi_port = 55000\n",
        );

        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(settings.server.api_port, 55000);
    }

    #[test]
    fn local_toml_overrides_the_environment_file() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[server]\napi_port = 55000\n",
        );
        write(dir.path(), "local.toml", "[server]\napi_port = 60000\n");

        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(settings.server.api_port, 60000);
    }

    #[test]
    fn env_var_overrides_every_file_layer() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[server]\napi_port = 55000\n",
        );
        write(dir.path(), "local.toml", "[server]\napi_port = 60000\n");

        let vars = [("POSTIT__SERVER__API_PORT".to_string(), "61000".to_string())];
        let settings = ok_settings(load_with(Environment::Development, dir.path(), vars));
        assert_eq!(settings.server.api_port, 61000);
    }

    #[test]
    fn file_secret_overrides_the_plain_env_var() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");

        let secret_dir = open_tempdir();
        let secret_path = secret_dir.path().join("pseudonym_key");
        std::fs::write(&secret_path, "from-file-secret\n").unwrap_or_default();
        let secret_path = secret_path.to_string_lossy().to_string();

        let vars = [
            (
                "POSTIT__AUDIT__PSEUDONYM_KEY".to_string(),
                "from-plain-env-var".to_string(),
            ),
            ("POSTIT__AUDIT__PSEUDONYM_KEY_FILE".to_string(), secret_path),
        ];
        let settings = ok_settings(load_with(Environment::Development, dir.path(), vars));

        let key = settings.audit.pseudonym_key.expose();
        assert_eq!(key, "from-file-secret");
    }

    #[test]
    fn secrets_file_fills_in_secrets_and_env_vars_override_it() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");

        let vault_dir = open_tempdir();
        let secrets_path = vault_dir.path().join("postit.env");
        std::fs::write(
            &secrets_path,
            "# comment

POSTIT__DATABASE__PASSWORD=from-secrets-file
             POSTIT__AUDIT__PSEUDONYM_KEY=\"quoted-key\"
             POSTIT__SERVER__API_PORT=55000
",
        )
        .unwrap_or_default();

        let vars = [
            (
                "POSTIT_SECRETS_FILE".to_string(),
                secrets_path.to_string_lossy().to_string(),
            ),
            ("POSTIT__SERVER__API_PORT".to_string(), "61000".to_string()),
        ];
        let settings = ok_settings(load_with(Environment::Development, dir.path(), vars));

        assert_eq!(settings.database.password.expose(), "from-secrets-file");
        let key = settings.audit.pseudonym_key.expose();
        assert_eq!(key, "quoted-key");
        assert_eq!(settings.server.api_port, 61000);
    }

    #[test]
    fn missing_secrets_file_is_an_error() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");

        let missing = dir.path().join("no-such-postit.env");
        let vars = [(
            "POSTIT_SECRETS_FILE".to_string(),
            missing.to_string_lossy().to_string(),
        )];
        let result = load_with(Environment::Development, dir.path(), vars);
        assert!(result.is_err());
    }

    #[test]
    fn database_url_with_credentials_is_rejected() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[database]
url = \"postgres://user:pass@localhost/postit\"
",
        );

        let result = load_with(Environment::Development, dir.path(), []);
        assert!(matches!(result, Err(ConfigError::Validation(_))));
    }

    #[test]
    fn unknown_key_is_rejected() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[server]\nnot_a_real_field = true\n",
        );

        let result = load_with(Environment::Development, dir.path(), []);
        assert!(result.is_err());
    }

    #[test]
    fn redacted_dump_hides_secrets() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");

        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        let dump = settings.redacted_dump().unwrap_or(serde_json::Value::Null);
        let rendered = dump.to_string();

        assert!(!rendered.contains("baseline-pseudonym-key"));
        assert!(!rendered.contains("baseline-db-password"));
        assert!(rendered.contains("[redacted]"));
    }

    #[test]
    fn invalid_value_is_rejected() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[server]\napi_port = \"not-a-number\"\n",
        );

        let result = load_with(Environment::Development, dir.path(), []);
        assert!(result.is_err());
    }

    #[test]
    fn missing_pseudonym_key_fails_in_development_too() {
        let dir = open_tempdir();
        let without_key = BASELINE.replace("pseudonym_key = \"baseline-pseudonym-key\"\n", "");
        write(dir.path(), "default.toml", &without_key);
        write(dir.path(), "development.toml", "");

        let result = load_with(
            Environment::Development,
            dir.path(),
            Vec::<(String, String)>::new(),
        );
        let Err(err) = result else {
            unreachable!("config without audit.pseudonym_key unexpectedly loaded");
        };
        assert!(err.to_string().contains("pseudonym_key"), "{err}");
    }

    #[test]
    fn smtp_tls_none_is_rejected_outside_development() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "qa.toml", "");

        let result = load_with(Environment::Qa, dir.path(), Vec::<(String, String)>::new());
        let Err(err) = result else {
            unreachable!("qa config with mail.smtp.tls = none unexpectedly loaded");
        };
        assert!(err.to_string().contains("mail.smtp.tls"), "{err}");
    }

    #[test]
    fn jobs_schedules_and_mail_budget_load() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");

        let settings = ok_settings(load_with(
            Environment::Development,
            dir.path(),
            Vec::<(String, String)>::new(),
        ));
        assert_eq!(settings.jobs.schedules.purge_pending_users, "0 20 3 * * *");
        assert_eq!(settings.mail.send_email_max_attempts, 8);
        assert_eq!(settings.mail.smtp.tls, crate::SmtpTls::None);
    }

    #[test]
    fn zero_duration_is_rejected_with_its_key() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[audit]\nretention = \"0s\"\n",
        );
        let err = load_with(Environment::Development, dir.path(), []).err();
        assert!(
            matches!(&err, Some(ConfigError::Validation(msg)) if msg.contains("audit.retention")),
            "got {err:?}"
        );
    }

    #[test]
    fn web_enabled_without_root_is_rejected_with_its_key() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[server.web]
enabled = true
",
        );
        let err = load_with(Environment::Development, dir.path(), []).err();
        assert!(
            matches!(&err, Some(ConfigError::Validation(msg)) if msg.contains("server.web.root")),
            "got {err:?}"
        );
    }

    #[test]
    fn web_bind_must_be_a_socket_address() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[server.web]
enabled = false
bind = \"postit.local\"
",
        );
        let err = load_with(Environment::Development, dir.path(), []).err();
        assert!(
            matches!(&err, Some(ConfigError::Validation(msg)) if msg.contains("server.web.bind")),
            "got {err:?}"
        );
    }

    #[test]
    fn web_content_security_policy_must_be_one_line() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[server.web]
enabled = false
content_security_policy = \"default-src 'self'\\nframe-ancestors 'none'\"
",
        );
        let err = load_with(Environment::Development, dir.path(), []).err();
        assert!(
            matches!(&err, Some(ConfigError::Validation(msg)) if msg.contains("server.web.content_security_policy")),
            "got {err:?}"
        );
    }

    #[test]
    fn web_content_security_policy_must_be_a_valid_header_value() {
        // A pasted curly quote cannot go in an HTTP header; the server would have to fall back
        // to a deny-all policy and serve a blank app.
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[server.web]
enabled = false
content_security_policy = \"default-src \u{2018}self\u{2019}\"
",
        );
        let err = load_with(Environment::Development, dir.path(), []).err();
        assert!(
            matches!(&err, Some(ConfigError::Validation(msg)) if msg.contains("server.web.content_security_policy")),
            "got {err:?}"
        );
    }

    #[test]
    fn web_with_root_and_bind_loads() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[server.web]
enabled = true
root = \"web/dist\"
bind = \"0.0.0.0:44315\"
",
        );
        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert!(settings.server.web.enabled);
    }

    #[test]
    fn duration_over_one_hundred_years_is_rejected() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[auth]\npending_ttl = \"200years\"\n",
        );
        let err = load_with(Environment::Development, dir.path(), []).err();
        assert!(
            matches!(&err, Some(ConfigError::Validation(msg)) if msg.contains("auth.pending_ttl")),
            "got {err:?}"
        );
    }

    #[test]
    fn zero_leeway_is_allowed() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[auth.oidc]\nleeway = \"0s\"\n",
        );
        assert!(load_with(Environment::Development, dir.path(), []).is_ok());
    }

    #[test]
    fn zero_rate_limit_is_rejected() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[rate_limit.authenticated]\nrate_per_minute = 0\nburst = 1\n",
        );
        let err = load_with(Environment::Development, dir.path(), []).err();
        assert!(
            matches!(&err, Some(ConfigError::Validation(msg)) if msg.contains("rate_limit.authenticated")),
            "got {err:?}"
        );
    }

    #[test]
    fn delegation_defaults_load() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");
        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(settings.rate_limit.lookup.rate_per_minute, 10);
        assert_eq!(settings.rate_limit.lookup.burst, 5);
        assert_eq!(settings.rate_limit.contact_transfers.rate_per_minute, 10);
        assert_eq!(settings.rate_limit.contact_transfers.burst, 5);
        assert_eq!(settings.rate_limit.email_checks.rate_per_minute, 10);
        assert_eq!(settings.rate_limit.email_checks.burst, 5);
        assert_eq!(settings.jobs.schedules.delegation_expiry, "0 */5 * * * *");
    }

    #[test]
    fn ai_requests_rate_limit_defaults() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");
        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(settings.rate_limit.ai_requests.rate_per_minute, 20);
        assert_eq!(settings.rate_limit.ai_requests.burst, 5);
    }

    #[test]
    fn uploads_and_publish_buckets_default() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");
        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(settings.rate_limit.uploads.rate_per_minute, 30);
        assert_eq!(settings.rate_limit.uploads.burst, 10);
        assert_eq!(settings.rate_limit.publish_actions.rate_per_minute, 60);
        assert_eq!(settings.rate_limit.publish_actions.burst, 20);
    }

    #[test]
    fn email_previews_bucket_defaults() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");
        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(settings.rate_limit.email_previews.rate_per_minute, 60);
        assert_eq!(settings.rate_limit.email_previews.burst, 20);
    }

    #[test]
    fn zero_rate_is_refused_for_new_buckets() {
        for bucket in ["uploads", "publish_actions", "email_previews"] {
            let dir = open_tempdir();
            write(dir.path(), "default.toml", BASELINE);
            write(
                dir.path(),
                "development.toml",
                &format!(
                    "[rate_limit.{bucket}]
rate_per_minute = 1
burst = 0
"
                ),
            );
            let err = load_with(Environment::Development, dir.path(), []).err();
            let name = format!("rate_limit.{bucket}");
            assert!(
                matches!(&err, Some(ConfigError::Validation(msg)) if msg.contains(&name)),
                "got {err:?}"
            );
        }
    }

    #[test]
    fn oauth_schedules_default() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");
        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(settings.jobs.schedules.refresh_credentials, "0 */5 * * * *");
        assert_eq!(settings.jobs.schedules.oauth_state_purge, "0 0 * * * *");
    }

    #[test]
    fn publishing_defaults() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");
        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(
            settings.jobs.unknown_type_max_age,
            Duration::from_hours(7 * 24)
        );
        assert_eq!(settings.jobs.concurrency.get("publishing"), Some(&4));
        assert_eq!(settings.jobs.concurrency.get("contacts"), Some(&2));
        assert_eq!(settings.publishing.quota_grace, Duration::from_hours(24));
        let schedules = &settings.jobs.schedules;
        assert_eq!(schedules.delivery_due_sweep, "0 * * * * *");
        assert_eq!(schedules.account_preflight, "0 */10 * * * *");
        assert_eq!(schedules.notification_digest, "0 0 * * * *");
    }

    #[test]
    fn return_to_allowlist_rejects_relative_unparsable_query_and_fragment() {
        for (value, bad) in [
            ("https://app.example/done", false),
            ("postit://connected", false),
            ("https://app.example/done?x=1", true),
            ("https://app.example/done#top", true),
            ("/relative", true),
            ("https://[bad", true),
        ] {
            let dir = open_tempdir();
            write(dir.path(), "default.toml", BASELINE);
            write(
                dir.path(),
                "development.toml",
                &format!("[oauth]\nreturn_to_allowlist = [\"https://ok.example/\", \"{value}\"]\n"),
            );
            let result = load_with(Environment::Development, dir.path(), []);
            if bad {
                assert!(
                    matches!(&result, Err(ConfigError::Validation(msg))
                        if msg.contains("oauth.return_to_allowlist[1]")),
                    "{value}: got {:?}",
                    result.err()
                );
            } else {
                assert!(result.is_ok(), "{value}: got {:?}", result.err());
            }
        }
    }

    #[test]
    fn zero_lookup_rate_is_rejected() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[rate_limit.lookup]\nrate_per_minute = 0\nburst = 1\n",
        );
        let err = load_with(Environment::Development, dir.path(), []).err();
        assert!(
            matches!(&err, Some(ConfigError::Validation(msg)) if msg.contains("rate_limit.lookup")),
            "got {err:?}"
        );
    }

    #[test]
    fn zero_credential_check_rate_is_rejected() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[rate_limit.credential_checks]
rate_per_minute = 1
burst = 0
",
        );
        let err = load_with(Environment::Development, dir.path(), []).err();
        assert!(
            matches!(&err, Some(ConfigError::Validation(msg)) if msg.contains("rate_limit.credential_checks")),
            "got {err:?}"
        );
    }

    #[test]
    fn contacts_import_limits_load_and_zero_is_rejected() {
        let s = ok_settings(env_load(&[]));
        assert_eq!(s.contacts.csv_max_bytes, 52_428_800);
        assert_eq!(s.contacts.csv_max_rows, 200_000);
        for key in ["csv_max_bytes", "csv_max_rows"] {
            let dir = open_tempdir();
            write(dir.path(), "default.toml", BASELINE);
            write(
                dir.path(),
                "development.toml",
                &format!("[contacts]\n{key} = 0\n"),
            );
            let err = load_with(Environment::Development, dir.path(), []).err();
            assert!(
                matches!(&err, Some(ConfigError::Validation(msg)) if msg.contains(&format!("contacts.{key}"))),
                "{key}: got {err:?}"
            );
        }
    }

    #[test]
    fn zero_account_import_limits_are_rejected() {
        for key in ["csv_max_bytes", "csv_max_rows", "csv_concurrency"] {
            let dir = open_tempdir();
            write(dir.path(), "default.toml", BASELINE);
            write(
                dir.path(),
                "development.toml",
                &format!(
                    "[accounts]
{key} = 0
"
                ),
            );
            let err = load_with(Environment::Development, dir.path(), []).err();
            assert!(
                matches!(&err, Some(ConfigError::Validation(msg)) if msg.contains(&format!("accounts.{key}"))),
                "{key}: got {err:?}"
            );
        }
    }

    #[test]
    fn account_import_defaults_hold() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");
        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(settings.accounts.csv_max_bytes, 5_242_880);
        assert_eq!(settings.accounts.csv_max_rows, 1_000);
        assert_eq!(settings.accounts.csv_concurrency, 4);
        assert_eq!(settings.rate_limit.credential_checks.burst, 50);
    }

    #[test]
    fn request_timeout_and_body_limit_default() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");
        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(
            settings.server.request_timeout,
            std::time::Duration::from_secs(30)
        );
        assert_eq!(settings.server.body_limit, 1_048_576);
    }

    #[test]
    fn bracketed_env_value_becomes_a_list() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");
        let settings = ok_settings(load_with(
            Environment::Development,
            dir.path(),
            [
                (
                    "POSTIT__SERVER__TRUSTED_PROXIES".to_string(),
                    "[172.30.0.0/24, \"10.0.0.1\"]".to_string(),
                ),
                (
                    "POSTIT__HTTP__EXTRA_CA_FILES".to_string(),
                    "[/certs/ca.crt]".to_string(),
                ),
            ],
        ));
        assert_eq!(
            settings.server.trusted_proxies,
            vec!["172.30.0.0/24", "10.0.0.1"]
        );
        assert_eq!(
            settings.http.extra_ca_files,
            vec![std::path::PathBuf::from("/certs/ca.crt")]
        );
    }

    fn env_load(vars: &[(&str, &str)]) -> Result<Settings, ConfigError> {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");
        load_with(
            Environment::Development,
            dir.path(),
            vars.iter().map(|(k, v)| (k.to_string(), v.to_string())),
        )
    }

    #[test]
    fn all_digit_secrets_load_from_env_and_secrets_file() {
        let settings = ok_settings(env_load(&[
            ("POSTIT__DATABASE__PASSWORD", "12345678"),
            ("POSTIT__AUDIT__PSEUDONYM_KEY", "1e5"),
        ]));
        assert_eq!(settings.database.password.expose(), "12345678");
        assert_eq!(settings.audit.pseudonym_key.expose(), "1e5");

        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");
        let secrets = dir.path().join("postit.env");
        std::fs::write(
            &secrets,
            "POSTIT__DATABASE__PASSWORD=987654321
",
        )
        .unwrap_or_else(|e| unreachable!("write secrets file: {e}"));
        let settings = ok_settings(load_with(
            Environment::Development,
            dir.path(),
            [(
                "POSTIT_SECRETS_FILE".to_string(),
                secrets.display().to_string(),
            )],
        ));
        assert_eq!(settings.database.password.expose(), "987654321");
    }

    #[test]
    fn all_digit_secret_from_a_file_secret_loads() {
        let secret_dir = open_tempdir();
        let path = secret_dir.path().join("pw");
        std::fs::write(
            &path, "424242
",
        )
        .unwrap_or_default();
        let path = path.to_string_lossy().to_string();
        let settings = ok_settings(env_load(&[("POSTIT__DATABASE__PASSWORD_FILE", &path)]));
        assert_eq!(settings.database.password.expose(), "424242");
    }

    #[test]
    fn numeric_list_items_and_client_ids_stay_strings() {
        let settings = ok_settings(env_load(&[
            (
                "POSTIT__AUTH__OIDC__AUDIENCES",
                "[\"310245781236\", 42, true]",
            ),
            ("POSTIT__AUTH__OIDC__CLIENT_ID", "310245781237"),
        ]));
        assert_eq!(
            settings.auth.oidc.audiences,
            vec!["310245781236", "42", "true"]
        );
        assert_eq!(settings.auth.oidc.client_id, "310245781237");
    }

    #[test]
    fn numeric_bool_and_duration_settings_still_load_from_env() {
        let settings = ok_settings(env_load(&[
            ("POSTIT__SERVER__API_PORT", "61000"),
            ("POSTIT__SERVER__TLS__ENABLED", "false"),
            ("POSTIT__SERVER__WEB__ENABLED", "false"),
            ("POSTIT__AUTH__PENDING_TTL", "10days"),
            ("POSTIT__DATABASE__MAX_CONNECTIONS", "7"),
        ]));
        assert_eq!(settings.server.api_port, 61000);
        assert!(!settings.server.tls.enabled);
        assert_eq!(settings.database.max_connections, 7);
    }

    #[test]
    fn legal_paths_load_from_env_and_blank_values_are_unset() {
        let settings = ok_settings(env_load(&[
            ("POSTIT__LEGAL__PRIVACY_PATH", "../docs/legal/privacy.md"),
            ("POSTIT__LEGAL__TERMS_PATH", ""),
            ("POSTIT__LEGAL__DATA_DELETION_PATH", "   "),
        ]));
        assert_eq!(
            settings.legal.privacy_path,
            Some(std::path::PathBuf::from("../docs/legal/privacy.md"))
        );
        assert_eq!(settings.legal.terms_path, None);
        assert_eq!(settings.legal.data_deletion_path, None);
    }

    #[test]
    fn load_errors_never_contain_secret_values() {
        let err = env_load(&[
            ("POSTIT__DATABASE__PASSWORD", "s3cr3t-db-password-0451"),
            ("POSTIT__AUDIT__PSEUDONYM_KEY", "s3cr3t-key-0451"),
            ("POSTIT__SERVER__API_PORT", "not-a-port"),
        ])
        .err();
        let rendered = format!("{err:?}");
        assert!(err.is_some(), "invalid port must fail the load");
        assert!(!rendered.contains("0451"), "{rendered}");
    }

    #[test]
    fn mistyped_secret_values_are_not_echoed() {
        // A TOML integer where a string secret belongs makes figment report the value.
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[database]
password = 5550199
",
        );
        let err = load_with(Environment::Development, dir.path(), []).err();
        let Some(err) = err else {
            unreachable!("an integer password unexpectedly loaded");
        };
        let rendered = err.to_string();
        assert!(rendered.contains("database.password"), "{rendered}");
        assert!(!rendered.contains("5550199"), "{rendered}");
    }

    fn validation_error(env: Environment, env_toml: &str) -> String {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        // Isolate the rule under test: qa and production also require smtp tls.
        write(
            dir.path(),
            &format!("{env}.toml"),
            &format!(
                "[mail.smtp]
tls = \"starttls\"
{env_toml}"
            ),
        );
        match load_with(env, dir.path(), []) {
            Err(ConfigError::Validation(msg)) => msg,
            other => unreachable!("expected a validation error, got {other:?}"),
        }
    }

    #[test]
    fn http_issuer_is_rejected_outside_development() {
        let toml = "[auth.oidc]
issuer = \"http://auth.postit.com\"
";
        let msg = validation_error(Environment::Qa, toml);
        assert!(msg.contains("auth.oidc.issuer must be https"), "{msg}");

        // Development keeps its plain-http escape hatch.
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", toml);
        ok_settings(load_with(Environment::Development, dir.path(), []));
    }

    #[test]
    fn empty_audiences_are_rejected() {
        let msg = validation_error(
            Environment::Development,
            "[auth.oidc]
audiences = []
",
        );
        assert!(
            msg.contains("auth.oidc.audiences must not be empty"),
            "{msg}"
        );
    }

    #[test]
    fn mobile_client_ids_must_differ_from_the_web_client() {
        let msg = validation_error(
            Environment::Development,
            "[auth.oidc]
android_client_id = \"postit-app\"
",
        );
        assert!(
            msg.contains(
                "auth.oidc.client_id and auth.oidc.android_client_id must be different clients"
            ),
            "{msg}"
        );
    }

    #[test]
    fn android_and_ios_client_ids_must_differ() {
        let msg = validation_error(
            Environment::Development,
            "[auth.oidc]
android_client_id = \"postit-mobile\"
ios_client_id = \"postit-mobile\"
",
        );
        assert!(
            msg.contains(
                "auth.oidc.android_client_id and auth.oidc.ios_client_id must be different clients"
            ),
            "{msg}"
        );
    }

    #[test]
    fn allowed_clients_default_to_every_configured_client() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[auth.oidc]
android_client_id = \"postit-android\"
ios_client_id = \"\"
",
        );
        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(settings.auth.oidc.ios_client_id, None);
        assert_eq!(
            settings.auth.oidc.effective_allowed_clients(),
            vec!["postit-app".to_string(), "postit-android".to_string()]
        );
    }

    #[test]
    fn explicit_allowed_clients_still_override_the_default() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[auth.oidc]
android_client_id = \"postit-android\"
allowed_clients = [\"postit-app\"]
",
        );
        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(
            settings.auth.oidc.effective_allowed_clients(),
            vec!["postit-app".to_string()]
        );
        assert_eq!(
            settings.auth.oidc.unlisted_clients().collect::<Vec<_>>(),
            vec!["postit-android"]
        );
    }

    #[test]
    fn default_allowed_clients_leave_no_client_unlisted() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[auth.oidc]
android_client_id = \"postit-android\"
",
        );
        let settings = ok_settings(load_with(Environment::Development, dir.path(), []));
        assert_eq!(settings.auth.oidc.unlisted_clients().count(), 0);
    }

    #[test]
    fn bootstrap_email_and_subject_are_mutually_exclusive() {
        let msg = validation_error(
            Environment::Development,
            "[auth.bootstrap]
admin_subject = \"sub-1\"
",
        );
        assert!(
            msg.contains("auth.bootstrap.admin_email and admin_subject are mutually exclusive"),
            "{msg}"
        );
    }

    #[test]
    fn shipped_config_files_validate() {
        // backend/config/*.toml must keep loading after this task's new rules. Secrets are
        // supplied inline so no vault is needed.
        let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../config");
        let secrets = [
            ("POSTIT__DATABASE__USERNAME".to_string(), "u".to_string()),
            ("POSTIT__DATABASE__PASSWORD".to_string(), "p".to_string()),
            ("POSTIT__AUDIT__PSEUDONYM_KEY".to_string(), "k".to_string()),
            // Development enables the identity mail webhook, whose key `zitadel-bootstrap`
            // writes to `local.toml`.
            (
                "POSTIT__IDENTITY_MAIL__SIGNING_KEY".to_string(),
                KEY_A.to_string(),
            ),
            // Development turns web push on; its key comes from the vault.
            (
                "POSTIT__PUSH__VAPID_PRIVATE_KEY".to_string(),
                KEY_B.to_string(),
            ),
        ];
        // Development ships its own insecure keys and needs nothing more.
        let dev = ok_settings(load_with(Environment::Development, &dir, secrets.clone()));
        // Papercut on localhost, without TLS.
        assert!(dev.email.allow_private_hosts);
        assert!(!dev.accounts.allow_private_hosts);
        assert_eq!(
            dev.email.command_timeout,
            std::time::Duration::from_secs(30)
        );
        let mut qa_secrets = secrets.to_vec();
        qa_secrets.extend(
            [
                ("POSTIT__VAULT__KEYS__1", KEY_A),
                ("POSTIT__MEDIA__SIGNING_KEY", KEY_B),
                ("POSTIT__EMAIL__SIGNING_KEY", KEY_C),
                ("POSTIT__EMAIL__HASH_KEY", KEY_D),
            ]
            .map(|(k, v)| (k.to_string(), v.to_string())),
        );
        let qa = ok_settings(load_with(Environment::Qa, &dir, qa_secrets));
        assert!(!qa.email.allow_private_hosts);
        assert!(!qa.accounts.allow_private_hosts);
    }

    #[test]
    fn secrets_file_values_are_never_split_into_lists() {
        // Only real env vars get the `[a, b]` list form; a secret that happens to start with
        // `[` must reach its setting verbatim.
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "development.toml", "");
        let secrets = dir.path().join("postit.env");
        std::fs::write(&secrets, "POSTIT__DATABASE__PASSWORD=[abc]\n")
            .unwrap_or_else(|e| unreachable!("write secrets file: {e}"));
        let settings = ok_settings(load_with(
            Environment::Development,
            dir.path(),
            [(
                "POSTIT_SECRETS_FILE".to_string(),
                secrets.display().to_string(),
            )],
        ));
        assert_eq!(settings.database.password.expose(), "[abc]");
    }

    const KEY_A: &str = "0123456789abcdef0123456789abcdef";
    const KEY_B: &str = "fedcba9876543210fedcba9876543210";
    const KEY_C: &str = "abcdef0123456789abcdef0123456789";
    const KEY_D: &str = "11112222333344445555666677778888";

    fn vault_err(vars: &[(&str, &str)]) -> String {
        match env_load(vars) {
            Err(err) => err.to_string(),
            Ok(_) => unreachable!("config unexpectedly loaded"),
        }
    }

    /// A qa config with every required publishing secret, minus `drop`, plus `extra`.
    fn qa_load(drop: &[&str], extra: &[(&str, &str)]) -> Result<Settings, ConfigError> {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(dir.path(), "qa.toml", "[mail.smtp]\ntls = \"starttls\"\n");
        let mut vars: Vec<(String, String)> = [
            ("POSTIT__VAULT__KEYS__1", KEY_A),
            ("POSTIT__MEDIA__SIGNING_KEY", KEY_B),
            ("POSTIT__EMAIL__SIGNING_KEY", KEY_C),
            ("POSTIT__EMAIL__HASH_KEY", KEY_D),
        ]
        .iter()
        .filter(|(k, _)| !drop.contains(k))
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
        vars.extend(extra.iter().map(|(k, v)| (k.to_string(), v.to_string())));
        load_with(Environment::Qa, dir.path(), vars)
    }

    fn qa_err(drop: &[&str], extra: &[(&str, &str)]) -> String {
        qa_load(drop, extra).err().map_or_else(
            || unreachable!("qa config unexpectedly loaded"),
            |e| e.to_string(),
        )
    }

    #[test]
    fn vault_keys_load_from_env_and_file_identically() {
        let from_env = ok_settings(env_load(&[("POSTIT__VAULT__KEYS__1", KEY_A)]));

        let secret_dir = open_tempdir();
        let path = secret_dir.path().join("k1");
        std::fs::write(&path, format!("{KEY_A}\n")).unwrap_or_default();
        let path = path.to_string_lossy().to_string();
        let from_file = ok_settings(env_load(&[("POSTIT__VAULT__KEYS__1_FILE", &path)]));

        let a = from_env.vault.versions().unwrap_or_default();
        let b = from_file.vault.versions().unwrap_or_default();
        assert_eq!(a.len(), 1);
        assert_eq!(b.len(), 1);
        assert_eq!(a[0].0, b[0].0);
        assert_eq!(a[0].1.expose(), KEY_A);
        assert_eq!(b[0].1.expose(), KEY_A);
    }

    #[test]
    fn vault_versions_are_sorted_numerically() {
        let settings = ok_settings(env_load(&[
            ("POSTIT__VAULT__KEYS__10", KEY_B),
            ("POSTIT__VAULT__KEYS__2", KEY_A),
        ]));
        let versions: Vec<u32> = settings
            .vault
            .versions()
            .unwrap_or_default()
            .iter()
            .map(|(v, _)| *v)
            .collect();
        assert_eq!(versions, vec![2, 10]);
    }

    #[test]
    fn vault_version_must_be_canonical_positive_integer() {
        for bad in ["0", "01", "v2", "-1"] {
            let var = format!("POSTIT__VAULT__KEYS__{bad}");
            let msg = vault_err(&[(var.as_str(), KEY_A)]);
            assert!(msg.contains("vault.keys"), "{bad}: {msg}");
            assert!(!msg.contains(KEY_A), "{bad}: {msg}");
        }
    }

    #[test]
    fn vault_key_shorter_than_32_bytes_rejected() {
        let short = "0123456789abcdef0123456789abcde";
        assert_eq!(short.len(), 31);
        let msg = vault_err(&[("POSTIT__VAULT__KEYS__1", short)]);
        assert!(msg.contains("vault.keys.1"), "{msg}");
        assert!(msg.contains("32"), "{msg}");
        assert!(!msg.contains(short), "{msg}");
    }

    #[test]
    fn vault_key_with_surrounding_whitespace_rejected() {
        for bad in [
            format!(
                "{KEY_A}
"
            ),
            format!("{KEY_A} "),
            format!(" {KEY_A}"),
        ] {
            let msg = vault_err(&[("POSTIT__VAULT__KEYS__1", bad.as_str())]);
            assert!(msg.contains("POSTIT__VAULT__KEYS__1"), "{msg}");
            assert!(msg.contains("whitespace"), "{msg}");
            assert!(!msg.contains(KEY_A), "{msg}");
        }
    }

    #[test]
    fn vault_key_length_counts_raw_bytes() {
        // 31 key bytes plus a trailing space is 32 raw bytes, yet still refused for the space.
        let padded = "0123456789abcdef0123456789abcde ";
        assert_eq!(padded.len(), 32);
        let msg = vault_err(&[("POSTIT__VAULT__KEYS__1", padded)]);
        assert!(msg.contains("whitespace"), "{msg}");
    }

    #[test]
    fn vault_key_version_is_capped_at_i32_max() {
        let ok = ok_settings(env_load(&[("POSTIT__VAULT__KEYS__2147483647", KEY_A)]));
        assert_eq!(
            ok.vault.versions().unwrap_or_default()[0].0,
            i32::MAX as u32
        );
        let msg = vault_err(&[("POSTIT__VAULT__KEYS__2147483648", KEY_A)]);
        assert!(msg.contains("POSTIT__VAULT__KEYS__2147483648"), "{msg}");
        assert!(!msg.contains(KEY_A), "{msg}");
    }

    #[test]
    fn signing_key_shorter_than_32_bytes_rejected() {
        let short = "0123456789abcdef0123456789abcde";
        assert_eq!(short.len(), 31);
        for (var, name) in [
            ("POSTIT__MEDIA__SIGNING_KEY", "media.signing_key"),
            ("POSTIT__EMAIL__SIGNING_KEY", "email.signing_key"),
            ("POSTIT__EMAIL__HASH_KEY", "email.hash_key"),
        ] {
            let msg = vault_err(&[(var, short)]);
            assert!(msg.contains(var) && msg.contains(name), "{var}: {msg}");
            assert!(msg.contains("32"), "{var}: {msg}");
            assert!(!msg.contains(short), "{var}: {msg}");
            let msg = qa_err(&[var], &[(var, short)]);
            assert!(msg.contains("32") && !msg.contains(short), "{var}: {msg}");
        }
    }

    #[test]
    fn qa_requires_vault_and_signing_keys() {
        assert!(qa_load(&[], &[]).is_ok());
        for (var, name) in [
            ("POSTIT__VAULT__KEYS__1", "vault.keys.1"),
            ("POSTIT__MEDIA__SIGNING_KEY", "media.signing_key"),
            ("POSTIT__EMAIL__SIGNING_KEY", "email.signing_key"),
            ("POSTIT__EMAIL__HASH_KEY", "email.hash_key"),
        ] {
            let msg = qa_err(&[var], &[]);
            assert!(msg.contains(name) && msg.contains(var), "{var}: {msg}");
        }
    }

    #[test]
    fn development_needs_no_extra_secrets() {
        let settings = ok_settings(env_load(&[]));
        assert!(settings.vault.keys.is_empty());
        assert!(settings.media.signing_key.is_none());
        assert!(settings.email.signing_key.is_none());
        assert!(settings.email.hash_key.is_none());
    }

    #[test]
    fn development_keys_refused_outside_development() {
        let msg = qa_err(&[], &[("POSTIT__MEDIA__SIGNING_KEY", DEVELOPMENT_KEYS[1])]);
        assert!(msg.contains("development key"), "{msg}");
        let msg = qa_err(&[], &[("POSTIT__VAULT__KEYS__1", DEVELOPMENT_KEYS[0])]);
        assert!(msg.contains("development key"), "{msg}");
    }

    #[test]
    fn signing_keys_must_differ() {
        assert!(qa_load(&[], &[("POSTIT__EMAIL__SIGNING_KEY", KEY_B)]).is_err());
        assert!(qa_load(&[], &[("POSTIT__AUDIT__PSEUDONYM_KEY", KEY_B)]).is_err());
    }

    #[test]
    fn email_hash_key_required_outside_development() {
        let msg = qa_err(&["POSTIT__EMAIL__HASH_KEY"], &[]);
        assert!(
            msg.contains("email.hash_key") && msg.contains("POSTIT__EMAIL__HASH_KEY"),
            "{msg}"
        );
        assert!(qa_load(&[], &[]).is_ok());
    }

    #[test]
    fn email_hash_key_too_short_rejected() {
        let short = "0123456789abcdef0123456789abcde";
        assert_eq!(short.len(), 31);
        let msg = qa_err(&[], &[("POSTIT__EMAIL__HASH_KEY", short)]);
        assert!(
            msg.contains("email.hash_key") && msg.contains("POSTIT__EMAIL__HASH_KEY"),
            "{msg}"
        );
        assert!(msg.contains("32"), "{msg}");
        assert!(!msg.contains(short), "{msg}");
    }

    #[test]
    fn email_hash_key_refuses_the_development_value() {
        let dev = "insecure-dev-only-email-hash-key-01";
        assert!(DEVELOPMENT_KEYS.contains(&dev));
        let msg = qa_err(&[], &[("POSTIT__EMAIL__HASH_KEY", dev)]);
        assert!(msg.contains("email.hash_key"), "{msg}");
        assert!(msg.contains("development key"), "{msg}");
        assert!(!msg.contains(dev), "{msg}");
    }

    #[test]
    fn email_hash_key_must_differ_from_other_keys() {
        for (var, name) in [
            ("POSTIT__MEDIA__SIGNING_KEY", "media.signing_key"),
            ("POSTIT__EMAIL__SIGNING_KEY", "email.signing_key"),
            ("POSTIT__AUDIT__PSEUDONYM_KEY", "audit.pseudonym_key"),
        ] {
            let msg = qa_err(&[], &[(var, KEY_D)]);
            assert!(msg.contains("email.hash_key"), "{name}: {msg}");
            assert!(msg.contains(name), "{name}: {msg}");
            assert!(msg.contains("different keys"), "{name}: {msg}");
            assert!(!msg.contains(KEY_D), "{name}: {msg}");
        }
    }

    #[test]
    fn mistyped_email_hash_key_is_not_echoed() {
        let secret = "hash-secret-not-to-echo-0123456789";
        let msg = qa_err(
            &[],
            &[("POSTIT__EMAIL__HASH_KEY", &format!("[{secret}, other]"))],
        );
        assert!(msg.contains("email.hash_key"), "{msg}");
        assert!(!msg.contains(secret), "{msg}");
    }

    #[test]
    fn development_loads_with_the_shipped_email_hash_key() {
        let dir = Path::new(concat!(env!("CARGO_MANIFEST_DIR"), "/../../config"));
        let vars = [
            ("POSTIT__DATABASE__USERNAME", "unused"),
            ("POSTIT__DATABASE__PASSWORD", "unused"),
            ("POSTIT__AUDIT__PSEUDONYM_KEY", "development-pseudonym-key"),
            (
                "POSTIT__IDENTITY_MAIL__SIGNING_KEY",
                "identity-mail-test-key-0123456789",
            ),
            (
                "POSTIT__PUSH__VAPID_PRIVATE_KEY",
                "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw",
            ),
        ];
        let settings = ok_settings(load_with(
            Environment::Development,
            dir,
            vars.into_iter().map(|(k, v)| (k.to_owned(), v.to_owned())),
        ));
        assert_eq!(
            settings
                .email
                .hash_key
                .as_ref()
                .map(crate::RedactedSecret::expose),
            Some("insecure-dev-only-email-hash-key-01")
        );
    }

    #[test]
    fn push_enabled_requires_vapid() {
        let msg = vault_err(&[("POSTIT__PUSH__ENABLED", "true")]);
        assert!(msg.contains("push.vapid_private_key"), "{msg}");
        let msg = vault_err(&[
            ("POSTIT__PUSH__ENABLED", "true"),
            ("POSTIT__PUSH__VAPID_PRIVATE_KEY", KEY_A),
            ("POSTIT__PUSH__VAPID_SUBJECT", "  "),
        ]);
        assert!(msg.contains("push.vapid_subject"), "{msg}");
        let ok = ok_settings(env_load(&[
            ("POSTIT__PUSH__ENABLED", "true"),
            ("POSTIT__PUSH__VAPID_PRIVATE_KEY", KEY_A),
            ("POSTIT__PUSH__VAPID_SUBJECT", "mailto:ops@postit.com"),
        ]));
        assert!(ok.push.enabled);
        let msg = vault_err(&[
            ("POSTIT__PUSH__ENABLED", "true"),
            ("POSTIT__PUSH__VAPID_PRIVATE_KEY", KEY_A),
            ("POSTIT__PUSH__VAPID_SUBJECT", "ops@postit.com"),
        ]);
        assert!(msg.contains("push.vapid_subject"), "{msg}");
        // A scheme with nothing after it names no contact.
        for bare in ["mailto:", "https://", "mailto:  "] {
            let msg = vault_err(&[
                ("POSTIT__PUSH__ENABLED", "true"),
                ("POSTIT__PUSH__VAPID_PRIVATE_KEY", KEY_A),
                ("POSTIT__PUSH__VAPID_SUBJECT", bare),
            ]);
            assert!(msg.contains("push.vapid_subject"), "{bare}: {msg}");
        }
    }

    #[test]
    fn push_enabled_requires_vapid_in_every_environment() {
        let err = |extra: &[(&str, &str)]| match qa_load(&[], extra) {
            Err(err) => err.to_string(),
            Ok(_) => unreachable!("config unexpectedly loaded"),
        };
        let msg = err(&[("POSTIT__PUSH__ENABLED", "true")]);
        assert!(msg.contains("push.vapid_private_key"), "{msg}");
        let msg = err(&[
            ("POSTIT__PUSH__ENABLED", "true"),
            ("POSTIT__PUSH__VAPID_PRIVATE_KEY", KEY_A),
        ]);
        assert!(msg.contains("push.vapid_subject"), "{msg}");
        let ok = ok_settings(qa_load(
            &[],
            &[
                ("POSTIT__PUSH__ENABLED", "true"),
                ("POSTIT__PUSH__VAPID_PRIVATE_KEY", KEY_A),
                ("POSTIT__PUSH__VAPID_SUBJECT", "https://postit.com/contact"),
            ],
        ));
        assert!(ok.push.enabled);
    }

    #[test]
    fn development_config_turns_push_on() {
        let dev = std::fs::read_to_string(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../config/development.toml"
        ))
        .unwrap_or_default();
        let dev = dev.replace("\r\n", "\n");
        assert!(
            dev.contains("[push]\nenabled = true\nvapid_subject = \"mailto:admin@postit.local\"\n"),
            "development.toml must turn push on"
        );
        assert!(
            !dev.contains("vapid_private_key ="),
            "the VAPID private key belongs in the vault"
        );
    }

    #[test]
    fn redacted_dump_hides_new_secrets() {
        let settings = ok_settings(env_load(&[
            ("POSTIT__VAULT__KEYS__1", KEY_A),
            ("POSTIT__MEDIA__SIGNING_KEY", KEY_B),
            ("POSTIT__EMAIL__SIGNING_KEY", KEY_C),
            ("POSTIT__PUSH__VAPID_PRIVATE_KEY", "vapid-private-0451"),
        ]));
        let dump = settings.redacted_dump().unwrap_or(serde_json::Value::Null);
        let rendered = dump.to_string();
        for secret in [KEY_A, KEY_B, KEY_C, "vapid-private-0451"] {
            assert!(!rendered.contains(secret), "{rendered}");
        }
        assert_eq!(dump["vault"]["keys"]["1"], "[redacted]");
    }

    #[test]
    fn mistyped_vault_key_is_not_echoed() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[vault.keys]\n1 = 5550199\n",
        );
        let err = load_with(Environment::Development, dir.path(), []).err();
        let rendered = err.map_or_default(|e| e.to_string());
        assert_ne!(rendered, "");
        assert!(!rendered.contains("5550199"), "{rendered}");
    }

    #[test]
    fn reserved_sections_load_defaults() {
        let s = ok_settings(env_load(&[]));
        assert_eq!(s.publishing.max_attempts, 5);
        assert_eq!(s.publishing.sweep_grace, Duration::from_secs(120));
        assert_eq!(s.limits.email_daily_cap, 500);
        assert_eq!(s.limits.contacts_cap, 10_000);
        assert_eq!(s.ai.request_timeout, Duration::from_secs(120));
        assert_eq!(s.inbox.idle_interval, Duration::from_secs(3600));
        assert_eq!(s.retention.inbox_items, Duration::from_hours(4320));
    }

    #[test]
    fn limits_zero_means_unlimited_is_accepted() {
        let s = ok_settings(env_load(&[("POSTIT__LIMITS__EMAIL_DAILY_CAP", "0")]));
        assert_eq!(s.limits.email_daily_cap, 0);
    }

    #[test]
    fn platform_table_from_toml_and_env_file() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[platforms.tiktok]
client_id = \"abc\"
",
        );
        let secret = dir.path().join("tiktok-secret");
        std::fs::write(
            &secret,
            "s3cret-value
",
        )
        .unwrap_or_default();
        let path = secret.to_string_lossy().to_string();
        let s = ok_settings(load_with(
            Environment::Development,
            dir.path(),
            [(
                "POSTIT__PLATFORMS__TIKTOK__CLIENT_SECRET_FILE".to_owned(),
                path,
            )],
        ));
        let table = s.platforms.get("tiktok").map(|t| t.values().clone());
        let table = table.unwrap_or_default();
        assert_eq!(table.get("client_id"), Some(&serde_json::json!("abc")));
        assert_eq!(
            table.get("client_secret"),
            Some(&serde_json::json!("s3cret-value"))
        );
    }

    #[test]
    fn platform_tables_are_redacted() {
        let dir = open_tempdir();
        write(dir.path(), "default.toml", BASELINE);
        write(
            dir.path(),
            "development.toml",
            "[platforms.tiktok]
client_id = \"abc\"
client_secret = \"hunter22\"
",
        );
        let s = ok_settings(load_with(Environment::Development, dir.path(), []));
        let debug = format!("{s:?}");
        let dump = s
            .redacted_dump()
            .unwrap_or(serde_json::Value::Null)
            .to_string();
        for text in [debug, dump] {
            assert!(text.contains("client_id"), "{text}");
            assert!(text.contains("[redacted]"), "{text}");
            assert!(!text.contains("abc"), "{text}");
            assert!(!text.contains("hunter22"), "{text}");
        }
    }

    #[test]
    fn zero_durations_rejected_in_new_sections() {
        for (var, name) in [
            ("POSTIT__PUBLISHING__LEASE", "publishing.lease"),
            ("POSTIT__PUBLISHING__SWEEP_GRACE", "publishing.sweep_grace"),
            ("POSTIT__PUBLISHING__PARK_GRACE", "publishing.park_grace"),
            ("POSTIT__PUBLISHING__QUOTA_GRACE", "publishing.quota_grace"),
            ("POSTIT__AI__REQUEST_TIMEOUT", "ai.request_timeout"),
            ("POSTIT__RECURRENCE__LEAD", "recurrence.lead"),
            ("POSTIT__INBOX__ACTIVE_INTERVAL", "inbox.active_interval"),
            ("POSTIT__RETENTION__INBOX_ITEMS", "retention.inbox_items"),
        ] {
            let msg = vault_err(&[(var, "0s")]);
            assert!(msg.contains(name), "{var}: {msg}");
        }
        let msg = vault_err(&[("POSTIT__PUBLISHING__MAX_ATTEMPTS", "0")]);
        assert!(msg.contains("publishing.max_attempts"), "{msg}");
    }

    #[test]
    fn media_defaults_load() {
        let s = ok_settings(env_load(&[]));
        assert_eq!(s.media.image_max_bytes, 52_428_800);
        assert_eq!(s.media.video_max_bytes, 4_294_967_296);
        assert_eq!(s.media.thumbnail_max_pixels, 40_000_000);
        assert_eq!(s.media.shrink_max_pixels, 64_000_000);
        assert_eq!(s.media.ffprobe_path, std::path::PathBuf::from("ffprobe"));
        assert_eq!(s.media.idle_timeout, Duration::from_secs(60));
        assert_eq!(s.media.complete_timeout, Duration::from_secs(600));
        assert_eq!(s.jobs.schedules.media_gc, "0 50 3 * * *");
    }

    #[test]
    fn zero_media_limits_refused() {
        for (var, name, value) in [
            (
                "POSTIT__MEDIA__IMAGE_MAX_BYTES",
                "media.image_max_bytes",
                "0",
            ),
            (
                "POSTIT__MEDIA__VIDEO_MAX_BYTES",
                "media.video_max_bytes",
                "0",
            ),
            (
                "POSTIT__MEDIA__THUMBNAIL_MAX_PIXELS",
                "media.thumbnail_max_pixels",
                "0",
            ),
            (
                "POSTIT__MEDIA__SHRINK_MAX_PIXELS",
                "media.shrink_max_pixels",
                "0",
            ),
            ("POSTIT__MEDIA__IDLE_TIMEOUT", "media.idle_timeout", "0s"),
            (
                "POSTIT__MEDIA__COMPLETE_TIMEOUT",
                "media.complete_timeout",
                "0s",
            ),
        ] {
            let msg = vault_err(&[(var, value)]);
            assert!(msg.contains(name), "{var}: {msg}");
        }
    }

    #[test]
    fn identity_mail_defaults_hold() {
        let s = ok_settings(env_load(&[]));
        assert!(!s.identity_mail.enabled);
        assert_eq!(s.identity_mail.signature_tolerance, Duration::from_mins(5));
        assert_eq!(s.identity_mail.max_body_bytes, 65_536);
        assert_eq!(s.identity_mail.bind_addr(), None);
    }

    #[test]
    fn identity_mail_enabled_requires_bind() {
        let msg = vault_err(&[
            ("POSTIT__IDENTITY_MAIL__ENABLED", "true"),
            ("POSTIT__IDENTITY_MAIL__SIGNING_KEY", KEY_A),
        ]);
        assert!(msg.contains("identity_mail.bind"), "{msg}");
    }

    #[test]
    fn identity_mail_bind_must_be_a_socket_address() {
        let msg = vault_err(&[
            ("POSTIT__IDENTITY_MAIL__ENABLED", "true"),
            ("POSTIT__IDENTITY_MAIL__BIND", "nope"),
            ("POSTIT__IDENTITY_MAIL__SIGNING_KEY", KEY_A),
        ]);
        assert!(msg.contains("identity_mail.bind"), "{msg}");
    }

    #[test]
    fn identity_mail_enabled_requires_signing_key() {
        let msg = vault_err(&[
            ("POSTIT__IDENTITY_MAIL__ENABLED", "true"),
            ("POSTIT__IDENTITY_MAIL__BIND", "127.0.0.1:44312"),
        ]);
        assert!(msg.contains("identity_mail.signing_key"), "{msg}");
        assert!(msg.contains("POSTIT__IDENTITY_MAIL__SIGNING_KEY"), "{msg}");
        assert!(msg.contains("cargo xtask zitadel-bootstrap"), "{msg}");
        let ok = ok_settings(env_load(&[
            ("POSTIT__IDENTITY_MAIL__ENABLED", "true"),
            ("POSTIT__IDENTITY_MAIL__BIND", "127.0.0.1:44312"),
            ("POSTIT__IDENTITY_MAIL__SIGNING_KEY", KEY_A),
        ]));
        assert_eq!(
            ok.identity_mail.bind_addr(),
            Some("127.0.0.1:44312".parse().unwrap_or_else(|_| unreachable!()))
        );
    }

    #[test]
    fn identity_mail_tolerance_bounds() {
        for bad in ["0s", "2h"] {
            let msg = vault_err(&[("POSTIT__IDENTITY_MAIL__SIGNATURE_TOLERANCE", bad)]);
            assert!(
                msg.contains("identity_mail.signature_tolerance"),
                "{bad}: {msg}"
            );
        }
        let s = ok_settings(env_load(&[(
            "POSTIT__IDENTITY_MAIL__SIGNATURE_TOLERANCE",
            "1h",
        )]));
        assert_eq!(s.identity_mail.signature_tolerance, Duration::from_hours(1));
    }

    #[test]
    fn identity_mail_body_limit_bounds() {
        for bad in ["512", "2097152"] {
            let msg = vault_err(&[("POSTIT__IDENTITY_MAIL__MAX_BODY_BYTES", bad)]);
            assert!(msg.contains("identity_mail.max_body_bytes"), "{bad}: {msg}");
        }
        for good in ["1024", "1048576"] {
            let s = ok_settings(env_load(&[("POSTIT__IDENTITY_MAIL__MAX_BODY_BYTES", good)]));
            assert_eq!(
                s.identity_mail.max_body_bytes,
                good.parse::<usize>().unwrap_or(0)
            );
        }
    }

    #[test]
    fn identity_mail_signing_key_is_redacted() {
        let settings = ok_settings(env_load(&[(
            "POSTIT__IDENTITY_MAIL__SIGNING_KEY",
            "hook-signing-key-0451",
        )]));
        let rendered = settings
            .redacted_dump()
            .unwrap_or(serde_json::Value::Null)
            .to_string();
        assert!(!rendered.contains("hook-signing-key-0451"), "{rendered}");
        assert!(!format!("{settings:?}").contains("hook-signing-key-0451"));
    }
}
