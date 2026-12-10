//! The reason codes of a contact import's rejected rows.

use serde::{Deserialize, Serialize};

/// Why an import did not turn a file row into a contact. A stable code, never an address;
/// clients keep one message per code.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[cfg_attr(feature = "openapi", derive(utoipa::ToSchema))]
#[serde(rename_all = "snake_case")]
pub enum ContactImportRejectionCode {
    /// The row could not be read (wrong column count, a NUL character).
    RowMalformed,
    /// The email address is not valid.
    EmailInvalid,
    /// The consent column is empty.
    ConsentMissing,
    /// The consent date is not a valid date.
    ConsentAtInvalid,
    /// An earlier row of the file has the same address.
    DuplicateInFile,
    /// Adding the contact would pass the owner's contact limit.
    ContactLimitExceeded,
    /// A name or custom field is longer than
    /// [`MERGE_VALUE_MAX_CHARS`](crate::MERGE_VALUE_MAX_CHARS) characters.
    FieldTooLong,
}

impl ContactImportRejectionCode {
    /// Every code, in declaration order.
    pub const ALL: [Self; 7] = [
        Self::RowMalformed,
        Self::EmailInvalid,
        Self::ConsentMissing,
        Self::ConsentAtInvalid,
        Self::DuplicateInFile,
        Self::ContactLimitExceeded,
        Self::FieldTooLong,
    ];

    /// The wire value, as stored in a report.
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::RowMalformed => "row_malformed",
            Self::EmailInvalid => "email_invalid",
            Self::ConsentMissing => "consent_missing",
            Self::ConsentAtInvalid => "consent_at_invalid",
            Self::DuplicateInFile => "duplicate_in_file",
            Self::ContactLimitExceeded => "contact_limit_exceeded",
            Self::FieldTooLong => "field_too_long",
        }
    }
}
