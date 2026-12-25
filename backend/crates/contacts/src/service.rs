//! The contact service.

use std::sync::Arc;

use chrono::{DateTime, Utc};
use emixdb::dto::{Pagination, ResultSet};
use lettre::Address;
use postit_config::ContactsSettings;
use postit_core::{
    AuditEventId, Clock, ContactId, ContactListId, IdGenerator, MERGE_VALUE_MAX_CHARS,
    SuppressionId, merge_value_text,
};
use postit_data::audit::{AuditEvent, AuditEventKind, AuditLog};
use postit_data::contacts::{
    Contact, ContactChanges, ContactFilter, ContactList, ContactListRepo, ContactRepo,
    ContactStatus, ContactUpsert, NewContact, Suppression, SuppressionRepo,
};
use postit_data::email_hash::{email_hash, normalize_email};
use postit_data::limits::UserLimitsRepo;
use postit_data::{Capability, DataError, OwnerScope};
use postit_jobs::JobQueue;
use secrecy::{ExposeSecret as _, SecretSlice};
use serde_json::{Map, Value};
use sqlx::{PgConnection, PgPool};

use crate::ContactError;

/// The longest address RFC 5321 allows.
const MAX_ADDRESS_LEN: usize = 254;

/// Parses an email address and returns it normalized (trimmed, lowercase), or `None` when
/// it is not a plain `local@domain` address.
#[must_use]
pub fn parse_address(raw: &str) -> Option<String> {
    let normalized = normalize_email(raw);
    if normalized.is_empty() || normalized.len() > MAX_ADDRESS_LEN {
        return None;
    }
    normalized.parse::<Address>().ok()?;
    Some(normalized)
}

/// The longest search text a contact search accepts, in characters.
pub const SEARCH_MAX_CHARS: usize = 100;

/// Whether `text` holds a NUL character. Postgres stores none in `text` or `jsonb`, and the
/// error it raises can quote the value, so such text is refused before it reaches a query.
pub(crate) fn has_nul(text: &str) -> bool {
    text.contains('\0')
}

/// Whether a key or a string anywhere inside `value` holds a NUL character.
fn value_has_nul(value: &Value) -> bool {
    match value {
        Value::String(text) => has_nul(text),
        Value::Array(items) => items.iter().any(value_has_nul),
        Value::Object(map) => map_has_nul(map),
        Value::Null | Value::Bool(_) | Value::Number(_) => false,
    }
}

/// Whether a key or a string anywhere inside `map` holds a NUL character.
fn map_has_nul(map: &Map<String, Value>) -> bool {
    map.iter()
        .any(|(key, value)| has_nul(key) || value_has_nul(value))
}

/// [`ContactError::InvalidText`] for `field` when one of `texts` holds a NUL character.
pub(crate) fn refuse_nul<'a>(
    field: &'static str,
    texts: impl IntoIterator<Item = &'a str>,
) -> Result<(), ContactError> {
    if texts.into_iter().any(has_nul) {
        Err(ContactError::InvalidText { field })
    } else {
        Ok(())
    }
}

/// Whether `text` is longer than [`MERGE_VALUE_MAX_CHARS`] characters, the most a merge tag
/// may fill: a contact's names and custom fields are what a campaign fills its tags with.
pub(crate) fn too_long(text: &str) -> bool {
    text.chars().nth(MERGE_VALUE_MAX_CHARS).is_some()
}

/// [`ContactError::TooLong`] for `field` when `text` is [`too_long`].
fn refuse_long(field: &'static str, text: Option<&str>) -> Result<(), ContactError> {
    if text.is_some_and(too_long) {
        Err(ContactError::TooLong { field })
    } else {
        Ok(())
    }
}

/// [`ContactError::TooLong`] (`fields`) when one of a contact's custom field `values` is
/// [`too_long`] as the text a merge tag fills it with ([`merge_value_text`]).
fn refuse_long_fields<'a>(values: impl IntoIterator<Item = &'a Value>) -> Result<(), ContactError> {
    let long = values
        .into_iter()
        .filter_map(merge_value_text)
        .any(|text| too_long(&text));
    if long {
        Err(ContactError::TooLong { field: "fields" })
    } else {
        Ok(())
    }
}

/// A list name, trimmed, or [`ContactError::InvalidName`] when it is blank or holds a NUL.
fn list_name(name: &str) -> Result<&str, ContactError> {
    let name = name.trim();
    if name.is_empty() || has_nul(name) {
        return Err(ContactError::InvalidName);
    }
    Ok(name)
}

/// What [`ContactService`] needs.
pub struct ContactsDeps {
    /// The database.
    pub pool: PgPool,
    /// Time source.
    pub clock: Arc<dyn Clock>,
    /// ID source.
    pub ids: Arc<dyn IdGenerator>,
    /// Where the import job is queued.
    pub queue: JobQueue,
    /// The HMAC key behind address hashes (`email.hash_key`).
    pub hash_key: SecretSlice<u8>,
    /// Import and export limits.
    pub settings: ContactsSettings,
}

/// A contact to add.
#[derive(Debug, Clone)]
pub struct NewContactInput {
    /// The address; parsed and normalized by the service.
    pub email: String,
    /// Given name.
    pub first_name: Option<String>,
    /// Family name.
    pub last_name: Option<String>,
    /// Custom merge fields, always an object. When the address is already in the book these
    /// merge into the contact's fields: a key given here replaces the old value, other keys
    /// stay.
    pub fields: Option<Map<String, Value>>,
    /// Tags.
    pub tags: Option<Vec<String>>,
    /// Language of the contact.
    pub locale: Option<String>,
    /// Where the contact's consent came from. Required.
    pub consent_source: String,
    /// When consent was given; defaults to now.
    pub consent_at: Option<DateTime<Utc>>,
}

/// A status the owner may set by hand.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SettableStatus {
    /// May be emailed.
    Subscribed,
    /// Opted out.
    Unsubscribed,
}

/// Changes to a contact. The address cannot change. A double option sets (`Some(Some)`),
/// clears (`Some(None)`), or keeps (`None`) the value.
#[derive(Debug, Clone, Default)]
pub struct ContactPatch {
    /// Given name.
    pub first_name: Option<Option<String>>,
    /// Family name.
    pub last_name: Option<Option<String>>,
    /// Custom merge fields.
    pub fields: Option<Value>,
    /// Tags.
    pub tags: Option<Vec<String>>,
    /// Language.
    pub locale: Option<Option<String>>,
    /// Where consent came from.
    pub consent_source: Option<String>,
    /// When consent was given.
    pub consent_at: Option<DateTime<Utc>>,
    /// Subscribe or unsubscribe.
    pub status: Option<SettableStatus>,
}

/// Contacts, lists, and the suppression list.
pub struct ContactService {
    pub(crate) pool: PgPool,
    pub(crate) clock: Arc<dyn Clock>,
    pub(crate) ids: Arc<dyn IdGenerator>,
    pub(crate) queue: JobQueue,
    pub(crate) hash_key: SecretSlice<u8>,
    pub(crate) settings: ContactsSettings,
}

pub(crate) fn require(scope: &OwnerScope, capability: Capability) -> Result<(), ContactError> {
    scope
        .require(capability)
        .map_err(|_| ContactError::Forbidden(capability))
}

/// An audit event by `scope`'s actor in its owner's workspace, with `details`. A key ending in
/// `_user_id` is refused by the builder, which answers [`ContactError::Data`].
pub(crate) fn audit_event(
    kind: AuditEventKind,
    scope: &OwnerScope,
    details: impl IntoIterator<Item = (&'static str, Value)>,
) -> Result<AuditEvent, ContactError> {
    let event = AuditEvent::new(kind).actor(scope.actor).owner(scope.owner);
    details
        .into_iter()
        .try_fold(event, |event, (key, value)| event.detail(key, value))
        .map_err(|_| ContactError::Data(DataError::Conflict("audit_detail".to_string())))
}

impl ContactService {
    /// Builds the service.
    #[must_use]
    pub fn new(deps: ContactsDeps) -> Self {
        Self {
            pool: deps.pool,
            clock: deps.clock,
            ids: deps.ids,
            queue: deps.queue,
            hash_key: deps.hash_key,
            settings: deps.settings,
        }
    }

    /// Adds a contact, or updates the one with the same address. An update keeps what the input
    /// leaves out, and custom `fields` merge into the existing ones (a key given replaces the
    /// old value, other keys stay). A new contact is refused when it would pass the owner's
    /// contacts cap (0 means no cap); an address already in the book is never refused by the cap.
    ///
    /// # Errors
    ///
    /// [`ContactError::InvalidEmail`], [`ContactError::ConsentRequired`],
    /// [`ContactError::InvalidText`] for a NUL character in any text value,
    /// [`ContactError::TooLong`] for a name or custom field over [`MERGE_VALUE_MAX_CHARS`]
    /// characters, [`ContactError::Limit`], [`ContactError::Forbidden`], or
    /// [`ContactError::Data`].
    pub async fn create(
        &self,
        scope: &OwnerScope,
        input: NewContactInput,
    ) -> Result<Contact, ContactError> {
        require(scope, Capability::Edit)?;
        let email = parse_address(&input.email).ok_or(ContactError::InvalidEmail)?;
        let consent_source = input.consent_source.trim();
        if consent_source.is_empty() {
            return Err(ContactError::ConsentRequired);
        }
        refuse_nul("first_name", input.first_name.as_deref())?;
        refuse_nul("last_name", input.last_name.as_deref())?;
        refuse_nul("locale", input.locale.as_deref())?;
        refuse_nul("consent_source", [consent_source])?;
        refuse_nul("tags", input.tags.iter().flatten().map(String::as_str))?;
        if input.fields.as_ref().is_some_and(map_has_nul) {
            return Err(ContactError::InvalidText { field: "fields" });
        }
        refuse_long("first_name", input.first_name.as_deref())?;
        refuse_long("last_name", input.last_name.as_deref())?;
        refuse_long_fields(input.fields.iter().flat_map(Map::values))?;
        let consent_at = input.consent_at.unwrap_or_else(|| self.clock.now());
        let hash = email_hash(self.hash_key.expose_secret(), &email);

        let mut tx = self.pool.begin().await?;
        ContactRepo::lock_owner(&mut tx, scope.owner).await?;
        if !ContactRepo::exists(&mut tx, scope.owner, hash).await? {
            let cap = UserLimitsRepo::get(&mut tx, scope.owner)
                .await?
                .contacts_cap;
            if cap > 0 && ContactRepo::count(&mut tx, scope.owner).await? >= i64::from(cap) {
                return Err(ContactError::Limit { cap });
            }
        }
        let upsert = ContactRepo::upsert(
            &mut tx,
            scope,
            self.hash_key.expose_secret(),
            NewContact {
                id: ContactId::from_uuid(self.ids.generate()),
                email,
                first_name: input.first_name,
                last_name: input.last_name,
                fields: input.fields,
                tags: input.tags,
                locale: input.locale,
                consent_source: Some(consent_source.to_string()),
                consent_at: Some(consent_at),
            },
        )
        .await?;
        tx.commit().await?;
        Ok(match upsert {
            ContactUpsert::Created(contact) | ContactUpsert::Updated(contact) => contact,
        })
    }

    /// Changes a contact. The address stays; `status` may only move between subscribed and
    /// unsubscribed.
    ///
    /// # Errors
    ///
    /// [`ContactError::NotFound`], [`ContactError::ConsentRequired`] for a blank consent
    /// source, [`ContactError::InvalidText`] for a NUL character in any text value,
    /// [`ContactError::TooLong`] for a name or custom field over [`MERGE_VALUE_MAX_CHARS`]
    /// characters, [`ContactError::Suppressed`] when subscribing a bounced or complained address,
    /// [`ContactError::StatusNotSettable`] when unsubscribing one,
    /// [`ContactError::Forbidden`], or [`ContactError::Data`].
    pub async fn update(
        &self,
        scope: &OwnerScope,
        id: ContactId,
        patch: ContactPatch,
    ) -> Result<Contact, ContactError> {
        require(scope, Capability::Edit)?;
        let consent_source = match patch.consent_source {
            Some(source) if source.trim().is_empty() => {
                return Err(ContactError::ConsentRequired);
            }
            Some(source) => Some(source.trim().to_string()),
            None => None,
        };
        refuse_nul(
            "first_name",
            patch.first_name.iter().flatten().map(String::as_str),
        )?;
        refuse_nul(
            "last_name",
            patch.last_name.iter().flatten().map(String::as_str),
        )?;
        refuse_nul("locale", patch.locale.iter().flatten().map(String::as_str))?;
        refuse_nul("consent_source", consent_source.as_deref())?;
        refuse_nul("tags", patch.tags.iter().flatten().map(String::as_str))?;
        if patch.fields.as_ref().is_some_and(value_has_nul) {
            return Err(ContactError::InvalidText { field: "fields" });
        }
        refuse_long(
            "first_name",
            patch.first_name.as_ref().and_then(Option::as_deref),
        )?;
        refuse_long(
            "last_name",
            patch.last_name.as_ref().and_then(Option::as_deref),
        )?;
        // A `fields` value that is not an object is the repository's to refuse.
        refuse_long_fields(
            patch
                .fields
                .as_ref()
                .and_then(Value::as_object)
                .into_iter()
                .flat_map(Map::values),
        )?;
        let changes = ContactChanges {
            first_name: patch.first_name,
            last_name: patch.last_name,
            fields: patch.fields,
            tags: patch.tags,
            locale: patch.locale,
            consent_source,
            consent_at: patch.consent_at,
        };
        let mut tx = self.pool.begin().await?;
        let mut contact = ContactRepo::update(&mut tx, scope, id, changes).await?;
        if let Some(status) = patch.status {
            let status = match status {
                SettableStatus::Subscribed => ContactStatus::Subscribed,
                SettableStatus::Unsubscribed => ContactStatus::Unsubscribed,
            };
            contact = ContactRepo::set_status(&mut tx, scope, id, status).await?;
        }
        tx.commit().await?;
        Ok(contact)
    }

    /// One contact.
    ///
    /// # Errors
    ///
    /// [`ContactError::NotFound`] when the owner has no such contact.
    pub async fn get(&self, scope: &OwnerScope, id: ContactId) -> Result<Contact, ContactError> {
        require(scope, Capability::View)?;
        let mut conn = self.pool.acquire().await?;
        Ok(ContactRepo::get(&mut conn, scope, id).await?)
    }

    /// The owner's contacts, narrowed by `filter`.
    ///
    /// # Errors
    ///
    /// [`ContactError::InvalidText`] (`tag` or `q`) for a value holding a NUL character,
    /// [`ContactError::SearchTooLong`] for a `q` over [`SEARCH_MAX_CHARS`] characters, and
    /// [`ContactError::Data`] on a database failure. `q` is trimmed; blank is no search.
    pub async fn list(
        &self,
        scope: &OwnerScope,
        pagination: Pagination,
        mut filter: ContactFilter,
    ) -> Result<ResultSet<Contact>, ContactError> {
        require(scope, Capability::View)?;
        refuse_nul("tag", filter.tag.as_deref())?;
        filter.q = filter
            .q
            .map(|q| q.trim().to_owned())
            .filter(|q| !q.is_empty());
        if let Some(q) = filter.q.as_deref() {
            refuse_nul("q", [q])?;
            if q.chars().count() > SEARCH_MAX_CHARS {
                return Err(ContactError::SearchTooLong);
            }
        }
        let mut conn = self.pool.acquire().await?;
        Ok(ContactRepo::list(&mut conn, scope, pagination, filter).await?)
    }

    /// Deletes a contact. Its suppression, if any, stays.
    ///
    /// # Errors
    ///
    /// [`ContactError::NotFound`] when the owner has no such contact.
    pub async fn delete(&self, scope: &OwnerScope, id: ContactId) -> Result<(), ContactError> {
        require(scope, Capability::Edit)?;
        let mut conn = self.pool.acquire().await?;
        Ok(ContactRepo::delete(&mut conn, scope, id).await?)
    }

    /// Creates an empty list.
    ///
    /// # Errors
    ///
    /// [`ContactError::InvalidName`] for a blank name or one holding a NUL character.
    pub async fn create_list(
        &self,
        scope: &OwnerScope,
        name: &str,
    ) -> Result<ContactList, ContactError> {
        require(scope, Capability::Edit)?;
        let name = list_name(name)?;
        let mut conn = self.pool.acquire().await?;
        let id = ContactListId::from_uuid(self.ids.generate());
        Ok(ContactListRepo::create(&mut conn, scope, id, name).await?)
    }

    /// Renames a list.
    ///
    /// # Errors
    ///
    /// [`ContactError::InvalidName`] for a blank name or one holding a NUL character,
    /// [`ContactError::NotFound`] for an unknown list.
    pub async fn rename_list(
        &self,
        scope: &OwnerScope,
        id: ContactListId,
        name: &str,
    ) -> Result<ContactList, ContactError> {
        require(scope, Capability::Edit)?;
        let name = list_name(name)?;
        let mut conn = self.pool.acquire().await?;
        Ok(ContactListRepo::rename(&mut conn, scope, id, name).await?)
    }

    /// Deletes a list and records `contact_list_deleted` with the list ID and member count.
    /// Its contacts stay.
    ///
    /// # Errors
    ///
    /// [`ContactError::NotFound`] for an unknown list.
    pub async fn delete_list(
        &self,
        scope: &OwnerScope,
        id: ContactListId,
    ) -> Result<(), ContactError> {
        require(scope, Capability::Edit)?;
        let mut tx = self.pool.begin().await?;
        let list = ContactListRepo::get(&mut tx, scope, id).await?;
        ContactListRepo::delete(&mut tx, scope, id).await?;
        let event = audit_event(
            AuditEventKind::ContactListDeleted,
            scope,
            [
                ("list_id", Value::from(id.to_string())),
                ("members", Value::from(list.members)),
            ],
        )?;
        self.record(&mut tx, event).await?;
        tx.commit().await?;
        Ok(())
    }

    /// The owner's lists.
    ///
    /// # Errors
    ///
    /// [`ContactError::Data`] on a database failure.
    pub async fn lists(
        &self,
        scope: &OwnerScope,
        pagination: Pagination,
    ) -> Result<ResultSet<ContactList>, ContactError> {
        require(scope, Capability::View)?;
        let mut conn = self.pool.acquire().await?;
        Ok(ContactListRepo::list(&mut conn, scope, pagination).await?)
    }

    /// The lists one contact is in, by name.
    ///
    /// # Errors
    ///
    /// [`ContactError::NotFound`] when the owner has no such contact.
    pub async fn lists_of(
        &self,
        scope: &OwnerScope,
        contact: ContactId,
    ) -> Result<Vec<ContactList>, ContactError> {
        require(scope, Capability::View)?;
        let mut conn = self.pool.acquire().await?;
        Ok(ContactListRepo::for_contact(&mut conn, scope, contact).await?)
    }

    /// Adds contacts to a list; those already in it are skipped.
    ///
    /// # Errors
    ///
    /// [`ContactError::NotFound`] when the list or a contact is not the owner's.
    pub async fn add_member(
        &self,
        scope: &OwnerScope,
        list: ContactListId,
        contacts: &[ContactId],
    ) -> Result<(), ContactError> {
        require(scope, Capability::Edit)?;
        let mut conn = self.pool.acquire().await?;
        Ok(ContactListRepo::add_members(&mut conn, scope, list, contacts).await?)
    }

    /// Removes contacts from a list.
    ///
    /// # Errors
    ///
    /// [`ContactError::NotFound`] for an unknown list.
    pub async fn remove_member(
        &self,
        scope: &OwnerScope,
        list: ContactListId,
        contacts: &[ContactId],
    ) -> Result<(), ContactError> {
        require(scope, Capability::Edit)?;
        let mut conn = self.pool.acquire().await?;
        Ok(ContactListRepo::remove_members(&mut conn, scope, list, contacts).await?)
    }

    /// The owner's suppression list.
    ///
    /// # Errors
    ///
    /// [`ContactError::Data`] on a database failure.
    pub async fn suppressions(
        &self,
        scope: &OwnerScope,
        pagination: Pagination,
    ) -> Result<ResultSet<Suppression>, ContactError> {
        require(scope, Capability::View)?;
        let mut conn = self.pool.acquire().await?;
        Ok(SuppressionRepo::list(&mut conn, scope, pagination).await?)
    }

    /// Removes a bounce from the suppression list and records `suppression_removed` with the
    /// entry ID. Owner only.
    ///
    /// # Errors
    ///
    /// [`ContactError::NotRemovable`] unless the entry is a bounce,
    /// [`ContactError::NotFound`], [`ContactError::Forbidden`] for a delegate.
    pub async fn remove_suppression(
        &self,
        scope: &OwnerScope,
        id: SuppressionId,
    ) -> Result<(), ContactError> {
        require(scope, Capability::OwnerOnly)?;
        let mut tx = self.pool.begin().await?;
        SuppressionRepo::remove(&mut tx, scope, id).await?;
        let event = audit_event(
            AuditEventKind::SuppressionRemoved,
            scope,
            [("suppression_id", Value::from(id.to_string()))],
        )?;
        self.record(&mut tx, event).await?;
        tx.commit().await?;
        Ok(())
    }

    pub(crate) async fn record(
        &self,
        conn: &mut PgConnection,
        event: AuditEvent,
    ) -> Result<(), ContactError> {
        let id = AuditEventId::from_uuid(self.ids.generate());
        AuditLog::record(conn, id, event).await?;
        Ok(())
    }
}
