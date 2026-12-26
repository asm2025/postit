//! Every agent error carrying planted platform words, for redaction tests.

use postit_core::{AgentError, Capability, Message, Violation, ViolationCode};

/// The marker planted in every field that can hold the platform's words.
pub const PLANTED: &str = "PLANTED-7f3a";

/// Every agent error with [`PLANTED`] in each field that can hold the platform's words.
#[must_use]
pub fn planted_errors() -> Vec<AgentError> {
    let reason = || Some(Message::new_static("fake.reason", "A fixed reason."));
    vec![
        AgentError::Authentication {
            message: PLANTED.to_owned(),
            reason: None,
        },
        AgentError::Authentication {
            message: PLANTED.to_owned(),
            reason: reason(),
        },
        AgentError::AccountUnreachable {
            message: PLANTED.to_owned(),
            reason: None,
        },
        AgentError::AccountUnreachable {
            message: PLANTED.to_owned(),
            reason: reason(),
        },
        AgentError::Authorization {
            missing_scopes: vec!["read".to_owned()],
        },
        AgentError::InvalidCredentials {
            field: Some("token".to_owned()),
            reason: None,
        },
        AgentError::InvalidCredentials {
            field: Some("token".to_owned()),
            reason: reason(),
        },
        AgentError::Validation(vec![Violation::new(ViolationCode::TextRequired)]),
        AgentError::RateLimited { retry_after: None },
        AgentError::Quota {
            bucket: "posts".to_owned(),
            resets_at: None,
        },
        AgentError::Transport {
            message: PLANTED.to_owned(),
        },
        AgentError::Unsupported {
            capability: Capability::Commenter,
        },
        AgentError::Remote {
            status: Some(400),
            code: Some(PLANTED.to_owned()),
            message: PLANTED.to_owned(),
        },
        AgentError::OutcomeUnknown {
            message: PLANTED.to_owned(),
        },
        AgentError::Canceled,
    ]
}
