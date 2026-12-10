//! The server's panic hook logs where a panic happened, never its message, which may hold
//! request data. Its own test binary: the hook is process-wide.
#![allow(clippy::unwrap_used, clippy::panic)]

use postit_http::testkit::leak::LogCapture;

#[test]
fn a_panic_is_logged_without_its_message() {
    postit_server::telemetry::install_panic_hook();
    let (logs, _guard) = LogCapture::install();
    let caught = std::panic::catch_unwind(|| panic!("card 4111-1111 for ada@example.com"));
    assert!(caught.is_err());
    let text = logs.text();
    assert!(text.contains("panicked"), "{text}");
    assert!(
        text.contains("panic_hook.rs"),
        "the location is kept: {text}"
    );
    assert!(text.contains("thread"), "{text}");
    assert!(!text.contains("4111"), "{text}");
    assert!(!text.contains("ada@example.com"), "{text}");
}
