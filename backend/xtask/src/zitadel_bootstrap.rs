//! `cargo xtask zitadel-bootstrap`, run from `backend/`: waits for the dev Zitadel
//! container, creates the `postit` project, the `postit-app` web application, the
//! `postit-android` and `postit-ios` native applications, and the `member@postit.com`
//! user, sets the login policy (registration from `ZITADEL_ALLOW_REGISTRATION`, default
//! allowed; a forced second factor from `ZITADEL_FORCE_MFA`, default off in development
//! and on in qa and production, per `POSTIT_ENV`; the web client's root as the default
//! redirect), then writes the generated client ids
//! and audiences into `config/local.toml`.
//! Mobile tokens carry the project ID in `aud`, so the audiences need no mobile entry. Every step is idempotent, so re-running after `compose down`
//! and back `up` is safe. Machine-user auth uses the JWT profile (RFC 7523) against the
//! machine key Zitadel prints once during `FirstInstance` setup (see
//! `docker/zitadel/steps.yaml`), which this task captures from `docker logs postit-zitadel`
//! on its first run and caches at `../docker/zitadel/machinekey/postit-bootstrap.json`.
//! It also installs postit's identity message texts, registers the
//! HTTP email provider that sends Zitadel's mail to postit's webhook (writing its signing
//! key to the development vault), and applies postit's branding (plan 03 D0c). Every
//! mutating call is printed. `--check` only reports and fails when the webhook provider
//! is not the active one or the login settings are out of date.

use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result, bail};
use jsonwebtoken::{Algorithm, EncodingKey, Header, encode};
use postit_config::{Environment, HttpSettings};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::zitadel_messages;

const ISSUER: &str = "https://postit.local:44300";
const CA_PATH: &str = "../docker/shared/nginx/certs/postit-dev-ca.crt";
const MACHINE_KEY_PATH: &str = "../docker/zitadel/machinekey/postit-bootstrap.json";
/// Pinned by `container_name` in `docker/docker-compose.development.yml`.
const ZITADEL_CONTAINER: &str = "postit-zitadel";
const LOCAL_TOML_PATH: &str = "config/local.toml";
const PROJECT_NAME: &str = "postit";
const WEB_APP: &str = "postit-app";
const ANDROID_APP: &str = "postit-android";
const IOS_APP: &str = "postit-ios";
/// The React web app, then Swagger UI's `oauth2-redirect.html` (plan 02 P3).
const WEB_REDIRECT_URIS: [&str; 2] = [
    "https://postit.local:44315/auth/callback",
    "https://postit.local:44310/docs/oauth2-redirect.html",
];
const WEB_POST_LOGOUT_REDIRECT_URIS: [&str; 1] = ["https://postit.local:44315/"];
/// The development flavor's custom scheme (plan 02 P11); qa and production use their own.
const MOBILE_REDIRECT_URIS: [&str; 1] = ["postit-dev://auth/callback"];
const MOBILE_POST_LOGOUT_REDIRECT_URIS: [&str; 1] = ["postit-dev://auth/logout"];

const MESSAGES_DIR: &str = "../docker/zitadel/messages";
/// The languages postit installs identity message texts in, one file each in `MESSAGES_DIR`.
pub(crate) const MESSAGE_LANGUAGES: [&str; 1] = ["en"];
const BRANDING_LOGO_PATH: &str = "../web/public/postit-f.svg";
/// The "post" ink baked into `postit-f.svg`, swapped for the dark login page.
const LOGO_INK: &str = "#1d1a1c";
const BRANDING_FONT_PATH: &str = "../docker/zitadel/branding/Onest.ttf";
const IDENTITY_MAIL_DESCRIPTION: &str = "postit: identity mail webhook";
const DEFAULT_IDENTITY_MAIL_URL: &str = "http://host.docker.internal:44312/internal/identity-mail";
const VAULT_POSTIT_ENV: &str = "../!ref/vault/development/postit.env";
const SIGNING_KEY_VAR: &str = "POSTIT__IDENTITY_MAIL__SIGNING_KEY";

const MEMBER_EMAIL: &str = "member@postit.com";
const MEMBER_PASSWORD: &str = "P@$$w0rd";

#[derive(Deserialize)]
struct MachineKey {
    #[serde(rename = "userId")]
    user_id: String,
    #[serde(rename = "keyId")]
    key_id: String,
    key: String,
}

#[derive(Serialize)]
struct Claims {
    iss: String,
    sub: String,
    aud: String,
    iat: u64,
    exp: u64,
}

pub async fn run(check_only: bool) -> Result<()> {
    load_env_file(Path::new("../docker/.env"))?;
    let allow_register =
        allow_registration(std::env::var("ZITADEL_ALLOW_REGISTRATION").ok().as_deref())?;
    let environment = Environment::resolve(true)?;
    let mfa = force_mfa(
        std::env::var("ZITADEL_FORCE_MFA").ok().as_deref(),
        environment,
    )?;
    if !check_only {
        // Fail before any change when the extracted vault is missing.
        read_env_file(Path::new(VAULT_POSTIT_ENV))?;
    }
    let client = trusted_client()?;

    println!("Waiting for Zitadel at {ISSUER} ...");
    wait_for_discovery(&client).await?;

    let machine_key = load_or_capture_machine_key()?;
    let access_token = machine_bearer_token(&client, &machine_key).await?;

    if check_only {
        check_identity_mail(&client, &access_token).await?;
        let stale = login_is_current(&client, &access_token).await?;
        if !stale.is_empty() {
            bail!(
                "the login is out of date: {}; run `cargo xtask zitadel-bootstrap`",
                stale.join(", ")
            );
        }
        return Ok(());
    }

    let project_id = ensure_project(&client, &access_token).await?;
    ensure_login(&client, &access_token).await?;
    ensure_login_policy(&client, &access_token, allow_register, mfa).await?;
    ensure_smtp_provider(&client, &access_token).await?;
    ensure_message_texts(&client, &access_token).await?;
    ensure_identity_mail_provider(&client, &access_token).await?;
    ensure_branding(&client, &access_token).await?;
    let web = ensure_app(
        &client,
        &access_token,
        &project_id,
        WEB_APP,
        web_oidc_config(),
    )
    .await?;
    let android = ensure_app(
        &client,
        &access_token,
        &project_id,
        ANDROID_APP,
        native_oidc_config(),
    )
    .await?;
    let ios = ensure_app(
        &client,
        &access_token,
        &project_id,
        IOS_APP,
        native_oidc_config(),
    )
    .await?;
    ensure_member_user(&client, &access_token).await?;

    write_local_toml(&local_toml(&web, &android, &ios, &project_id))?;

    println!("Done. backend/config/local.toml now has the web, Android and iOS client ids.");
    println!("Sign in at {ISSUER}/ui/console as admin@postit.com / P@$$w0rd");
    println!("App users: admin@postit.com / P@$$w0rd, member@postit.com / {MEMBER_PASSWORD}");
    let registration = if allow_register {
        "allowed"
    } else {
        "disabled"
    };
    println!("Registration: {registration}");
    let second_factor = if mfa { "required" } else { "optional" };
    println!("Second factor: {second_factor} ({environment})");
    Ok(())
}

fn trusted_client() -> Result<reqwest::Client> {
    let settings = HttpSettings {
        connect_timeout: Duration::from_secs(5),
        request_timeout: Duration::from_secs(15),
        user_agent: "postit-xtask/0".to_string(),
        extra_ca_files: vec![PathBuf::from(CA_PATH)],
    };
    postit_http::build_client(&settings).context("building a client trusting the dev CA")
}

async fn wait_for_discovery(client: &reqwest::Client) -> Result<()> {
    let url = format!("{ISSUER}/.well-known/openid-configuration");
    for attempt in 1..=60 {
        if let Ok(resp) = client.get(&url).send().await
            && resp.status().is_success()
        {
            return Ok(());
        }
        if attempt == 60 {
            bail!(
                "Zitadel never became reachable at {url}. Is the dev stack running (`./compose.ps1 up` or `./compose.sh up` from the repo root)?"
            );
        }
        tokio::time::sleep(Duration::from_secs(2)).await;
    }
    Ok(())
}

fn load_or_capture_machine_key() -> Result<MachineKey> {
    let path = Path::new(MACHINE_KEY_PATH);
    if !path.exists() {
        let raw = capture_machine_key_from_logs()?;
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::write(path, &raw).with_context(|| format!("writing {}", path.display()))?;
    }
    let raw =
        std::fs::read_to_string(path).with_context(|| format!("reading {}", path.display()))?;
    serde_json::from_str(&raw).with_context(|| format!("parsing {}", path.display()))
}

fn capture_machine_key_from_logs() -> Result<String> {
    // `docker logs` keeps the container's stdout and stderr apart, so search both.
    let output = std::process::Command::new("docker")
        .args(["logs", ZITADEL_CONTAINER])
        .output()
        .with_context(|| format!("running `docker logs {ZITADEL_CONTAINER}`"))?;
    let logs = format!(
        "{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    logs.lines()
        .rev()
        .find_map(|line| {
            let start = line.find(r#"{"type":"serviceaccount""#)?;
            Some(line[start..].to_string())
        })
        .context(
            "no machine key found in `docker logs postit-zitadel`; Zitadel's FirstInstance \
             setup only prints it once, on the run that created the machine user",
        )
}

async fn machine_bearer_token(
    client: &reqwest::Client,
    machine_key: &MachineKey,
) -> Result<String> {
    let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
    let claims = Claims {
        iss: machine_key.user_id.clone(),
        sub: machine_key.user_id.clone(),
        aud: ISSUER.to_string(),
        iat: now,
        exp: now + 3600,
    };
    let mut header = Header::new(Algorithm::RS256);
    header.kid = Some(machine_key.key_id.clone());
    let key = EncodingKey::from_rsa_pem(machine_key.key.as_bytes())
        .context("parsing the machine key's RSA private key")?;
    let assertion = encode(&header, &claims, &key).context("signing the JWT profile assertion")?;

    let resp = client
        .post(format!("{ISSUER}/oauth/v2/token"))
        .form(&[
            ("grant_type", "urn:ietf:params:oauth:grant-type:jwt-bearer"),
            ("assertion", &assertion),
            ("scope", "openid urn:zitadel:iam:org:project:id:zitadel:aud"),
        ])
        .send()
        .await
        .context("requesting an access token for the bootstrap machine user")?;
    let body: Value = check(resp, "authenticating the bootstrap machine user").await?;
    body["access_token"]
        .as_str()
        .map(str::to_string)
        .context("token response had no access_token")
}

async fn ensure_project(client: &reqwest::Client, token: &str) -> Result<String> {
    let resp = client
        .post(format!("{ISSUER}/management/v1/projects"))
        .bearer_auth(token)
        .json(&json!({ "name": PROJECT_NAME }))
        .send()
        .await?;
    if resp.status() == reqwest::StatusCode::CONFLICT {
        let resp = client
            .post(format!("{ISSUER}/management/v1/projects/_search"))
            .bearer_auth(token)
            .json(&json!({
                "queries": [{ "nameQuery": { "name": PROJECT_NAME, "method": "TEXT_QUERY_METHOD_EQUALS" } }]
            }))
            .send()
            .await?;
        let body: Value = check(resp, "looking up the existing postit project").await?;
        return body["result"][0]["id"]
            .as_str()
            .map(str::to_string)
            .context("project search returned no result");
    }
    let body: Value = check(resp, "creating the postit project").await?;
    body["id"]
        .as_str()
        .map(str::to_string)
        .context("project creation returned no id")
}

fn web_oidc_config() -> Value {
    json!({
        "redirectUris": WEB_REDIRECT_URIS,
        "responseTypes": ["OIDC_RESPONSE_TYPE_CODE"],
        "grantTypes": ["OIDC_GRANT_TYPE_AUTHORIZATION_CODE", "OIDC_GRANT_TYPE_REFRESH_TOKEN"],
        "appType": "OIDC_APP_TYPE_USER_AGENT",
        "authMethodType": "OIDC_AUTH_METHOD_TYPE_NONE",
        "postLogoutRedirectUris": WEB_POST_LOGOUT_REDIRECT_URIS,
        "devMode": true,
        "accessTokenType": "OIDC_TOKEN_TYPE_JWT",
    })
}

/// A native application: Zitadel accepts custom-scheme redirects for this type without
/// development mode.
fn native_oidc_config() -> Value {
    json!({
        "redirectUris": MOBILE_REDIRECT_URIS,
        "responseTypes": ["OIDC_RESPONSE_TYPE_CODE"],
        "grantTypes": ["OIDC_GRANT_TYPE_AUTHORIZATION_CODE", "OIDC_GRANT_TYPE_REFRESH_TOKEN"],
        "appType": "OIDC_APP_TYPE_NATIVE",
        "authMethodType": "OIDC_AUTH_METHOD_TYPE_NONE",
        "postLogoutRedirectUris": MOBILE_POST_LOGOUT_REDIRECT_URIS,
        "devMode": false,
        "accessTokenType": "OIDC_TOKEN_TYPE_JWT",
    })
}

async fn ensure_app(
    client: &reqwest::Client,
    token: &str,
    project_id: &str,
    name: &str,
    config: Value,
) -> Result<String> {
    let mut create = config.clone();
    create["name"] = json!(name);
    let resp = client
        .post(format!(
            "{ISSUER}/management/v1/projects/{project_id}/apps/oidc"
        ))
        .bearer_auth(token)
        .json(&create)
        .send()
        .await?;
    if resp.status() == reqwest::StatusCode::CONFLICT {
        let resp = client
            .post(format!(
                "{ISSUER}/management/v1/projects/{project_id}/apps/_search"
            ))
            .bearer_auth(token)
            .json(&json!({
                "queries": [{ "nameQuery": { "name": name, "method": "TEXT_QUERY_METHOD_EQUALS" } }]
            }))
            .send()
            .await?;
        let body: Value =
            check(resp, &format!("looking up the existing {name} application")).await?;
        let app = &body["result"][0];
        let app_id = app["id"].as_str().context("app search returned no id")?;
        let client_id = app["oidcConfig"]["clientId"]
            .as_str()
            .context("app search returned no clientId")?;
        // Bring an app created by an older run up to date, so a re-run adds new redirect URIs.
        let resp = client
            .put(format!(
                "{ISSUER}/management/v1/projects/{project_id}/apps/{app_id}/oidc_config"
            ))
            .bearer_auth(token)
            .json(&config)
            .send()
            .await?;
        if resp.status() != reqwest::StatusCode::BAD_REQUEST {
            // Zitadel answers 400 `COMMAND-1m88i` when nothing changed.
            check::<Value>(resp, &format!("updating the {name} redirect URIs")).await?;
        }
        return Ok(client_id.to_string());
    }
    let body: Value = check(resp, &format!("creating the {name} OIDC application")).await?;
    body["clientId"]
        .as_str()
        .map(str::to_string)
        .context("app creation returned no clientId")
}

const LOGIN_V2_FEATURE_PATH: &str = "/v2/features/instance";
const RESTRICTIONS_PATH: &str = "/admin/v1/restrictions";
const LOGIN_TRANSLATION_PATH: &str = "/v2/settings/hosted_login_translation";

fn login_v2_body() -> Value {
    json!({ "loginV2": { "required": true } })
}

fn login_v2_is_required(features: &Value) -> bool {
    features["loginV2"]["required"].as_bool().unwrap_or(false)
}

fn restrictions_body() -> Value {
    json!({ "disallowPublicOrgRegistration": true, "allowedLanguages": { "list": MESSAGE_LANGUAGES } })
}

fn restrictions_are_current(restrictions: &Value) -> bool {
    restrictions["disallowPublicOrgRegistration"].as_bool() == Some(true)
        && restrictions["allowedLanguages"] == json!(MESSAGE_LANGUAGES)
}

fn login_translation_body() -> Value {
    json!({
        "instance": true,
        "locale": "en",
        "translations": {
            "common": { "title": "Sign in to postit" },
            "loginname": {
                "title": "Sign in to postit",
                "labels": { "loginname": "Email" }
            },
            "register": { "description": "Create your postit account." }
        }
    })
}

fn login_translation_is_current(response: &Value) -> bool {
    response["translations"] == login_translation_body()["translations"]
}

/// The login settings postit requires and that are not in place yet.
async fn login_is_current(client: &reqwest::Client, token: &str) -> Result<Vec<&'static str>> {
    let mut stale = Vec::new();
    let resp = client
        .get(format!("{ISSUER}{LOGIN_V2_FEATURE_PATH}?inheritance=true"))
        .bearer_auth(token)
        .send()
        .await?;
    let features: Value = check(resp, "reading the login v2 feature").await?;
    if !login_v2_is_required(&features) {
        stale.push("login v2");
    }
    let resp = client
        .get(format!("{ISSUER}{RESTRICTIONS_PATH}"))
        .bearer_auth(token)
        .send()
        .await?;
    let restrictions: Value = check(resp, "reading the instance restrictions").await?;
    if !restrictions_are_current(&restrictions) {
        stale.push("restrictions");
    }
    let resp = client
        .get(format!(
            "{ISSUER}{LOGIN_TRANSLATION_PATH}?instance=true&locale=en&ignoreInheritance=true"
        ))
        .bearer_auth(token)
        .send()
        .await?;
    let translation: Value = check(resp, "reading the login wording").await?;
    if !login_translation_is_current(&translation) {
        stale.push("login wording");
    }
    Ok(stale)
}

/// Requires Login V2, restricts the instance to English with no public organization
/// registration, and sets postit's login wording, writing only what differs.
async fn ensure_login(client: &reqwest::Client, token: &str) -> Result<()> {
    for part in login_is_current(client, token).await? {
        match part {
            "login v2" => {
                println!("PUT {LOGIN_V2_FEATURE_PATH} (require login v2)");
                let resp = client
                    .put(format!("{ISSUER}{LOGIN_V2_FEATURE_PATH}"))
                    .bearer_auth(token)
                    .json(&login_v2_body())
                    .send()
                    .await?;
                check::<Value>(resp, "requiring login v2").await?;
            }
            "restrictions" => {
                println!(
                    "PUT {RESTRICTIONS_PATH} (English only, no public organization registration)"
                );
                let resp = client
                    .put(format!("{ISSUER}{RESTRICTIONS_PATH}"))
                    .bearer_auth(token)
                    .json(&restrictions_body())
                    .send()
                    .await?;
                check::<Value>(resp, "setting the instance restrictions").await?;
            }
            "login wording" => {
                println!("PUT {LOGIN_TRANSLATION_PATH} (login wording)");
                let resp = client
                    .put(format!("{ISSUER}{LOGIN_TRANSLATION_PATH}"))
                    .bearer_auth(token)
                    .json(&login_translation_body())
                    .send()
                    .await?;
                check::<Value>(resp, "setting the login wording").await?;
                println!(
                    "the login shows new wording within an hour, or once postit-zitadel-login restarts"
                );
            }
            other => bail!("unknown login setting out of date: {other}"),
        }
    }
    Ok(())
}

/// `ZITADEL_ALLOW_REGISTRATION`: unset or empty allows self-registration.
fn allow_registration(value: Option<&str>) -> Result<bool> {
    bool_setting("ZITADEL_ALLOW_REGISTRATION", value, true)
}

/// `ZITADEL_FORCE_MFA`: unset or empty forces a second factor everywhere but development.
fn force_mfa(value: Option<&str>, environment: Environment) -> Result<bool> {
    bool_setting(
        "ZITADEL_FORCE_MFA",
        value,
        environment != Environment::Development,
    )
}

/// A true/false setting named `name`; unset or empty gives `default`.
fn bool_setting(name: &str, value: Option<&str>, default: bool) -> Result<bool> {
    match value
        .map_or_default(str::trim)
        .to_ascii_lowercase()
        .as_str()
    {
        "" => Ok(default),
        "true" | "1" => Ok(true),
        "false" | "0" => Ok(false),
        _ => bail!(
            "{name} must be true or false, got {:?}",
            value.unwrap_or_default()
        ),
    }
}

const LOGIN_POLICY_PATH: &str = "/management/v1/policies/login";

/// The org's login policy with registration set, a second factor either forced on every
/// sign-in (`force_mfa`) or never forced or prompted for, and the web client as the default
/// redirect: where Zitadel sends a person whose sign-in it cannot continue, such as one who
/// opened an emailed link in another browser. Unset, that is Zitadel's own console. The
/// org starts on the instance default (`isDefault`), which is replaced by a custom policy
/// (POST) once; later runs update that custom policy (PUT). Zitadel omits false fields,
/// so a missing `isDefault` means custom.
fn login_policy_request(
    current: &Value,
    allow_register: bool,
    force_mfa: bool,
) -> (reqwest::Method, &'static str, Value) {
    let mut policy = current["policy"].clone();
    let is_default = policy["isDefault"].as_bool().unwrap_or(false);
    if let Some(fields) = policy.as_object_mut() {
        for read_only in ["isDefault", "details", "id"] {
            fields.remove(read_only);
        }
        fields.insert("allowRegister".into(), json!(allow_register));
        fields.insert(
            "defaultRedirectUri".into(),
            json!(WEB_POST_LOGOUT_REDIRECT_URIS[0]),
        );
        fields.insert("forceMfa".into(), json!(force_mfa));
        // Forced for every sign-in, not only username and password ones.
        fields.insert("forceMfaLocalOnly".into(), json!(false));
        if !force_mfa {
            // A zero skip lifetime means Zitadel never asks to set up a second factor.
            fields.insert("mfaInitSkipLifetime".into(), json!("0s"));
        }
    }
    let method = if is_default {
        reqwest::Method::POST
    } else {
        reqwest::Method::PUT
    };
    (method, LOGIN_POLICY_PATH, policy)
}

async fn ensure_login_policy(
    client: &reqwest::Client,
    token: &str,
    allow_register: bool,
    force_mfa: bool,
) -> Result<()> {
    let resp = client
        .get(format!("{ISSUER}{LOGIN_POLICY_PATH}"))
        .bearer_auth(token)
        .send()
        .await?;
    let current: Value = check(resp, "reading the login policy").await?;
    let (method, path, body) = login_policy_request(&current, allow_register, force_mfa);
    let resp = client
        .request(method, format!("{ISSUER}{path}"))
        .bearer_auth(token)
        .json(&body)
        .send()
        .await?;
    if resp.status() == reqwest::StatusCode::BAD_REQUEST {
        let text = resp.text().await.unwrap_or_default();
        // Zitadel answers 400 `Errors.Org.LoginPolicy.NotChanged` when nothing changed.
        if text.contains("NotChanged") {
            return Ok(());
        }
        bail!("setting the login policy failed: 400 Bad Request: {text}");
    }
    check::<Value>(resp, "setting the login policy").await?;
    Ok(())
}

/// Marks the SMTP provider this task owns, so re-runs find it instead of adding another.
const SMTP_DESCRIPTION: &str = "postit dev: host SMTP tool";

/// Zitadel's own mail (email verification, password reset) through the operator's local
/// SMTP tool (e.g. Papercut) on the Docker host, the same one the postit server uses.
fn smtp_provider_body() -> Value {
    json!({
        "senderAddress": "noreply@postit.local",
        "senderName": "postit",
        "tls": false,
        "host": "host.docker.internal:25",
        "description": SMTP_DESCRIPTION,
    })
}

#[derive(Debug, PartialEq, Eq)]
enum SmtpStep {
    Create,
    /// Ours exists; it stays the inactive fallback, so it is never activated here.
    Keep,
}

/// What to do given an `_search` result. Ours is found by its description.
fn smtp_step(list: &Value) -> SmtpStep {
    if providers_of(list)
        .iter()
        .any(|p| p["description"] == SMTP_DESCRIPTION)
    {
        SmtpStep::Keep
    } else {
        SmtpStep::Create
    }
}

fn providers_of(list: &Value) -> &[Value] {
    list["result"].as_array().map_or_default(Vec::as_slice)
}

async fn list_email_providers(client: &reqwest::Client, token: &str) -> Result<Value> {
    let resp = client
        .post(format!("{ISSUER}/admin/v1/email/_search"))
        .bearer_auth(token)
        .json(&json!({}))
        .send()
        .await?;
    check(resp, "listing the email providers").await
}

/// Adds the SMTP provider when missing. It is not activated: postit's webhook provider is
/// the active one, and this stays as the inactive fallback.
async fn ensure_smtp_provider(client: &reqwest::Client, token: &str) -> Result<()> {
    let list = list_email_providers(client, token).await?;
    if smtp_step(&list) == SmtpStep::Keep {
        return Ok(());
    }
    println!("POST /admin/v1/email/smtp (create the inactive SMTP fallback)");
    let resp = client
        .post(format!("{ISSUER}/admin/v1/email/smtp"))
        .bearer_auth(token)
        .json(&smtp_provider_body())
        .send()
        .await?;
    check::<Value>(resp, "adding the SMTP provider").await?;
    Ok(())
}

#[derive(Debug, PartialEq, Eq)]
enum ProviderStep {
    /// `POST /admin/v1/email/http`, which returns the signing key.
    Create,
    /// `PUT /admin/v1/email/http/{id}`, no rotation.
    UpdateEndpoint(String),
    /// The same `PUT` with `"expirationSigningKey": "0s"`, which returns a new signing key.
    RotateKey(String),
    /// `POST /admin/v1/email/{id}/_activate`.
    Activate(String),
    /// An active provider that is neither of ours: change nothing and warn.
    KeepOperatorProvider,
}

/// The steps to make our HTTP provider the active one, in order, given the `_search`
/// result, whether the vault already holds the signing key, and the webhook endpoint.
/// The caller always activates the id that `Create` returns, so `Create` is never
/// followed by `Activate` here.
fn provider_plan(list: &Value, vault_has_key: bool, endpoint: &str) -> Vec<ProviderStep> {
    let providers = providers_of(list);
    let is_active = |p: &Value| p["state"] == "EMAIL_PROVIDER_ACTIVE";
    if providers.iter().any(|p| {
        is_active(p)
            && p["description"] != IDENTITY_MAIL_DESCRIPTION
            && p["description"] != SMTP_DESCRIPTION
    }) {
        return vec![ProviderStep::KeepOperatorProvider];
    }
    let Some(ours) = providers
        .iter()
        .find(|p| p["description"] == IDENTITY_MAIL_DESCRIPTION)
    else {
        return vec![ProviderStep::Create];
    };
    let Some(id) = ours["id"].as_str().map(str::to_string) else {
        return vec![ProviderStep::Create];
    };
    let mut steps = Vec::new();
    if !vault_has_key {
        // A rotation sends the endpoint too, so it covers a changed endpoint.
        steps.push(ProviderStep::RotateKey(id.clone()));
    } else if ours["http"]["endpoint"] != endpoint {
        steps.push(ProviderStep::UpdateEndpoint(id.clone()));
    }
    if !is_active(ours) {
        steps.push(ProviderStep::Activate(id));
    }
    steps
}

/// The webhook endpoint Zitadel posts identity mail to.
fn identity_mail_endpoint() -> String {
    std::env::var("ZITADEL_IDENTITY_MAIL_URL")
        .ok()
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| DEFAULT_IDENTITY_MAIL_URL.to_string())
}

/// The contents of a dotenv file, or an error naming the path when it is missing.
fn read_env_file(path: &Path) -> Result<String> {
    match std::fs::read_to_string(path) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => bail!(
            "{} does not exist; extract !ref/vault.7z (`./vault.ps1 unpack` or `./vault.sh unpack`) first",
            path.display()
        ),
        other => other.with_context(|| format!("reading {}", path.display())),
    }
}

/// The value of `key` on a `KEY=value` line, without surrounding quotes.
fn env_line_value<'a>(line: &'a str, key: &str) -> Option<&'a str> {
    let line = line.strip_prefix('\u{feff}').unwrap_or(line);
    let line = line.strip_prefix("export ").map_or(line, str::trim_start);
    let value = line.strip_prefix(key)?.strip_prefix('=')?.trim();
    Some(value.trim_matches(|c| c == '\'' || c == '"'))
}

/// Whether the dotenv file sets `key` to a non-empty value.
fn env_has_value(path: &Path, key: &str) -> Result<bool> {
    let content = read_env_file(path)?;
    Ok(content
        .lines()
        .any(|line| env_line_value(line, key).is_some_and(|v| !v.is_empty())))
}

/// Replaces or appends `KEY='value'` in a dotenv file. Other lines and their order stay.
fn upsert_env_value(path: &Path, key: &str, value: &str) -> Result<()> {
    if value.contains(['\'', '\n', '\r']) {
        bail!("the value for {key} cannot be single-quoted");
    }
    let content = read_env_file(path)?;
    let eol = if content.contains("\r\n") {
        "\r\n"
    } else {
        "\n"
    };
    let new_line = format!("{key}='{value}'");
    let mut replaced = false;
    let mut lines: Vec<String> = content
        .lines()
        .map(|line| {
            if !replaced && env_line_value(line, key).is_some() {
                replaced = true;
                new_line.clone()
            } else {
                line.to_string()
            }
        })
        .collect();
    if !replaced {
        lines.push(new_line);
    }
    let mut out = lines.join(eol);
    out.push_str(eol);
    // Write a sibling file, then rename over the original, so a crash cannot truncate it.
    // The temp file is owner-only (0600) from creation, and takes the original's mode
    // before the rename, so the secrets file never becomes more permissive.
    let dir = path
        .parent()
        .filter(|d| !d.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    let mut temp = tempfile::NamedTempFile::new_in(dir)
        .with_context(|| format!("creating a temp file in {}", dir.display()))?;
    std::io::Write::write_all(&mut temp, out.as_bytes())
        .with_context(|| format!("writing {}", temp.path().display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = std::fs::metadata(path).map_or(0o600, |m| m.permissions().mode() & 0o7777);
        std::fs::set_permissions(temp.path(), std::fs::Permissions::from_mode(mode))
            .with_context(|| format!("setting the mode of {}", temp.path().display()))?;
    }
    temp.persist(path)
        .map(drop)
        .with_context(|| format!("replacing {}", path.display()))
}

async fn put_http_provider(
    client: &reqwest::Client,
    token: &str,
    id: &str,
    endpoint: &str,
    rotate: bool,
) -> Result<Value> {
    let mut body = json!({ "endpoint": endpoint, "description": IDENTITY_MAIL_DESCRIPTION });
    if rotate {
        body["expirationSigningKey"] = json!("0s");
    }
    let resp = client
        .put(format!("{ISSUER}/admin/v1/email/http/{id}"))
        .bearer_auth(token)
        .json(&body)
        .send()
        .await?;
    check(resp, "updating the webhook email provider").await
}

async fn activate_provider(client: &reqwest::Client, token: &str, id: &str) -> Result<()> {
    println!("POST /admin/v1/email/{id}/_activate");
    let resp = client
        .post(format!("{ISSUER}/admin/v1/email/{id}/_activate"))
        .bearer_auth(token)
        .json(&json!({}))
        .send()
        .await?;
    check::<Value>(resp, "activating the webhook email provider").await?;
    Ok(())
}

/// Stores a signing key Zitadel just returned. The key is never printed.
fn store_signing_key(response: &Value) -> Result<()> {
    let key = response["signingKey"]
        .as_str()
        .filter(|k| !k.is_empty())
        .context("Zitadel returned no signingKey")?;
    upsert_env_value(Path::new(VAULT_POSTIT_ENV), SIGNING_KEY_VAR, key)?;
    println!(
        "Wrote {SIGNING_KEY_VAR} to !ref/vault/development/postit.env; restart postit and re-pack vault.7z"
    );
    Ok(())
}

/// Makes the HTTP provider that delivers Zitadel's mail to postit the active one.
async fn ensure_identity_mail_provider(client: &reqwest::Client, token: &str) -> Result<()> {
    let endpoint = identity_mail_endpoint();
    let has_key = env_has_value(Path::new(VAULT_POSTIT_ENV), SIGNING_KEY_VAR)?;
    let list = list_email_providers(client, token).await?;
    for step in provider_plan(&list, has_key, &endpoint) {
        match step {
            ProviderStep::KeepOperatorProvider => {
                eprintln!(
                    "warning: an email provider you set up is active; leaving it. postit's \
                     webhook provider is not used until you activate it in the Zitadel console."
                );
            }
            ProviderStep::Create => {
                println!("POST /admin/v1/email/http (create the webhook provider)");
                let resp = client
                    .post(format!("{ISSUER}/admin/v1/email/http"))
                    .bearer_auth(token)
                    .json(&json!({
                        "endpoint": endpoint,
                        "description": IDENTITY_MAIL_DESCRIPTION,
                    }))
                    .send()
                    .await?;
                let created: Value = check(resp, "adding the webhook email provider").await?;
                store_signing_key(&created)?;
                let id = created["id"]
                    .as_str()
                    .context("webhook provider creation returned no id")?;
                activate_provider(client, token, id).await?;
            }
            ProviderStep::UpdateEndpoint(id) => {
                println!("PUT /admin/v1/email/http/{id} (update the endpoint)");
                put_http_provider(client, token, &id, &endpoint, false).await?;
            }
            ProviderStep::RotateKey(id) => {
                println!("PUT /admin/v1/email/http/{id} (rotate the signing key)");
                let rotated = put_http_provider(client, token, &id, &endpoint, true).await?;
                store_signing_key(&rotated)?;
            }
            ProviderStep::Activate(id) => activate_provider(client, token, &id).await?,
        }
    }
    Ok(())
}

/// The message texts one language file asks for, as `(route, body)` pairs.
fn message_text_requests(language: &str) -> Result<Vec<(String, Value)>> {
    let path = Path::new(MESSAGES_DIR).join(format!("{language}.yaml"));
    let texts = zitadel_messages::load(&path)?;
    zitadel_messages::requests(language, &texts)
}

/// Whether the text at `route` already matches `body`.
async fn message_text_is_current(
    client: &reqwest::Client,
    token: &str,
    route: &str,
    body: &Value,
) -> Result<bool> {
    let resp = client
        .get(format!("{ISSUER}{route}"))
        .bearer_auth(token)
        .send()
        .await?;
    let current: Value = check(resp, &format!("reading {route}")).await?;
    Ok(zitadel_messages::is_current(body, &current["customText"]))
}

/// Installs postit's texts for each identity message, in every language it ships, writing only
/// the texts that differ, so a re-run reports no changes.
async fn ensure_message_texts(client: &reqwest::Client, token: &str) -> Result<()> {
    for language in MESSAGE_LANGUAGES {
        let requests = message_text_requests(language)?;
        let mut unchanged = 0;
        for (route, body) in &requests {
            if message_text_is_current(client, token, route, body).await? {
                unchanged += 1;
                continue;
            }
            println!("PUT {route}");
            let resp = client
                .put(format!("{ISSUER}{route}"))
                .bearer_auth(token)
                .json(body)
                .send()
                .await?;
            check::<Value>(resp, &format!("setting {route}")).await?;
        }
        println!(
            "texts {language}: {unchanged} of {} up to date",
            requests.len()
        );
    }
    Ok(())
}

/// `--check`: lists the providers and reports the texts, and fails when postit's webhook
/// provider is not the active one or a text is out of date.
async fn check_identity_mail(client: &reqwest::Client, token: &str) -> Result<()> {
    let list = list_email_providers(client, token).await?;
    for p in providers_of(&list) {
        println!(
            "provider {} ({}): {}",
            p["id"].as_str().unwrap_or("?"),
            p["description"].as_str().unwrap_or("?"),
            p["state"].as_str().unwrap_or("?")
        );
    }
    let mut texts_current = true;
    for language in MESSAGE_LANGUAGES {
        let requests = message_text_requests(language)?;
        let mut stale = Vec::new();
        for (route, body) in &requests {
            if !message_text_is_current(client, token, route, body).await? {
                stale.push(route.as_str());
            }
        }
        if stale.is_empty() {
            println!("texts {language}: {} up to date", requests.len());
        } else {
            texts_current = false;
            println!("texts {language}: out of date: {}", stale.join(", "));
        }
    }
    let active_is_ours = providers_of(&list).iter().any(|p| {
        p["state"] == "EMAIL_PROVIDER_ACTIVE" && p["description"] == IDENTITY_MAIL_DESCRIPTION
    });
    if !active_is_ours {
        bail!(
            "postit's webhook email provider is not the active one; run `cargo xtask zitadel-bootstrap`"
        );
    }
    if !texts_current {
        bail!("postit's message texts are out of date; run `cargo xtask zitadel-bootstrap`");
    }
    Ok(())
}

const LABEL_POLICY_PATH: &str = "/admin/v1/policies/label";

/// postit's brand colors, light and dark.
fn label_policy_body() -> Value {
    json!({
        "primaryColor": "#df528a",
        "backgroundColor": "#f8fafc",
        "fontColor": "#1f1e24",
        "warnColor": "#b91c1c",
        "primaryColorDark": "#f27aa6",
        "backgroundColorDark": "#1f1e24",
        "fontColorDark": "#f8fafc",
        "warnColorDark": "#f87171",
        "hideLoginNameSuffix": false,
        "disableWatermark": false,
        "themeMode": "THEME_MODE_AUTO",
    })
}

/// Whether `policy` (as `policy_of` returns it) already has every field of `body`. Zitadel
/// omits a `false` flag, so a missing boolean counts as `false`.
fn label_policy_is_current(body: &Value, policy: &Value) -> bool {
    body.as_object().is_some_and(|fields| {
        fields.iter().all(|(name, wanted)| match policy.get(name) {
            Some(current) => current == wanted,
            None => wanted == &Value::Bool(false),
        })
    })
}

/// A label policy without the fields that change on every read.
fn policy_of(response: &Value) -> Value {
    let mut policy = response["policy"].clone();
    if let Some(fields) = policy.as_object_mut() {
        fields.remove("details");
    }
    policy
}

async fn get_label_policy(client: &reqwest::Client, token: &str, preview: bool) -> Result<Value> {
    let suffix = if preview { "/_preview" } else { "" };
    let resp = client
        .get(format!("{ISSUER}{LABEL_POLICY_PATH}{suffix}"))
        .bearer_auth(token)
        .send()
        .await?;
    check(resp, "reading the label policy").await
}

/// One label policy asset: the upload path suffix, the policy field holding its URL, its
/// file name, media type, and bytes.
struct BrandingAsset {
    kind: &'static str,
    field: &'static str,
    name: &'static str,
    mime: &'static str,
    bytes: Vec<u8>,
}

/// The full wordmark for the light login page, a copy with the "post" ink swapped for the
/// dark theme's font color for the dark page, and the font.
fn branding_assets() -> Result<[BrandingAsset; 3]> {
    let read = |path: &str| std::fs::read(path).with_context(|| format!("reading {path}"));
    let logo = read(BRANDING_LOGO_PATH)?;
    let dark = dark_logo(&String::from_utf8(logo.clone()).context("the logo is not UTF-8")?)?;
    Ok([
        BrandingAsset {
            kind: "logo",
            field: "logoUrl",
            name: "postit-f.svg",
            mime: "image/svg+xml",
            bytes: logo,
        },
        BrandingAsset {
            kind: "logo/dark",
            field: "logoUrlDark",
            name: "postit-f-dark.svg",
            mime: "image/svg+xml",
            bytes: dark.into_bytes(),
        },
        BrandingAsset {
            kind: "font",
            field: "fontUrl",
            name: "Onest.ttf",
            mime: "font/ttf",
            bytes: read(BRANDING_FONT_PATH)?,
        },
    ])
}

/// The wordmark with its "post" ink replaced by the dark theme's font color, so it reads on
/// the dark login page; the pink "it" and sparkle keep their color.
fn dark_logo(svg: &str) -> Result<String> {
    let lower = svg.to_ascii_lowercase();
    if !lower.contains(LOGO_INK) {
        bail!("the logo no longer uses the ink color {LOGO_INK}; update LOGO_INK");
    }
    let dark = label_policy_body()["fontColorDark"]
        .as_str()
        .context("the label policy has no dark font color")?
        .to_owned();
    // ASCII lowercasing keeps byte offsets, so matches in `lower` index into `svg`.
    let mut out = String::with_capacity(svg.len());
    let mut last = 0;
    for (start, found) in lower.match_indices(LOGO_INK) {
        out.push_str(&svg[last..start]);
        out.push_str(&dark);
        last = start + found.len();
    }
    out.push_str(&svg[last..]);
    Ok(out)
}

/// The bytes Zitadel serves at an asset URL, or `None` when they cannot be read.
async fn current_asset(client: &reqwest::Client, token: &str, url: &str) -> Option<Vec<u8>> {
    let resp = client.get(url).bearer_auth(token).send().await.ok()?;
    if !resp.status().is_success() {
        return None;
    }
    resp.bytes().await.ok().map(|b| b.to_vec())
}

async fn upload_asset(client: &reqwest::Client, token: &str, asset: &BrandingAsset) -> Result<()> {
    let kind = asset.kind;
    println!("POST /assets/v1/instance/policy/label/{kind}");
    let part = reqwest::multipart::Part::bytes(asset.bytes.clone())
        .file_name(asset.name)
        .mime_str(asset.mime)?;
    let resp = client
        .post(format!("{ISSUER}/assets/v1/instance/policy/label/{kind}"))
        .bearer_auth(token)
        .multipart(reqwest::multipart::Form::new().part("file", part))
        .send()
        .await?;
    // A successful upload answers with an empty body.
    let status = resp.status();
    if !status.is_success() {
        let text = resp.text().await.unwrap_or_default();
        bail!("uploading the {kind} failed: {status}: {text}");
    }
    Ok(())
}

/// Applies postit's colors, logos (light and dark), and font to the instance label policy
/// and activates it when the pending policy differs from the active one. The colors are
/// written only when they differ (Zitadel answers 400 `INSTANCE-28fHe` to a PUT that
/// changes nothing, which still counts as success); each asset is uploaded only when the
/// pending policy has none or Zitadel serves different bytes for it.
async fn ensure_branding(client: &reqwest::Client, token: &str) -> Result<()> {
    let body = label_policy_body();
    let pending = policy_of(&get_label_policy(client, token, true).await?);
    if label_policy_is_current(&body, &pending) {
        println!("label policy: brand colors up to date");
    } else {
        println!("PUT {LABEL_POLICY_PATH} (set the brand colors)");
        let resp = client
            .put(format!("{ISSUER}{LABEL_POLICY_PATH}"))
            .bearer_auth(token)
            .json(&body)
            .send()
            .await?;
        if resp.status() == reqwest::StatusCode::BAD_REQUEST {
            let text = resp.text().await.unwrap_or_default();
            if !text.contains("INSTANCE-28fHe") {
                bail!("setting the label policy failed: 400 Bad Request: {text}");
            }
        } else {
            check::<Value>(resp, "setting the label policy").await?;
        }
    }
    let pending = policy_of(&get_label_policy(client, token, true).await?);
    for asset in branding_assets()? {
        let current = match pending[asset.field].as_str().filter(|v| !v.is_empty()) {
            Some(url) => current_asset(client, token, url).await,
            None => None,
        };
        if current.as_deref() == Some(asset.bytes.as_slice()) {
            println!("label policy: {} up to date", asset.kind);
        } else {
            upload_asset(client, token, &asset).await?;
        }
    }
    let pending = policy_of(&get_label_policy(client, token, true).await?);
    let active = policy_of(&get_label_policy(client, token, false).await?);
    if pending != active {
        println!("POST {LABEL_POLICY_PATH}/_activate");
        let resp = client
            .post(format!("{ISSUER}{LABEL_POLICY_PATH}/_activate"))
            .bearer_auth(token)
            .json(&json!({}))
            .send()
            .await?;
        check::<Value>(resp, "activating the label policy").await?;
    }
    Ok(())
}

/// Loads `docker/.env` into the process environment without overriding variables already
/// set. A missing file is fine; a malformed one is an error, because dotenvy stops at the
/// first bad line and every setting below it would be silently ignored.
fn load_env_file(path: &Path) -> Result<()> {
    match dotenvy::from_path(path) {
        Err(e) if !e.not_found() => Err(e).with_context(|| format!("reading {}", path.display())),
        _ => Ok(()),
    }
}

async fn ensure_member_user(client: &reqwest::Client, token: &str) -> Result<()> {
    let resp = client
        .post(format!("{ISSUER}/management/v1/users/human/_import"))
        .bearer_auth(token)
        .json(&json!({
            "userName": MEMBER_EMAIL,
            "profile": { "firstName": "Postit", "lastName": "Member" },
            "email": { "email": MEMBER_EMAIL, "isEmailVerified": true },
            "password": MEMBER_PASSWORD,
            "passwordChangeRequired": false,
        }))
        .send()
        .await?;
    if resp.status() == reqwest::StatusCode::CONFLICT {
        return Ok(());
    }
    check::<Value>(resp, "creating the member@postit.com user").await?;
    Ok(())
}

async fn check<T: serde::de::DeserializeOwned>(resp: reqwest::Response, action: &str) -> Result<T> {
    let status = resp.status();
    let text = resp.text().await.unwrap_or_default();
    if !status.is_success() {
        bail!("{action} failed: {status}: {text}");
    }
    serde_json::from_str(&text).with_context(|| format!("{action}: parsing response: {text}"))
}

fn local_toml(web: &str, android: &str, ios: &str, project_id: &str) -> String {
    format!(
        r#"# Generated by `cargo xtask zitadel-bootstrap`. Safe to delete and regenerate;
# re-running the bootstrap task is idempotent. Git-ignored (see .gitignore).

[auth.oidc]
client_id = "{web}"
android_client_id = "{android}"
ios_client_id = "{ios}"
audiences = ["{web}", "{project_id}"]
"#
    )
}

fn write_local_toml(contents: &str) -> Result<()> {
    let path = Path::new(LOCAL_TOML_PATH);
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    std::fs::write(path, contents).with_context(|| format!("writing {}", path.display()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn login_requests_are_postits() {
        assert_eq!(login_v2_body(), json!({ "loginV2": { "required": true } }));
        assert_eq!(
            restrictions_body(),
            json!({ "disallowPublicOrgRegistration": true, "allowedLanguages": { "list": ["en"] } })
        );
        assert_eq!(
            login_translation_body(),
            json!({
                "instance": true,
                "locale": "en",
                "translations": {
                    "common": { "title": "Sign in to postit" },
                    "loginname": {
                        "title": "Sign in to postit",
                        "labels": { "loginname": "Email" }
                    },
                    "register": { "description": "Create your postit account." }
                }
            })
        );
    }

    #[test]
    fn login_state_is_compared_with_what_zitadel_returns() {
        assert!(login_v2_is_required(
            &json!({ "loginV2": { "required": true, "source": "SOURCE_INSTANCE" } })
        ));
        assert!(!login_v2_is_required(
            &json!({ "loginV2": { "source": "SOURCE_INSTANCE" } })
        ));
        assert!(restrictions_are_current(
            &json!({ "disallowPublicOrgRegistration": true, "allowedLanguages": ["en"] })
        ));
        assert!(!restrictions_are_current(
            &json!({ "allowedLanguages": ["en", "de"] })
        ));
        let ours = login_translation_body()["translations"].clone();
        assert!(login_translation_is_current(
            &json!({ "etag": "x", "translations": ours })
        ));
        assert!(!login_translation_is_current(
            &json!({ "translations": {} })
        ));
    }

    #[test]
    fn label_policy_is_current_treats_a_missing_flag_as_false() {
        let body = label_policy_body();
        let mut policy = body.clone();
        if let Some(fields) = policy.as_object_mut() {
            fields.remove("hideLoginNameSuffix");
            fields.remove("disableWatermark");
            fields.insert("isDefault".into(), json!(true));
        }
        assert!(label_policy_is_current(&body, &policy));
        policy["primaryColor"] = json!("#000000");
        assert!(!label_policy_is_current(&body, &policy));
    }

    #[test]
    fn local_toml_lists_every_client() {
        let toml = local_toml("web-1", "android-1", "ios-1", "project-1");
        assert!(toml.contains("client_id = \"web-1\""), "{toml}");
        assert!(toml.contains("android_client_id = \"android-1\""), "{toml}");
        assert!(toml.contains("ios_client_id = \"ios-1\""), "{toml}");
        assert!(
            toml.contains("audiences = [\"web-1\", \"project-1\"]"),
            "{toml}"
        );
    }

    #[test]
    fn native_apps_use_custom_schemes_without_dev_mode() {
        let config = native_oidc_config();
        assert_eq!(config["appType"], "OIDC_APP_TYPE_NATIVE");
        assert_eq!(config["authMethodType"], "OIDC_AUTH_METHOD_TYPE_NONE");
        assert_eq!(config["devMode"], false);
        assert_eq!(config["redirectUris"][0], "postit-dev://auth/callback");
        assert_eq!(
            config["postLogoutRedirectUris"][0],
            "postit-dev://auth/logout"
        );
        assert_eq!(config["accessTokenType"], "OIDC_TOKEN_TYPE_JWT");
    }

    #[test]
    fn web_app_keeps_only_web_redirects() {
        let config = web_oidc_config();
        let uris = config["redirectUris"].as_array().map(Vec::len);
        assert_eq!(uris, Some(2));
        assert_eq!(config["appType"], "OIDC_APP_TYPE_USER_AGENT");
    }

    #[test]
    fn allow_registration_defaults_to_true() {
        assert!(allow_registration(None).unwrap_or_else(|e| unreachable!("{e}")));
        assert!(allow_registration(Some("")).unwrap_or_else(|e| unreachable!("{e}")));
    }

    #[test]
    fn allow_registration_reads_true_and_false() {
        for (v, want) in [
            ("true", true),
            ("TRUE", true),
            ("1", true),
            ("false", false),
            ("False", false),
            ("0", false),
        ] {
            assert_eq!(
                allow_registration(Some(v)).unwrap_or_else(|e| unreachable!("{e}")),
                want,
                "{v}"
            );
        }
    }

    #[test]
    fn allow_registration_rejects_other_values() {
        let err = allow_registration(Some("maybe"))
            .err()
            .unwrap_or_else(|| unreachable!("accepted"));
        assert!(
            err.to_string().contains("ZITADEL_ALLOW_REGISTRATION"),
            "{err}"
        );
    }

    #[test]
    fn force_mfa_defaults_to_off_in_development_only() {
        for (env, want) in [
            (Environment::Development, false),
            (Environment::Qa, true),
            (Environment::Production, true),
        ] {
            assert_eq!(
                force_mfa(None, env).unwrap_or_else(|e| unreachable!("{e}")),
                want,
                "{env}"
            );
            assert_eq!(
                force_mfa(Some(" "), env).unwrap_or_else(|e| unreachable!("{e}")),
                want,
                "{env}"
            );
        }
    }

    #[test]
    fn force_mfa_setting_overrides_the_environment_default() {
        assert!(
            force_mfa(Some("true"), Environment::Development)
                .unwrap_or_else(|e| unreachable!("{e}"))
        );
        assert!(
            !force_mfa(Some("0"), Environment::Production).unwrap_or_else(|e| unreachable!("{e}"))
        );
    }

    #[test]
    fn force_mfa_rejects_other_values() {
        let err = force_mfa(Some("yes please"), Environment::Qa)
            .err()
            .unwrap_or_else(|| unreachable!("accepted"));
        assert!(err.to_string().contains("ZITADEL_FORCE_MFA"), "{err}");
    }

    #[test]
    fn login_policy_request_forces_mfa_when_asked() {
        let current = json!({ "policy": { "isDefault": true, "forceMfa": false,
            "mfaInitSkipLifetime": "0s", "secondFactors": ["SECOND_FACTOR_TYPE_OTP"] } });
        let (_, _, body) = login_policy_request(&current, true, true);
        assert_eq!(body["forceMfa"], json!(true));
        // Forced means every sign-in without a second factor must set one up first.
        assert_eq!(body["forceMfaLocalOnly"], json!(false));
        assert_eq!(body["secondFactors"], json!(["SECOND_FACTOR_TYPE_OTP"]));
    }

    #[test]
    fn login_policy_request_adds_a_custom_policy_over_the_default() {
        let current = json!({ "policy": { "isDefault": true, "allowUsernamePassword": true, "allowRegister": true,
            "forceMfa": true, "mfaInitSkipLifetime": "2592000s", "passwordlessType": "PASSWORDLESS_TYPE_ALLOWED" } });
        let (method, path, body) = login_policy_request(&current, false, false);
        assert_eq!(method, reqwest::Method::POST);
        assert_eq!(path, "/management/v1/policies/login");
        assert_eq!(body["allowRegister"], json!(false));
        assert_eq!(body["forceMfa"], json!(false));
        assert_eq!(body["mfaInitSkipLifetime"], json!("0s"));
        assert_eq!(body["allowUsernamePassword"], json!(true));
        assert_eq!(body["passwordlessType"], json!("PASSWORDLESS_TYPE_ALLOWED"));
        assert!(body.get("isDefault").is_none());
    }

    #[test]
    fn login_policy_request_updates_a_custom_policy() {
        let current = json!({ "policy": { "isDefault": false, "allowRegister": false, "forceMfa": false,
            "mfaInitSkipLifetime": "0s" } });
        let (method, path, body) = login_policy_request(&current, true, false);
        assert_eq!(method, reqwest::Method::PUT);
        assert_eq!(path, "/management/v1/policies/login");
        assert_eq!(body["allowRegister"], json!(true));
    }

    #[test]
    fn login_policy_request_returns_people_to_the_web_client() {
        let root = "https://postit.local:44315/";
        // A new policy, a policy without the field, and one with another address.
        for current in [
            json!({ "policy": { "isDefault": true, "passwordCheckLifetime": "864000s" } }),
            json!({ "policy": { "passwordCheckLifetime": "864000s" } }),
            json!({ "policy": { "passwordCheckLifetime": "864000s",
                "defaultRedirectUri": "https://old.test/" } }),
        ] {
            let (_, _, body) = login_policy_request(&current, true, false);
            assert_eq!(body["defaultRedirectUri"], json!(root));
            assert_eq!(body["passwordCheckLifetime"], json!("864000s"));
        }
        // The root, never the callback: the person arrives without a sign-in response.
        assert!(WEB_REDIRECT_URIS[0].starts_with(root));
    }

    #[test]
    fn login_policy_request_reads_a_missing_is_default_as_custom() {
        // Zitadel's JSON leaves out false values, so a custom policy has no `isDefault`.
        let current = json!({ "policy": { "allowRegister": true } });
        let (method, _, _) = login_policy_request(&current, true, false);
        assert_eq!(method, reqwest::Method::PUT);
    }

    #[test]
    fn smtp_provider_points_at_the_host_smtp_tool() {
        let body = smtp_provider_body();
        assert_eq!(body["host"], json!("host.docker.internal:25"));
        assert_eq!(body["tls"], json!(false));
        assert_eq!(body["senderAddress"], json!("noreply@postit.local"));
        assert_eq!(body["description"], json!(SMTP_DESCRIPTION));
    }

    #[test]
    fn smtp_step_creates_ours_only_when_missing() {
        assert_eq!(smtp_step(&json!({})), SmtpStep::Create);
        let inactive_other = json!({ "result": [{ "id": "x", "description": "theirs" }] });
        assert_eq!(smtp_step(&inactive_other), SmtpStep::Create);
    }

    #[test]
    fn smtp_step_never_activates_ours() {
        // Ours stays the inactive fallback, whatever state it is in.
        for state in ["EMAIL_PROVIDER_INACTIVE", "EMAIL_PROVIDER_ACTIVE"] {
            let list = json!({ "result": [
                { "id": "ours", "description": SMTP_DESCRIPTION, "state": state },
            ] });
            assert_eq!(smtp_step(&list), SmtpStep::Keep, "{state}");
        }
    }

    const ENDPOINT: &str = "http://host.docker.internal:44312/internal/identity-mail";

    fn ours(state: &str, endpoint: &str) -> Value {
        json!({ "id": "ours", "description": IDENTITY_MAIL_DESCRIPTION, "state": state,
            "http": { "endpoint": endpoint } })
    }

    fn smtp(state: &str) -> Value {
        json!({ "id": "smtp", "description": SMTP_DESCRIPTION, "state": state, "smtp": {} })
    }

    fn list(providers: impl IntoIterator<Item = Value>) -> Value {
        json!({ "result": providers.into_iter().collect::<Vec<_>>() })
    }

    #[test]
    fn provider_plan_creates_when_missing() {
        assert_eq!(
            provider_plan(&list(vec![]), true, ENDPOINT),
            [ProviderStep::Create]
        );
        // Our SMTP provider active: the caller activates what Create returns.
        assert_eq!(
            provider_plan(&list(vec![smtp("EMAIL_PROVIDER_ACTIVE")]), false, ENDPOINT),
            [ProviderStep::Create]
        );
    }

    #[test]
    fn provider_plan_activates_an_inactive_provider() {
        let l = list(vec![
            smtp("EMAIL_PROVIDER_ACTIVE"),
            ours("EMAIL_PROVIDER_INACTIVE", ENDPOINT),
        ]);
        assert_eq!(
            provider_plan(&l, true, ENDPOINT),
            [ProviderStep::Activate("ours".into())]
        );
    }

    #[test]
    fn provider_plan_is_empty_when_all_is_in_place() {
        let l = list(vec![ours("EMAIL_PROVIDER_ACTIVE", ENDPOINT)]);
        assert_eq!(provider_plan(&l, true, ENDPOINT), []);
    }

    #[test]
    fn provider_plan_updates_a_changed_endpoint() {
        let l = list(vec![ours("EMAIL_PROVIDER_ACTIVE", "http://old/x")]);
        assert_eq!(
            provider_plan(&l, true, ENDPOINT),
            [ProviderStep::UpdateEndpoint("ours".into())]
        );
    }

    #[test]
    fn provider_plan_rotates_when_the_vault_lost_the_key() {
        let l = list(vec![ours("EMAIL_PROVIDER_ACTIVE", ENDPOINT)]);
        assert_eq!(
            provider_plan(&l, false, ENDPOINT),
            [ProviderStep::RotateKey("ours".into())]
        );
        // A rotation also carries the endpoint, so no separate update.
        let changed = list(vec![ours("EMAIL_PROVIDER_ACTIVE", "http://old/x")]);
        assert_eq!(
            provider_plan(&changed, false, ENDPOINT),
            [ProviderStep::RotateKey("ours".into())]
        );
    }

    #[test]
    fn provider_plan_fixes_then_activates_an_inactive_provider() {
        let l = list(vec![
            smtp("EMAIL_PROVIDER_ACTIVE"),
            ours("EMAIL_PROVIDER_INACTIVE", "http://old/x"),
        ]);
        assert_eq!(
            provider_plan(&l, false, ENDPOINT),
            [
                ProviderStep::RotateKey("ours".into()),
                ProviderStep::Activate("ours".into())
            ]
        );
    }

    #[test]
    fn provider_plan_leaves_an_operator_provider_alone() {
        let theirs =
            json!({ "id": "theirs", "description": "console", "state": "EMAIL_PROVIDER_ACTIVE" });
        let l = list(vec![theirs, ours("EMAIL_PROVIDER_INACTIVE", ENDPOINT)]);
        assert_eq!(
            provider_plan(&l, true, ENDPOINT),
            [ProviderStep::KeepOperatorProvider]
        );
    }

    fn env_file(content: &str) -> (tempfile::TempDir, PathBuf) {
        let dir = tempfile::tempdir().unwrap_or_else(|e| unreachable!("{e}"));
        let path = dir.path().join("postit.env");
        std::fs::write(&path, content).unwrap_or_else(|e| unreachable!("{e}"));
        (dir, path)
    }

    fn read(path: &Path) -> String {
        std::fs::read_to_string(path).unwrap_or_else(|e| unreachable!("{e}"))
    }

    #[test]
    fn upsert_env_value_replaces_in_place_and_keeps_the_rest() {
        let (_d, path) = env_file(
            "# head
A=1
KEY='old'

# tail
B=2
",
        );
        upsert_env_value(&path, "KEY", "new").unwrap_or_else(|e| unreachable!("{e:#}"));
        assert_eq!(
            read(&path),
            "# head
A=1
KEY='new'

# tail
B=2
"
        );
    }

    #[test]
    fn upsert_env_value_appends_after_a_missing_trailing_newline() {
        let (_d, path) = env_file("A=1");
        upsert_env_value(&path, "KEY", "v").unwrap_or_else(|e| unreachable!("{e:#}"));
        assert_eq!(
            read(&path),
            "A=1
KEY='v'
"
        );
    }

    #[test]
    fn upsert_env_value_does_not_touch_similar_keys_or_comments() {
        let (_d, path) = env_file(
            "# KEY=commented
KEY_2=x
",
        );
        upsert_env_value(&path, "KEY", "v").unwrap_or_else(|e| unreachable!("{e:#}"));
        assert_eq!(
            read(&path),
            "# KEY=commented
KEY_2=x
KEY='v'
"
        );
    }

    #[test]
    fn upsert_env_value_refuses_a_missing_file() {
        let dir = tempfile::tempdir().unwrap_or_else(|e| unreachable!("{e}"));
        let path = dir.path().join("nope.env");
        let err = upsert_env_value(&path, "KEY", "v")
            .err()
            .unwrap_or_else(|| unreachable!("accepted"));
        let text = format!("{err:#}");
        assert!(text.contains("nope.env"), "{text}");
        assert!(text.contains("extract !ref/vault.7z"), "{text}");
        assert!(!path.exists());
    }

    #[test]
    fn env_values_tolerate_a_bom_and_export() {
        let (_d, path) = env_file("\u{feff}A=1\nexport B='2'\n");
        for key in ["A", "B"] {
            assert!(env_has_value(&path, key).unwrap_or_else(|e| unreachable!("{e:#}")));
        }
        upsert_env_value(&path, "B", "3").unwrap_or_else(|e| unreachable!("{e:#}"));
        assert_eq!(read(&path), "\u{feff}A=1\nB='3'\n");
    }

    #[cfg(unix)]
    #[test]
    fn upsert_env_value_keeps_the_file_mode() {
        use std::os::unix::fs::PermissionsExt;
        let (_d, path) = env_file(
            "A=1
",
        );
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))
            .unwrap_or_else(|e| unreachable!("{e}"));
        upsert_env_value(&path, "KEY", "v").unwrap_or_else(|e| unreachable!("{e:#}"));
        let mode = std::fs::metadata(&path)
            .unwrap_or_else(|e| unreachable!("{e}"))
            .permissions()
            .mode();
        assert_eq!(mode & 0o777, 0o600);
    }

    #[test]
    fn upsert_env_value_leaves_no_temp_file() {
        let (dir, path) = env_file("A=1\n");
        upsert_env_value(&path, "KEY", "v").unwrap_or_else(|e| unreachable!("{e:#}"));
        let names: Vec<_> = std::fs::read_dir(dir.path())
            .unwrap_or_else(|e| unreachable!("{e}"))
            .filter_map(|e| e.ok().map(|e| e.file_name()))
            .collect();
        assert_eq!(names.len(), 1, "{names:?}");
    }

    #[test]
    fn upsert_env_value_rejects_a_value_that_cannot_be_single_quoted() {
        let (_d, path) = env_file(
            "A=1
",
        );
        assert!(upsert_env_value(&path, "KEY", "it's").is_err());
    }

    #[test]
    fn env_has_value_sees_only_a_non_empty_value() {
        let (_d, path) = env_file(
            "A=1
B=''
C='x'
# D=y
",
        );
        for (key, want) in [
            ("A", true),
            ("B", false),
            ("C", true),
            ("D", false),
            ("E", false),
        ] {
            assert_eq!(
                env_has_value(&path, key).unwrap_or_else(|e| unreachable!("{e:#}")),
                want,
                "{key}"
            );
        }
    }

    #[test]
    fn label_policy_body_uses_brand_colors() {
        let body = label_policy_body();
        assert_eq!(body["primaryColor"], "#df528a");
        assert_eq!(body["backgroundColor"], "#f8fafc");
        assert_eq!(body["fontColor"], "#1f1e24");
        assert_eq!(body["warnColor"], "#b91c1c");
        for field in [
            "primaryColorDark",
            "backgroundColorDark",
            "fontColorDark",
            "warnColorDark",
        ] {
            assert!(
                body[field].as_str().is_some_and(|c| c.starts_with('#')),
                "{field}"
            );
        }
    }

    #[test]
    fn dark_logo_swaps_only_the_ink() {
        let svg = "<style>.a{fill:#1d1a1c}.b{fill:#e0679f}</style>";
        let dark = dark_logo(svg).unwrap_or_else(|e| unreachable!("{e}"));
        assert_eq!(dark, "<style>.a{fill:#f8fafc}.b{fill:#e0679f}</style>");
        assert!(dark_logo("<svg/>").is_err());
    }

    #[test]
    fn dark_logo_matches_the_ink_in_any_case() {
        let svg = "<style>.a{fill:#1D1A1C}.b{fill:#1d1A1c}.c{fill:#E0679F}</style>";
        let dark = dark_logo(svg).unwrap_or_else(|e| unreachable!("{e}"));
        assert_eq!(
            dark,
            "<style>.a{fill:#f8fafc}.b{fill:#f8fafc}.c{fill:#E0679F}</style>"
        );
    }

    #[test]
    fn load_env_file_ignores_a_missing_file() {
        let dir = tempfile::tempdir().unwrap_or_else(|e| unreachable!("{e}"));
        assert!(load_env_file(&dir.path().join(".env")).is_ok());
    }

    #[test]
    fn load_env_file_rejects_a_malformed_file() {
        let dir = tempfile::tempdir().unwrap_or_else(|e| unreachable!("{e}"));
        let path = dir.path().join(".env");
        std::fs::write(
            &path,
            "this line has no equals sign
",
        )
        .unwrap_or_else(|e| unreachable!("{e}"));
        let err = load_env_file(&path)
            .err()
            .unwrap_or_else(|| unreachable!("accepted"));
        assert!(err.to_string().contains(".env"), "{err}");
    }
}
