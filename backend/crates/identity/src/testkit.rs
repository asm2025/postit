//! A mock OIDC issuer and token minting for tests.

use std::sync::atomic::{AtomicU64, Ordering};

use base64::Engine;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use jsonwebtoken::jwk::{
    AlgorithmParameters, CommonParameters, EllipticCurve, EllipticCurveKeyParameters,
    EllipticCurveKeyType, Jwk, JwkSet, KeyAlgorithm, PublicKeyUse, RSAKeyParameters, RSAKeyType,
};
use jsonwebtoken::{Algorithm, EncodingKey, Header, encode};
use p256::ecdsa::SigningKey as EcSigningKey;
use p256::elliptic_curve::Generate;
use p256::elliptic_curve::pkcs8::EncodePrivateKey;
use p256::pkcs8::LineEnding as EcLineEnding;
use rsa::PrivateKey as RsaPrivateKey;
use rsa::pkcs1::EncodeRsaPrivateKey;
use rsa::pkcs8::LineEnding as RsaLineEnding;
use rsa::traits::PublicKeyParts;
use serde::Serialize;

/// Monotonic counter so each `Keys::generate()` call mints kids unique to that instance —
/// callers (e.g. key-rotation tests) build a combined `JwkSet` from multiple `Keys`
/// instances and rely on `kid` values not colliding across them.
static KID_COUNTER: AtomicU64 = AtomicU64::new(0);

/// Generates one RSA and one P-256 keypair and mints RS256/ES256 test tokens from them.
/// Test-only (`testkit` feature): no production code path constructs one.
pub struct Keys {
    rsa_encoding_key: EncodingKey,
    rsa_jwk: Jwk,
    ec_encoding_key: EncodingKey,
    ec_jwk: Jwk,
}

impl Keys {
    /// Generates a fresh RSA and EC key pair with unique key ids.
    #[must_use]
    pub fn generate() -> Self {
        let instance = KID_COUNTER.fetch_add(1, Ordering::Relaxed);
        let rsa_kid = format!("test-rsa-{instance}");
        let ec_kid = format!("test-ec-{instance}");

        let rsa_private = RsaPrivateKey::new(&mut rand::rng(), 2048)
            .unwrap_or_else(|err| unreachable!("generating rsa test key: {err}"));
        let rsa_pem = rsa_private
            .to_pkcs1_pem(RsaLineEnding::LF)
            .unwrap_or_else(|err| unreachable!("encoding rsa test key: {err}"));
        let rsa_encoding_key = EncodingKey::from_rsa_pem(rsa_pem.as_bytes())
            .unwrap_or_else(|err| unreachable!("loading rsa encoding key: {err}"));
        let rsa_jwk = Jwk {
            common: CommonParameters {
                public_key_use: Some(PublicKeyUse::Signature),
                key_algorithm: Some(KeyAlgorithm::RS256),
                key_id: Some(rsa_kid),
                ..CommonParameters::default()
            },
            algorithm: AlgorithmParameters::RSA(RSAKeyParameters {
                key_type: RSAKeyType::RSA,
                n: URL_SAFE_NO_PAD.encode(rsa_private.n().to_be_bytes_trimmed_vartime()),
                e: URL_SAFE_NO_PAD.encode(rsa_private.e().to_be_bytes_trimmed_vartime()),
            }),
        };

        let ec_signing = EcSigningKey::try_generate()
            .unwrap_or_else(|err| unreachable!("generating ec test key: {err}"));
        let ec_pem = ec_signing
            .to_pkcs8_pem(EcLineEnding::LF)
            .unwrap_or_else(|err| unreachable!("encoding ec test key: {err}"));
        let ec_encoding_key = EncodingKey::from_ec_pem(ec_pem.as_bytes())
            .unwrap_or_else(|err| unreachable!("loading ec encoding key: {err}"));
        let point = ec_signing.verifying_key().to_sec1_point(false);
        let ec_jwk = Jwk {
            common: CommonParameters {
                public_key_use: Some(PublicKeyUse::Signature),
                key_algorithm: Some(KeyAlgorithm::ES256),
                key_id: Some(ec_kid),
                ..CommonParameters::default()
            },
            algorithm: AlgorithmParameters::EllipticCurve(EllipticCurveKeyParameters {
                key_type: EllipticCurveKeyType::EC,
                curve: EllipticCurve::P256,
                x: URL_SAFE_NO_PAD.encode(
                    point
                        .x()
                        .unwrap_or_else(|| unreachable!("uncompressed point has x")),
                ),
                y: URL_SAFE_NO_PAD.encode(
                    point
                        .y()
                        .unwrap_or_else(|| unreachable!("uncompressed point has y")),
                ),
            }),
        };

        Self {
            rsa_encoding_key,
            rsa_jwk,
            ec_encoding_key,
            ec_jwk,
        }
    }

    /// Mints a JWT with `claims` signed under `algorithm`, using this issuer's matching
    /// key and setting its `kid` header to that key's JWKS entry.
    ///
    /// # Panics
    ///
    /// Panics if `algorithm` is neither `RS256` nor `ES256` — this test issuer mints only
    /// those two, matching plan 02's test-issuer requirement.
    #[must_use]
    pub fn mint<C: Serialize>(&self, claims: &C, algorithm: Algorithm) -> String {
        let (kid, encoding_key) = match algorithm {
            Algorithm::RS256 => (&self.rsa_jwk.common.key_id, &self.rsa_encoding_key),
            Algorithm::ES256 => (&self.ec_jwk.common.key_id, &self.ec_encoding_key),
            other => unreachable!("test issuer only mints RS256 and ES256, got {other:?}"),
        };
        let mut header = Header::new(algorithm);
        header.kid.clone_from(kid);
        encode(&header, claims, encoding_key)
            .unwrap_or_else(|err| unreachable!("signing test token: {err}"))
    }

    /// The public keys as a JWKS document.
    #[must_use]
    pub fn jwks(&self) -> JwkSet {
        JwkSet {
            keys: vec![self.rsa_jwk.clone(), self.ec_jwk.clone()],
        }
    }
}

use jsonwebtoken::Algorithm as JwtAlgorithm;
use url::Url;
use wiremock::matchers::{header, method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

/// A mock OIDC provider serving discovery, JWKS, and (once mounted) `userinfo` over real
/// HTTP through wiremock, so tests exercise `postit-identity`'s actual HTTP code path
/// (`discovery::HttpJwksSource` / `discovery::OidcDiscovery`) instead of stubbing it out.
pub struct TestIssuer {
    keys: Keys,
    server: MockServer,
}

impl TestIssuer {
    /// Starts a mock issuer serving discovery and the JWKS.
    pub async fn start() -> Self {
        Self::start_with(true).await
    }

    /// Like [`TestIssuer::start`], but the discovery document advertises no
    /// `userinfo_endpoint`.
    pub async fn start_without_userinfo() -> Self {
        Self::start_with(false).await
    }

    async fn start_with(advertise_userinfo: bool) -> Self {
        let server = postit_http::testkit::test_server().await;
        let keys = Keys::generate();
        let jwks = keys.jwks();

        let mut discovery_body = serde_json::json!({
            "issuer": server.uri(),
            "jwks_uri": format!("{}/jwks.json", server.uri()),
            "authorization_endpoint": format!("{}/authorize", server.uri()),
            "token_endpoint": format!("{}/token", server.uri()),
        });
        if advertise_userinfo {
            discovery_body["userinfo_endpoint"] = format!("{}/userinfo", server.uri()).into();
        }

        Mock::given(method("GET"))
            .and(path("/.well-known/openid-configuration"))
            .respond_with(ResponseTemplate::new(200).set_body_json(discovery_body))
            .mount(&server)
            .await;
        Mock::given(method("GET"))
            .and(path("/jwks.json"))
            .respond_with(ResponseTemplate::new(200).set_body_json(&jwks))
            .mount(&server)
            .await;

        Self { keys, server }
    }

    /// The issuer URL, which is the mock server's address.
    #[must_use]
    pub fn issuer_url(&self) -> Url {
        Url::parse(&self.server.uri())
            .unwrap_or_else(|err| unreachable!("wiremock uri is always a valid url: {err}"))
    }

    /// Signs `claims` as a JWT with a key of `algorithm`.
    #[must_use]
    pub fn mint<C: serde::Serialize>(&self, claims: &C, algorithm: JwtAlgorithm) -> String {
        self.keys.mint(claims, algorithm)
    }

    /// Simulates an `IdP` outage: every request from now on gets a 503. The server stays
    /// owned by this `TestIssuer`, so no other test can reuse it while this one runs.
    pub async fn fail_all(&self) {
        self.server.reset().await;
        Mock::given(method("GET"))
            .respond_with(ResponseTemplate::new(503))
            .mount(&self.server)
            .await;
    }

    /// Mounts a `GET /userinfo` response that returns `body` only when the request carries
    /// `Authorization: Bearer {bearer_token}`, so a test can verify the transform layer
    /// (Task 14) sends the same token it was given, not a different one.
    pub async fn mount_userinfo(&self, bearer_token: &str, body: serde_json::Value) {
        Mock::given(method("GET"))
            .and(path("/userinfo"))
            .and(header(
                "Authorization",
                format!("Bearer {bearer_token}").as_str(),
            ))
            .respond_with(ResponseTemplate::new(200).set_body_json(body))
            .mount(&self.server)
            .await;
    }

    /// Mounts a `GET /userinfo` answer of `response` for any bearer token, for simulating a
    /// degraded provider (error statuses, non-JSON bodies).
    pub async fn mount_userinfo_response(&self, response: ResponseTemplate) {
        Mock::given(method("GET"))
            .and(path("/userinfo"))
            .respond_with(response)
            .mount(&self.server)
            .await;
    }

    /// Mints an RS256 access token for audience `"postit"` (expires in 1 h) and verifies it
    /// against this issuer's own keys, returning `(bearer, claims)` ready for
    /// `ClaimsTransformer::transform`.
    #[must_use]
    pub fn token_and_claims(
        &self,
        sub: &str,
        email: Option<&str>,
        email_verified: Option<bool>,
        name: Option<&str>,
    ) -> (String, crate::verifier::VerifiedClaims) {
        let issuer = self
            .issuer_url()
            .to_string()
            .trim_end_matches('/')
            .to_string();
        let mut claims = serde_json::json!({
            "sub": sub,
            "iss": issuer,
            "aud": "postit",
            "exp": chrono::Utc::now().timestamp() + 3600,
        });
        if let Some(email) = email {
            claims["email"] = email.into();
        }
        if let Some(verified) = email_verified {
            claims["email_verified"] = verified.into();
        }
        if let Some(name) = name {
            claims["name"] = name.into();
        }
        let bearer = self.mint(&claims, JwtAlgorithm::RS256);
        let token_verifier = crate::verifier::Verifier::new(
            issuer,
            vec!["postit".to_string()],
            vec![JwtAlgorithm::RS256, JwtAlgorithm::ES256],
            std::time::Duration::from_secs(0),
        );
        let verified_claims = token_verifier
            .verify(&bearer, &self.keys.jwks())
            .unwrap_or_else(|err| unreachable!("test token must verify: {err}"));
        (bearer, verified_claims)
    }
}

/// Builds a [`ClaimsTransformer`](crate::claims::ClaimsTransformer) wired against `issuer`
/// for tests, with a 1 h coalesced-approval-email interval.
#[must_use]
pub fn claims_transformer(
    pool: sqlx::PgPool,
    issuer: &TestIssuer,
    userinfo_mode: postit_config::UserinfoMode,
    bootstrap: postit_config::BootstrapSettings,
) -> crate::claims::ClaimsTransformer<crate::discovery::HttpJwksSource> {
    use std::sync::Arc;
    use std::time::Duration;

    let client = postit_http::build_client(&postit_config::HttpSettings {
        connect_timeout: Duration::from_secs(5),
        request_timeout: Duration::from_secs(5),
        user_agent: "postit-identity-test/0".into(),
        extra_ca_files: Vec::new(),
    })
    .unwrap_or_else(|err| unreachable!("building test http client: {err}"));
    let source = crate::discovery::HttpJwksSource::new(client.clone(), issuer.issuer_url());
    let discovery = Arc::new(crate::discovery::OidcDiscovery::new(
        source,
        Duration::from_secs(3600),
    ));
    let ids: Arc<dyn postit_core::IdGenerator> = Arc::new(postit_core::SystemIdGenerator);
    let clock: Arc<dyn postit_core::Clock> = Arc::new(postit_core::SystemClock);
    let outbox = postit_mail::MailOutbox::new(postit_jobs::JobQueue::new(
        pool.clone(),
        Arc::clone(&ids),
        Arc::clone(&clock),
    ));
    let notifier = postit_notify::Notifier::for_tests(pool.clone());
    crate::claims::ClaimsTransformer::new(
        pool,
        ids,
        clock,
        client,
        discovery,
        crate::claims::ClaimsOutputs { outbox, notifier },
        crate::claims::ClaimsConfig {
            claim_names: postit_config::OidcClaimNames {
                email: "email".into(),
                email_verified: "email_verified".into(),
                name: "name".into(),
                preferred_username: "preferred_username".into(),
                client_id: "client_id".into(),
            },
            userinfo_mode,
            bootstrap,
            approval_email_interval: Duration::from_secs(3600),
            limits: postit_data::limits::UserLimitDefaults::default(),
        },
    )
}

/// An [`Authenticator`](crate::auth::Authenticator) wired against `issuer` for tests:
/// audience `"postit"`, RS256 and ES256, zero leeway, a 60 s principal cache, no userinfo.
#[must_use]
pub fn authenticator(
    pool: sqlx::PgPool,
    issuer: &TestIssuer,
    bootstrap: postit_config::BootstrapSettings,
) -> crate::auth::Authenticator<crate::discovery::HttpJwksSource> {
    authenticator_with_cache(
        pool,
        issuer,
        bootstrap,
        crate::cache::PrincipalCache::new(std::time::Duration::from_secs(60)),
    )
}

/// Like [`authenticator`], with a caller-supplied principal cache.
#[must_use]
pub fn authenticator_with_cache(
    pool: sqlx::PgPool,
    issuer: &TestIssuer,
    bootstrap: postit_config::BootstrapSettings,
    cache: crate::cache::PrincipalCache,
) -> crate::auth::Authenticator<crate::discovery::HttpJwksSource> {
    authenticator_with(
        pool,
        issuer,
        bootstrap,
        cache,
        postit_config::UserinfoMode::Never,
    )
}

/// Like [`authenticator_with_cache`], with the `userinfo` mode chosen by the caller.
#[must_use]
pub fn authenticator_with(
    pool: sqlx::PgPool,
    issuer: &TestIssuer,
    bootstrap: postit_config::BootstrapSettings,
    cache: crate::cache::PrincipalCache,
    userinfo_mode: postit_config::UserinfoMode,
) -> crate::auth::Authenticator<crate::discovery::HttpJwksSource> {
    let transformer = claims_transformer(pool.clone(), issuer, userinfo_mode, bootstrap);
    let issuer_str = issuer
        .issuer_url()
        .to_string()
        .trim_end_matches('/')
        .to_string();
    crate::auth::Authenticator::new(crate::auth::AuthenticatorParts {
        verifier: crate::verifier::Verifier::new(
            issuer_str,
            vec!["postit".to_string()],
            vec![JwtAlgorithm::RS256, JwtAlgorithm::ES256],
            std::time::Duration::from_secs(0),
        ),
        discovery: transformer.discovery(),
        cache,
        transformer,
        pool,
    })
}
