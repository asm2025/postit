//! Downcasting the opaque HTTP handles an agent receives into concrete clients.

use postit_core::{AgentError, HttpHandles, Message, Violation};
use postit_http::{PublicClient, StandardClient};

fn wrong_handle() -> AgentError {
    AgentError::Validation(vec![Violation::agent_rule(Message::new_static(
        "agent_kit.wrong_http_handle",
        "The agent was given the wrong kind of HTTP client.",
    ))])
}

/// The client for the platform's own API hosts.
///
/// # Errors
///
/// A permanent [`AgentError::Validation`] when the default handle is not a standard client, which
/// is a wiring mistake in the composition root.
pub fn standard(handles: &HttpHandles) -> Result<&reqwest::Client, AgentError> {
    handles
        .default
        .as_any()
        .downcast_ref::<StandardClient>()
        .map(|client| &client.0)
        .ok_or_else(wrong_handle)
}

/// The client for hosts the user supplied; it enforces the outbound address policy.
///
/// # Errors
///
/// A permanent [`AgentError::Validation`] when the user-hosts handle is not a public client.
pub fn public(handles: &HttpHandles) -> Result<&PublicClient, AgentError> {
    handles
        .user_hosts
        .as_any()
        .downcast_ref::<PublicClient>()
        .ok_or_else(wrong_handle)
}

/// The client for pages a post links to; it is a page-handle public client built for link
/// cards (strict address policy and the page URL rules in production).
///
/// # Errors
///
/// A permanent [`AgentError::Validation`] when the web-pages handle is not a page-handle
/// public client.
pub fn web_pages(handles: &HttpHandles) -> Result<&PublicClient, AgentError> {
    let client = handles
        .web_pages
        .as_any()
        .downcast_ref::<PublicClient>()
        .ok_or_else(wrong_handle)?;
    if !client.is_web_pages() {
        return Err(wrong_handle());
    }
    Ok(client)
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::expect_used)]
mod tests {
    use std::time::Duration;

    use postit_config::HttpSettings;
    use postit_core::RetryClass;
    use postit_http::{
        AddressPolicy, agent_handles, build_client, build_public_client, build_web_pages_client,
    };

    use super::*;

    fn parts() -> (reqwest::Client, PublicClient, PublicClient) {
        let settings = HttpSettings {
            connect_timeout: Duration::from_secs(1),
            request_timeout: Duration::from_secs(1),
            user_agent: "agent-kit-test/0".to_owned(),
            extra_ca_files: Vec::new(),
        };
        (
            build_client(&settings).expect("standard client"),
            build_public_client(&settings, AddressPolicy::strict()).expect("public client"),
            build_web_pages_client(&settings).expect("web-pages client"),
        )
    }

    #[test]
    fn downcasts_each_handle() {
        let (standard_client, public_client, web_pages_client) = parts();
        let handles = agent_handles(standard_client, public_client, web_pages_client);
        assert!(standard(&handles).is_ok());
        assert!(public(&handles).is_ok());
        assert!(web_pages(&handles).is_ok());
    }

    #[test]
    fn wrong_handle_is_permanent() {
        let (standard_client, public_client, web_pages_client) = parts();
        let right = agent_handles(standard_client, public_client, web_pages_client);
        let swapped = HttpHandles {
            default: right.user_hosts.clone(),
            user_hosts: right.default.clone(),
            web_pages: right.default.clone(),
        };
        let err = standard(&swapped).unwrap_err();
        assert_eq!(err.retry_class(), RetryClass::Permanent);
        assert!(public(&swapped).is_err());
        assert!(web_pages(&swapped).is_err());
    }

    #[test]
    fn a_plain_public_client_is_refused_as_the_web_pages_handle() {
        let (standard_client, public_client, _web_pages_client) = parts();
        let handles = agent_handles(standard_client, public_client.clone(), public_client);
        assert!(public(&handles).is_ok());
        let err = web_pages(&handles).unwrap_err();
        assert_eq!(err.retry_class(), RetryClass::Permanent);
    }
}
