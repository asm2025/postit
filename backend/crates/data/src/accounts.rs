//! Credential grants, connected accounts, and their tokens.
//!
//! Every method takes the connection first and the caller's [`OwnerScope`] second. Reads need
//! [`Capability::View`] and writes need [`Capability::OwnerOnly`], so a delegate never
//! connects, disconnects, or re-authorizes an account. Account reads also apply the scope's
//! account limit.

use chrono::{DateTime, Utc};
use emixdb::dto::{Pagination, ResultSet};
use postit_core::{
    AccountId, AccountLabel, DelegationId, FormatSpec, GrantId, PlatformId, RecurrenceId,
    ReminderStage, UserId,
};
use postit_vault::{SealContext, Sealed};
use serde_json::Value;
use sqlx::{Connection, PgConnection};
use uuid::Uuid;

use crate::advisory_lock::{GRANT_LOCK_NAMESPACE, key_of, xact_lock_pair};
use crate::constraint::translate;
use crate::error::DataError;
use crate::paging;
use crate::text::{corrupt, parse, text_enum};
use crate::{Capability, OwnerScope};

fn platform(value: &str) -> Result<PlatformId, DataError> {
    PlatformId::new(value).map_err(corrupt)
}

text_enum! {
    /// How a grant was obtained.
    GrantKind {
        /// An OAuth authorization.
        Oauth => "oauth",
        /// Credentials the user typed in, such as a bot token or app password.
        Credentials => "credentials",
    }
}

text_enum! {
    /// Whether a grant can still be used.
    GrantStatus {
        /// Usable.
        Active => "active",
        /// The platform refused it; the owner must reconnect.
        NeedsReconnect => "needs_reconnect",
        /// The owner or the platform revoked it.
        Revoked => "revoked",
    }
}

text_enum! {
    /// Whether a connected account can be used.
    AccountStatus {
        /// Usable.
        Active => "active",
        /// Its grant needs the owner to reconnect.
        NeedsReconnect => "needs_reconnect",
        /// Its grant was revoked.
        Revoked => "revoked",
        /// The owner disconnected it; the row stays for history.
        Disconnected => "disconnected",
    }
}

impl From<GrantStatus> for AccountStatus {
    fn from(status: GrantStatus) -> Self {
        match status {
            GrantStatus::Active => Self::Active,
            GrantStatus::NeedsReconnect => Self::NeedsReconnect,
            GrantStatus::Revoked => Self::Revoked,
        }
    }
}

/// A stored credential grant. The credential stays sealed; this module never opens it.
#[derive(Debug, Clone)]
pub struct Grant {
    /// The grant.
    pub id: GrantId,
    /// The platform it authorizes.
    pub platform: PlatformId,
    /// How it was obtained.
    pub kind: GrantKind,
    /// The platform's ID for the authorizing user, if it has one.
    pub remote_user_id: Option<String>,
    /// The sealed credential. Seal it with [`GrantRepo::seal_context`]. `None` once the grant
    /// is revoked: the owner must reconnect.
    pub credential: Option<Sealed<Value>>,
    /// Non-secret connection settings, such as an instance URL.
    pub connection_config: Value,
    /// When the credential expires, if it does.
    pub expires_at: Option<DateTime<Utc>>,
    /// When the owner must reconnect, if the platform forces it.
    pub reconnect_by: Option<DateTime<Utc>>,
    /// The scopes the platform granted.
    pub scopes: Vec<String>,
    /// Whether it can still be used.
    pub status: GrantStatus,
    /// When it was created.
    pub created_at: DateTime<Utc>,
    /// When it last changed.
    pub updated_at: DateTime<Utc>,
}

/// A grant to store.
#[derive(Debug, Clone)]
pub struct NewGrant {
    /// The new grant's ID. The credential must be sealed with this ID in its context.
    pub id: GrantId,
    /// The platform it authorizes.
    pub platform: PlatformId,
    /// How it was obtained.
    pub kind: GrantKind,
    /// The platform's ID for the authorizing user, if it has one.
    pub remote_user_id: Option<String>,
    /// The sealed credential.
    pub credential: Sealed<Value>,
    /// Non-secret connection settings.
    pub connection_config: Value,
    /// When the credential expires, if it does.
    pub expires_at: Option<DateTime<Utc>>,
    /// When the owner must reconnect, if the platform forces it.
    pub reconnect_by: Option<DateTime<Utc>>,
    /// The scopes the platform granted.
    pub scopes: Vec<String>,
}

struct GrantRow {
    id: Uuid,
    owner_id: Uuid,
    platform_id: String,
    kind: String,
    remote_user_id: Option<String>,
    credential: Option<Sealed<Value>>,
    connection_config: Value,
    expires_at: Option<DateTime<Utc>>,
    reconnect_by: Option<DateTime<Utc>>,
    scopes: Vec<String>,
    status: String,
    created_at: DateTime<Utc>,
    updated_at: DateTime<Utc>,
}

impl TryFrom<GrantRow> for Grant {
    type Error = DataError;

    fn try_from(row: GrantRow) -> Result<Self, DataError> {
        Ok(Self {
            id: GrantId::from(row.id),
            platform: platform(&row.platform_id)?,
            kind: parse(&row.kind)?,
            remote_user_id: row.remote_user_id,
            credential: row.credential,
            connection_config: row.connection_config,
            expires_at: row.expires_at,
            reconnect_by: row.reconnect_by,
            scopes: row.scopes,
            status: parse(&row.status)?,
            created_at: row.created_at,
            updated_at: row.updated_at,
        })
    }
}

impl GrantRow {
    /// The grant with its owner, for the system-side calls that work across owners.
    fn into_owned(self) -> Result<(UserId, Grant), DataError> {
        let owner = UserId::from(self.owner_id);
        Ok((owner, self.try_into()?))
    }
}

/// Persistence for `account_grants`.
pub struct GrantRepo;

impl GrantRepo {
    /// Where a grant's credential is sealed: the `credential` column of its own row.
    #[must_use]
    pub fn seal_context(id: GrantId) -> SealContext {
        SealContext {
            table: "account_grants",
            column: "credential",
            row: id.as_uuid(),
        }
    }

    /// Stores a new grant for the scope's owner with status `active`.
    ///
    /// # Errors
    ///
    /// [`DataError::Scope`] unless the caller is the owner, and [`DataError::Sql`] on a
    /// database failure.
    pub async fn insert(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        new: NewGrant,
    ) -> Result<Grant, DataError> {
        scope.require(Capability::OwnerOnly)?;
        let row = sqlx::query_as!(
            GrantRow,
            r#"INSERT INTO account_grants
                   (id, owner_id, platform_id, kind, remote_user_id, credential, connection_config,
                    expires_at, reconnect_by, scopes, created_by, updated_by)
               VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $11)
               RETURNING id, owner_id, platform_id, kind, remote_user_id,
                         credential AS "credential?: Sealed<Value>",
                         connection_config, expires_at, reconnect_by, scopes, status,
                         created_at, updated_at"#,
            new.id.as_uuid(),
            scope.owner.as_uuid(),
            new.platform.as_str(),
            new.kind.as_str(),
            new.remote_user_id,
            &new.credential as &Sealed<Value>,
            new.connection_config,
            new.expires_at,
            new.reconnect_by,
            &new.scopes,
            scope.actor.as_uuid(),
        )
        .fetch_one(&mut *conn)
        .await
        .map_err(translate)?;
        row.try_into()
    }

    /// One grant of the scope's owner.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the owner has no such grant.
    pub async fn get(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: GrantId,
    ) -> Result<Grant, DataError> {
        scope.require(Capability::View)?;
        sqlx::query_as!(
            GrantRow,
            r#"SELECT id, owner_id, platform_id, kind, remote_user_id,
                      credential AS "credential?: Sealed<Value>",
                      connection_config, expires_at, reconnect_by, scopes, status,
                      created_at, updated_at
               FROM account_grants WHERE owner_id = $1 AND id = $2"#,
            scope.owner.as_uuid(),
            id.as_uuid(),
        )
        .fetch_optional(&mut *conn)
        .await?
        .ok_or(DataError::NotFound)?
        .try_into()
    }

    /// Sets the grant's status and the status of every account on it that is not
    /// `disconnected`, in one transaction, and returns the grant's status before the change
    /// (read under the row lock, so concurrent callers each see the one before theirs).
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the owner has no such grant.
    pub async fn set_status(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: GrantId,
        status: GrantStatus,
    ) -> Result<GrantStatus, DataError> {
        scope.require(Capability::OwnerOnly)?;
        let mut tx = conn.begin().await?;
        let previous = sqlx::query_scalar!(
            "UPDATE account_grants AS g SET status = $3, updated_at = now(), updated_by = $4
             FROM (SELECT id, status FROM account_grants
                   WHERE owner_id = $1 AND id = $2 FOR UPDATE) AS old
             WHERE g.id = old.id
             RETURNING old.status",
            scope.owner.as_uuid(),
            id.as_uuid(),
            status.as_str(),
            scope.actor.as_uuid(),
        )
        .fetch_optional(&mut *tx)
        .await?
        .ok_or(DataError::NotFound)?;
        let previous: GrantStatus = parse(&previous)?;
        sqlx::query!(
            "UPDATE connected_accounts SET status = $3, updated_at = now(), updated_by = $4
             WHERE owner_id = $1 AND grant_id = $2 AND status <> 'disconnected'",
            scope.owner.as_uuid(),
            id.as_uuid(),
            AccountStatus::from(status).as_str(),
            scope.actor.as_uuid(),
        )
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(previous)
    }

    /// How many accounts use the grant.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn account_count(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: GrantId,
    ) -> Result<i64, DataError> {
        scope.require(Capability::View)?;
        let count = sqlx::query_scalar!(
            "SELECT COUNT(*) FROM connected_accounts WHERE owner_id = $1 AND grant_id = $2",
            scope.owner.as_uuid(),
            id.as_uuid(),
        )
        .fetch_one(&mut *conn)
        .await?;
        Ok(count.unwrap_or(0))
    }

    /// Deletes the grant when no account uses it; returns whether it did.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn delete_if_unused(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: GrantId,
    ) -> Result<bool, DataError> {
        scope.require(Capability::OwnerOnly)?;
        let deleted = sqlx::query!(
            "DELETE FROM account_grants g
             WHERE g.owner_id = $1 AND g.id = $2
               AND NOT EXISTS (SELECT 1 FROM connected_accounts a WHERE a.grant_id = g.id)",
            scope.owner.as_uuid(),
            id.as_uuid(),
        )
        .execute(&mut *conn)
        .await?
        .rows_affected();
        Ok(deleted > 0)
    }

    // ---- System-side calls: no `OwnerScope`; the caller is a job or the OAuth engine, so the
    // ---- rows they change carry `updated_by = NULL`.

    /// Takes the grant's refresh lock (a transaction-scoped advisory lock on
    /// `(GRANT_LOCK_NAMESPACE, key_of(id))`), then reads the grant and its owner. A second
    /// caller waits until the first transaction ends, so it reads the tokens the first stored.
    /// `tx` must be an open transaction. `None` when the grant does not exist.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn lock_for_refresh(
        tx: &mut PgConnection,
        id: GrantId,
    ) -> Result<Option<(UserId, Grant)>, DataError> {
        xact_lock_pair(tx, GRANT_LOCK_NAMESPACE, key_of(id)).await?;
        sqlx::query_as!(
            GrantRow,
            r#"SELECT id, owner_id, platform_id, kind, remote_user_id,
                      credential AS "credential?: Sealed<Value>",
                      connection_config, expires_at, reconnect_by, scopes, status,
                      created_at, updated_at
               FROM account_grants WHERE id = $1"#,
            id.as_uuid(),
        )
        .fetch_optional(&mut *tx)
        .await?
        .map(GrantRow::into_owned)
        .transpose()
    }

    /// Replaces the grant's sealed credential and its expiry after a refresh. A revoked grant
    /// keeps no credential, so it is never written to.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the grant does not exist or is revoked.
    pub async fn store_tokens(
        tx: &mut PgConnection,
        id: GrantId,
        credential: &Sealed<Value>,
        expires_at: Option<DateTime<Utc>>,
    ) -> Result<(), DataError> {
        let updated = sqlx::query!(
            "UPDATE account_grants
             SET credential = $2, expires_at = $3, updated_at = now(), updated_by = NULL
             WHERE id = $1 AND status <> 'revoked'",
            id.as_uuid(),
            credential as &Sealed<Value>,
            expires_at,
        )
        .execute(&mut *tx)
        .await?
        .rows_affected();
        if updated == 0 {
            return Err(DataError::NotFound);
        }
        Ok(())
    }

    /// Sets the grant and its accounts that are not `disconnected` or `revoked` to
    /// `needs_reconnect`, and returns those accounts with their owner, for the audit events. A
    /// revoked grant is left alone and returns no account.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn mark_needs_reconnect(
        tx: &mut PgConnection,
        id: GrantId,
    ) -> Result<Vec<(UserId, AccountId)>, DataError> {
        let updated = sqlx::query!(
            "UPDATE account_grants
             SET status = 'needs_reconnect', updated_at = now(), updated_by = NULL
             WHERE id = $1 AND status <> 'revoked'",
            id.as_uuid(),
        )
        .execute(&mut *tx)
        .await?
        .rows_affected();
        if updated == 0 {
            return Ok(Vec::new());
        }
        let accounts = sqlx::query!(
            "UPDATE connected_accounts
             SET status = 'needs_reconnect', updated_at = now(), updated_by = NULL
             WHERE grant_id = $1 AND status NOT IN ('disconnected', 'revoked')
             RETURNING owner_id, id",
            id.as_uuid(),
        )
        .fetch_all(&mut *tx)
        .await?;
        Ok(accounts
            .into_iter()
            .map(|a| (UserId::from(a.owner_id), AccountId::from(a.id)))
            .collect())
    }

    /// Active OAuth grants whose credential expires before `before`, with IDs after `after`,
    /// in ID order, at most `limit`. Page by passing the last ID of the previous page as
    /// `after`, so a grant that stays due is not returned twice in one run. Whether a grant
    /// holds a refresh token is sealed, so the caller decides after opening it.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn due_for_refresh(
        conn: &mut PgConnection,
        before: DateTime<Utc>,
        after: Option<GrantId>,
        limit: i64,
    ) -> Result<Vec<GrantId>, DataError> {
        let ids = sqlx::query_scalar!(
            "SELECT id FROM account_grants
             WHERE kind = 'oauth' AND status = 'active' AND expires_at < $1
               AND ($2::uuid IS NULL OR id > $2)
             ORDER BY id
             LIMIT $3",
            before,
            after.as_ref().map(GrantId::as_uuid),
            limit,
        )
        .fetch_all(&mut *conn)
        .await?;
        Ok(ids.into_iter().map(GrantId::from).collect())
    }

    /// Grants whose `reconnect_by` has passed and that are not revoked or already warned as
    /// `expired`, in ID order.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn reconnect_by_passed(
        conn: &mut PgConnection,
        now: DateTime<Utc>,
    ) -> Result<Vec<GrantId>, DataError> {
        let ids = sqlx::query_scalar!(
            "SELECT id FROM account_grants
             WHERE reconnect_by <= $1 AND status <> 'revoked' AND reconnect_warned <> 'expired'
             ORDER BY id",
            now,
        )
        .fetch_all(&mut *conn)
        .await?;
        Ok(ids.into_iter().map(GrantId::from).collect())
    }

    /// Active grants whose `reconnect_by` is still ahead and inside a warning window they have
    /// not been warned for, with the owner and the stage due: `OneDay` within a day while the
    /// grant was warned `none` or `7d`, else `SevenDays` within seven days while it was warned
    /// `none`. A grant first seen inside one day gets only `OneDay`. In ID order.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn reconnect_warnings_due(
        conn: &mut PgConnection,
        now: DateTime<Utc>,
    ) -> Result<Vec<(GrantId, UserId, ReminderStage)>, DataError> {
        let rows = sqlx::query!(
            r#"SELECT id, owner_id,
                      (reconnect_by <= $1::timestamptz + interval '1 day') AS "one_day!"
               FROM account_grants
               WHERE status = 'active' AND reconnect_by > $1::timestamptz
                 AND ((reconnect_by <= $1::timestamptz + interval '1 day'
                           AND reconnect_warned IN ('none', '7d'))
                      OR (reconnect_by <= $1::timestamptz + interval '7 days' AND reconnect_warned = 'none'))
               ORDER BY id"#,
            now,
        )
        .fetch_all(&mut *conn)
        .await?;
        Ok(rows
            .into_iter()
            .map(|r| {
                let stage = if r.one_day {
                    ReminderStage::OneDay
                } else {
                    ReminderStage::SevenDays
                };
                (GrantId::from(r.id), UserId::from(r.owner_id), stage)
            })
            .collect())
    }

    /// Moves an active grant's warning stage to `to` when it is now one of `from`; returns
    /// whether it moved, so a caller that lost a race sends nothing.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure, or for a stage the column refuses.
    pub async fn advance_reconnect_warned(
        tx: &mut PgConnection,
        id: GrantId,
        from: &[&str],
        to: &str,
    ) -> Result<bool, DataError> {
        let from: Vec<String> = from.iter().map(|s| (*s).to_owned()).collect();
        let moved = sqlx::query!(
            "UPDATE account_grants SET reconnect_warned = $3, updated_at = now()
             WHERE id = $1 AND status = 'active' AND reconnect_warned = ANY($2)",
            id.as_uuid(),
            &from,
            to,
        )
        .execute(&mut *tx)
        .await?
        .rows_affected();
        Ok(moved > 0)
    }

    /// Records the last `reconnect_by` warning stage sent for the grant: `none`, `7d`, `1d`,
    /// or `expired`.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the grant does not exist, and [`DataError::Sql`] for a stage
    /// the column refuses.
    pub async fn set_reconnect_warned(
        tx: &mut PgConnection,
        id: GrantId,
        stage: &str,
    ) -> Result<(), DataError> {
        let updated = sqlx::query!(
            "UPDATE account_grants SET reconnect_warned = $2, updated_at = now() WHERE id = $1",
            id.as_uuid(),
            stage,
        )
        .execute(&mut *tx)
        .await?
        .rows_affected();
        if updated == 0 {
            return Err(DataError::NotFound);
        }
        Ok(())
    }

    /// Revokes every grant of `platform` authorized by `remote_user_id`, whoever owns it: the
    /// grants become `revoked` with no credential, their accounts' tokens are deleted, and
    /// their accounts that are not `disconnected` become `revoked`. Returns the accounts that
    /// changed, with their owner, for the audit events.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn revoke_by_remote_user(
        tx: &mut PgConnection,
        platform: &PlatformId,
        remote_user_id: &str,
    ) -> Result<Vec<(UserId, AccountId)>, DataError> {
        let grants = sqlx::query_scalar!(
            "SELECT id FROM account_grants WHERE platform_id = $1 AND remote_user_id = $2
             ORDER BY id",
            platform.as_str(),
            remote_user_id,
        )
        .fetch_all(&mut *tx)
        .await?;
        Self::revoke_all(tx, &grants).await
    }

    /// The owner's OAuth grants that are not `revoked`. A `needs_reconnect` grant counts: its
    /// authorization may still be live at the provider.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn unrevoked_oauth_grants_of(
        conn: &mut PgConnection,
        owner: UserId,
    ) -> Result<Vec<Grant>, DataError> {
        sqlx::query_as!(
            GrantRow,
            r#"SELECT id, owner_id, platform_id, kind, remote_user_id,
                      credential AS "credential?: Sealed<Value>",
                      connection_config, expires_at, reconnect_by, scopes, status,
                      created_at, updated_at
               FROM account_grants
               WHERE owner_id = $1 AND kind = 'oauth' AND status <> 'revoked'
               ORDER BY id"#,
            owner.as_uuid(),
        )
        .fetch_all(&mut *conn)
        .await?
        .into_iter()
        .map(Grant::try_from)
        .collect()
    }

    /// Revokes one grant as [`GrantRepo::revoke_by_remote_user`] does: `revoked` with no
    /// credential, its accounts' tokens deleted, its accounts that are not `disconnected`
    /// `revoked`.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn set_revoked(tx: &mut PgConnection, id: GrantId) -> Result<(), DataError> {
        Self::revoke_all(tx, &[id.as_uuid()]).await?;
        Ok(())
    }

    /// Revokes `grants`, clears their credentials, deletes their accounts' tokens, and revokes
    /// their accounts that are not `disconnected`; returns the accounts it revoked.
    async fn revoke_all(
        tx: &mut PgConnection,
        grants: &[Uuid],
    ) -> Result<Vec<(UserId, AccountId)>, DataError> {
        if grants.is_empty() {
            return Ok(Vec::new());
        }
        sqlx::query!(
            "UPDATE account_grants
             SET status = 'revoked', credential = NULL, updated_at = now(), updated_by = NULL
             WHERE id = ANY($1)",
            grants,
        )
        .execute(&mut *tx)
        .await?;
        sqlx::query!(
            "DELETE FROM account_tokens t USING connected_accounts a
             WHERE t.account_id = a.id AND a.grant_id = ANY($1)",
            grants,
        )
        .execute(&mut *tx)
        .await?;
        let accounts = sqlx::query!(
            "UPDATE connected_accounts
             SET status = 'revoked', updated_at = now(), updated_by = NULL
             WHERE grant_id = ANY($1) AND status NOT IN ('disconnected', 'revoked')
             RETURNING owner_id, id",
            grants,
        )
        .fetch_all(&mut *tx)
        .await?;
        Ok(accounts
            .into_iter()
            .map(|a| (UserId::from(a.owner_id), AccountId::from(a.id)))
            .collect())
    }
}

/// A connected account.
#[derive(Debug, Clone, PartialEq)]
pub struct Account {
    /// The account.
    pub id: AccountId,
    /// The grant that connects it; `None` once disconnected.
    pub grant_id: Option<GrantId>,
    /// The platform it lives on.
    pub platform: PlatformId,
    /// The platform's ID for it.
    pub remote_account_id: String,
    /// The name shown in postit.
    pub display_name: String,
    /// Its avatar, if the platform gives one.
    pub avatar_url: Option<String>,
    /// The scopes the platform granted.
    pub scopes: Vec<String>,
    /// The account's own limits, replacing the descriptor's formats when present; `None` uses
    /// the descriptor's.
    pub formats: Option<Vec<FormatSpec>>,
    /// Whether it can be used.
    pub status: AccountStatus,
    /// Whether it is a test account, so publishing to it needs no live confirmation.
    pub test_account: bool,
    /// When the connection was last verified.
    pub last_checked_at: Option<DateTime<Utc>>,
    /// When it was created.
    pub created_at: DateTime<Utc>,
    /// When it last changed.
    pub updated_at: DateTime<Utc>,
}

/// An account to connect.
#[derive(Debug, Clone)]
pub struct NewAccount {
    /// The ID used when the account is new. An existing row of the owner keeps its own ID.
    pub id: AccountId,
    /// The grant that connects it.
    pub grant_id: GrantId,
    /// The platform it lives on.
    pub platform: PlatformId,
    /// The platform's ID for it.
    pub remote_account_id: String,
    /// The name shown in postit.
    pub display_name: String,
    /// Its avatar, if the platform gives one.
    pub avatar_url: Option<String>,
    /// The scopes the platform granted.
    pub scopes: Vec<String>,
    /// Whether it is a test account.
    pub test_account: bool,
}

/// What [`AccountRepo::insert_or_reactivate`] did.
#[derive(Debug, Clone, PartialEq)]
pub enum AccountUpsert {
    /// A new row.
    Created(Account),
    /// The owner's disconnected row, or an active one on the same grant, is active again.
    Reactivated(Account),
    /// The owner's row moved from another grant to the new one.
    Moved {
        /// The account on its new grant.
        account: Account,
        /// The grant it was on, which the caller may now find unused.
        previous_grant: GrantId,
    },
}

impl AccountUpsert {
    /// The account, whichever way it was stored.
    #[must_use]
    pub fn into_account(self) -> Account {
        match self {
            Self::Created(a) | Self::Reactivated(a) | Self::Moved { account: a, .. } => a,
        }
    }
}

/// Who has a remote account, as seen by one owner.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RemoteAccount {
    /// Nobody has it connected.
    Free,
    /// The owner has a row for it; `active` is false once they disconnected it.
    Own {
        /// The owner's row.
        account: AccountId,
        /// Whether the row is connected.
        active: bool,
    },
    /// Another owner has it connected.
    Elsewhere,
}

/// What [`AccountRepo::disconnect`] cleaned up.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Disconnected {
    /// The account's grant now has no account, so the caller may delete it.
    pub grant_now_unused: bool,
    /// Recurrences paused because they were left with no target.
    pub paused_recurrences: Vec<RecurrenceId>,
    /// Live limited delegations that reached this account and now reach none, each with its
    /// delegate, so the caller can tell both parties.
    pub emptied_limits: Vec<(DelegationId, UserId)>,
}

struct AccountRow {
    id: Uuid,
    grant_id: Option<Uuid>,
    platform_id: String,
    remote_account_id: String,
    display_name: String,
    avatar_url: Option<String>,
    scopes: Vec<String>,
    formats: Option<Value>,
    status: String,
    test_account: bool,
    last_checked_at: Option<DateTime<Utc>>,
    created_at: DateTime<Utc>,
    updated_at: DateTime<Utc>,
}

impl TryFrom<AccountRow> for Account {
    type Error = DataError;

    fn try_from(row: AccountRow) -> Result<Self, DataError> {
        Ok(Self {
            id: AccountId::from(row.id),
            grant_id: row.grant_id.map(GrantId::from),
            platform: platform(&row.platform_id)?,
            remote_account_id: row.remote_account_id,
            display_name: row.display_name,
            avatar_url: row.avatar_url,
            scopes: row.scopes,
            formats: parse_formats(row.id, row.formats),
            status: parse(&row.status)?,
            test_account: row.test_account,
            last_checked_at: row.last_checked_at,
            created_at: row.created_at,
            updated_at: row.updated_at,
        })
    }
}

/// The account's stored formats, or `None` when missing, empty, or unreadable. An unreadable
/// or empty value (its shape changed in an upgrade, or an empty list slipped in) logs a
/// warning and is treated as `None` until the next check writes it again, so it never makes
/// the account unusable. The warning is logged once per account in this process, so reading
/// the row again does not repeat it.
fn parse_formats(id: Uuid, value: Option<Value>) -> Option<Vec<FormatSpec>> {
    let value = value?;
    match serde_json::from_value::<Vec<FormatSpec>>(value) {
        Ok(formats) if !formats.is_empty() => Some(formats),
        Ok(_) => {
            warn_formats_unusable(id, None);
            None
        }
        Err(error) => {
            warn_formats_unusable(id, Some(&error));
            None
        }
    }
}

fn warn_formats_unusable(id: Uuid, error: Option<&serde_json::Error>) {
    use std::collections::HashSet;
    use std::sync::{Mutex, OnceLock};

    static WARNED: OnceLock<Mutex<HashSet<Uuid>>> = OnceLock::new();
    let first = WARNED
        .get_or_init(|| Mutex::new(HashSet::new()))
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .insert(id);
    if !first {
        return;
    }
    if let Some(error) = error {
        tracing::warn!(
            account = %AccountId::from(id),
            %error,
            "stored account formats are unreadable; using the platform's own limits"
        );
    } else {
        tracing::warn!(
            account = %AccountId::from(id),
            "stored account formats are empty; using the platform's own limits"
        );
    }
}

/// Persistence for `connected_accounts`.
pub struct AccountRepo;

impl AccountRepo {
    /// Connects an account for the scope's owner.
    ///
    /// The owner's own row for the same remote account is reused: a disconnected one is
    /// reactivated, and an active one on another grant is moved to the new grant. Either way
    /// the row keeps the user's `display_name` and `test_account`; the avatar and scopes come
    /// from the platform. Otherwise a new row is made, which a remote account connected to
    /// another owner blocks.
    ///
    /// # Errors
    ///
    /// [`DataError::AccountConnectedElsewhere`] when another owner has the remote account
    /// connected, and [`DataError::SendingMethodExists`] when the owner already has an email
    /// sending method. Neither names the other owner.
    pub async fn insert_or_reactivate(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        new: NewAccount,
    ) -> Result<AccountUpsert, DataError> {
        scope.require(Capability::OwnerOnly)?;
        let mut tx = conn.begin().await?;
        let existing = sqlx::query!(
            "SELECT id, grant_id, status FROM connected_accounts
             WHERE owner_id = $1 AND platform_id = $2 AND remote_account_id = $3
             ORDER BY updated_at DESC LIMIT 1
             FOR UPDATE",
            scope.owner.as_uuid(),
            new.platform.as_str(),
            new.remote_account_id,
        )
        .fetch_optional(&mut *tx)
        .await?;

        let upsert = if let Some(existing) = existing {
            let previous_grant = existing
                .grant_id
                .filter(|g| {
                    existing.status != AccountStatus::Disconnected.as_str()
                        && *g != new.grant_id.as_uuid()
                })
                .map(GrantId::from);
            let row = sqlx::query_as!(
                AccountRow,
                "UPDATE connected_accounts
                 SET grant_id = $3, avatar_url = $4, scopes = $5,
                     status = 'active', updated_at = now(), updated_by = $6
                 WHERE owner_id = $1 AND id = $2
                 RETURNING id, grant_id, platform_id, remote_account_id, display_name, avatar_url,
                           scopes, formats, status, test_account, last_checked_at, created_at,
                           updated_at",
                scope.owner.as_uuid(),
                existing.id,
                new.grant_id.as_uuid(),
                new.avatar_url,
                &new.scopes,
                scope.actor.as_uuid(),
            )
            .fetch_one(&mut *tx)
            .await
            .map_err(translate)?;
            let account = Account::try_from(row)?;
            match previous_grant {
                Some(previous_grant) => AccountUpsert::Moved {
                    account,
                    previous_grant,
                },
                None => AccountUpsert::Reactivated(account),
            }
        } else {
            let row = sqlx::query_as!(
                AccountRow,
                "INSERT INTO connected_accounts
                     (id, owner_id, grant_id, platform_id, remote_account_id, display_name,
                      avatar_url, scopes, test_account, created_by, updated_by)
                 VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $10)
                 RETURNING id, grant_id, platform_id, remote_account_id, display_name, avatar_url,
                           scopes, formats, status, test_account, last_checked_at, created_at,
                           updated_at",
                new.id.as_uuid(),
                scope.owner.as_uuid(),
                new.grant_id.as_uuid(),
                new.platform.as_str(),
                new.remote_account_id,
                new.display_name,
                new.avatar_url,
                &new.scopes,
                new.test_account,
                scope.actor.as_uuid(),
            )
            .fetch_one(&mut *tx)
            .await
            .map_err(translate)?;
            AccountUpsert::Created(row.try_into()?)
        };
        tx.commit().await?;
        Ok(upsert)
    }

    /// One account the scope reaches.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the owner has no such account or the scope's account limit
    /// excludes it.
    pub async fn get(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: AccountId,
    ) -> Result<Account, DataError> {
        scope.require(Capability::View)?;
        let filter = scope.account_filter();
        sqlx::query_as!(
            AccountRow,
            "SELECT id, grant_id, platform_id, remote_account_id, display_name, avatar_url,
                    scopes, formats, status, test_account, last_checked_at, created_at, updated_at
             FROM connected_accounts
             WHERE owner_id = $1 AND id = $2 AND ($3::uuid[] IS NULL OR id = ANY($3))",
            scope.owner.as_uuid(),
            id.as_uuid(),
            filter.as_deref(),
        )
        .fetch_optional(&mut *conn)
        .await?
        .ok_or(DataError::NotFound)?
        .try_into()
    }

    /// The accounts the scope reaches, newest first, optionally on one platform. Disconnected
    /// accounts are left out unless `include_disconnected`.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn list(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        pagination: Pagination,
        platform: Option<&PlatformId>,
        include_disconnected: bool,
    ) -> Result<ResultSet<Account>, DataError> {
        scope.require(Capability::View)?;
        let filter = scope.account_filter();
        let platform = platform.map(PlatformId::as_str);
        let (limit, offset) = paging::bounds(pagination);
        let rows = sqlx::query_as!(
            AccountRow,
            "SELECT id, grant_id, platform_id, remote_account_id, display_name, avatar_url,
                    scopes, formats, status, test_account, last_checked_at, created_at, updated_at
             FROM connected_accounts
             WHERE owner_id = $1 AND ($2::uuid[] IS NULL OR id = ANY($2))
               AND ($3::text IS NULL OR platform_id = $3)
               AND ($4 OR status <> 'disconnected')
             ORDER BY created_at DESC, id DESC
             LIMIT $5 OFFSET $6",
            scope.owner.as_uuid(),
            filter.as_deref(),
            platform,
            include_disconnected,
            limit,
            offset,
        )
        .fetch_all(&mut *conn)
        .await?;
        let total = sqlx::query_scalar!(
            "SELECT COUNT(*) FROM connected_accounts
             WHERE owner_id = $1 AND ($2::uuid[] IS NULL OR id = ANY($2))
               AND ($3::text IS NULL OR platform_id = $3)
               AND ($4 OR status <> 'disconnected')",
            scope.owner.as_uuid(),
            filter.as_deref(),
            platform,
            include_disconnected,
        )
        .fetch_one(&mut *conn)
        .await?;
        Ok(ResultSet {
            data: rows
                .into_iter()
                .map(Account::try_from)
                .collect::<Result<_, _>>()?,
            total: paging::total(total),
            pagination: Some(pagination),
        })
    }

    /// Changes the user's settings on an account: the test flag and the display name. A `None`
    /// leaves that setting as it is.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the owner has no such account or it is disconnected.
    pub async fn update_settings(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: AccountId,
        test_account: Option<bool>,
        display_name: Option<String>,
    ) -> Result<Account, DataError> {
        scope.require(Capability::OwnerOnly)?;
        sqlx::query_as!(
            AccountRow,
            "UPDATE connected_accounts
             SET test_account = COALESCE($3, test_account),
                 display_name = COALESCE($4, display_name),
                 updated_at = now(), updated_by = $5
             WHERE owner_id = $1 AND id = $2 AND status <> 'disconnected'
             RETURNING id, grant_id, platform_id, remote_account_id, display_name, avatar_url,
                       scopes, formats, status, test_account, last_checked_at, created_at,
                       updated_at",
            scope.owner.as_uuid(),
            id.as_uuid(),
            test_account,
            display_name,
            scope.actor.as_uuid(),
        )
        .fetch_optional(&mut *conn)
        .await?
        .ok_or(DataError::NotFound)?
        .try_into()
    }

    /// The labels (ID, display name, platform) of `owner`'s accounts among `ids`, in the order
    /// the accounts were created.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn labels(
        conn: &mut PgConnection,
        owner: UserId,
        ids: &[AccountId],
    ) -> Result<Vec<AccountLabel>, DataError> {
        let ids: Vec<Uuid> = ids.iter().map(AccountId::as_uuid).collect();
        let rows = sqlx::query!(
            "SELECT id, display_name, platform_id FROM connected_accounts
             WHERE owner_id = $1 AND id = ANY($2)
             ORDER BY created_at, id",
            owner.as_uuid(),
            &ids,
        )
        .fetch_all(&mut *conn)
        .await?;
        rows.into_iter()
            .map(|r| {
                Ok(AccountLabel {
                    account_id: AccountId::from(r.id),
                    account_name: r.display_name,
                    platform: PlatformId::new(&r.platform_id)
                        .map_err(|_| DataError::Conflict("platform id".to_owned()))?,
                })
            })
            .collect()
    }

    /// The IDs of the accounts connected through `grant` that are not disconnected.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn ids_on_grant(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        grant: GrantId,
    ) -> Result<Vec<AccountId>, DataError> {
        scope.require(Capability::View)?;
        let ids = sqlx::query_scalar!(
            "SELECT id FROM connected_accounts
             WHERE owner_id = $1 AND grant_id = $2 AND status <> 'disconnected'
             ORDER BY created_at, id",
            scope.owner.as_uuid(),
            grant.as_uuid(),
        )
        .fetch_all(&mut *conn)
        .await?;
        Ok(ids.into_iter().map(AccountId::from).collect())
    }

    /// Who has a remote account: the scope's owner, someone else, or nobody. Only says
    /// "elsewhere", never who. Used to classify import rows before anything is connected.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn remote_account(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        platform: &PlatformId,
        remote_account_id: &str,
    ) -> Result<RemoteAccount, DataError> {
        scope.require(Capability::OwnerOnly)?;
        let own = sqlx::query!(
            "SELECT id, status FROM connected_accounts
             WHERE owner_id = $1 AND platform_id = $2 AND remote_account_id = $3
             ORDER BY updated_at DESC LIMIT 1",
            scope.owner.as_uuid(),
            platform.as_str(),
            remote_account_id,
        )
        .fetch_optional(&mut *conn)
        .await?;
        if let Some(own) = own {
            return Ok(RemoteAccount::Own {
                account: AccountId::from(own.id),
                active: own.status != AccountStatus::Disconnected.as_str(),
            });
        }
        let elsewhere = sqlx::query_scalar!(
            r#"SELECT EXISTS (SELECT 1 FROM connected_accounts
                              WHERE owner_id <> $1 AND platform_id = $2
                                AND remote_account_id = $3 AND status <> 'disconnected')
               AS "found!""#,
            scope.owner.as_uuid(),
            platform.as_str(),
            remote_account_id,
        )
        .fetch_one(&mut *conn)
        .await?;
        Ok(if elsewhere {
            RemoteAccount::Elsewhere
        } else {
            RemoteAccount::Free
        })
    }

    /// Sets one account's status. Use [`AccountRepo::disconnect`] to disconnect.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the owner has no such account, and
    /// [`DataError::Conflict`] for `disconnected`.
    pub async fn set_status(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: AccountId,
        status: AccountStatus,
    ) -> Result<(), DataError> {
        scope.require(Capability::OwnerOnly)?;
        if status == AccountStatus::Disconnected {
            return Err(DataError::Conflict("use_disconnect".to_string()));
        }
        let updated = sqlx::query!(
            "UPDATE connected_accounts SET status = $3, updated_at = now(), updated_by = $4
             WHERE owner_id = $1 AND id = $2 AND status <> 'disconnected'",
            scope.owner.as_uuid(),
            id.as_uuid(),
            status.as_str(),
            scope.actor.as_uuid(),
        )
        .execute(&mut *conn)
        .await?
        .rows_affected();
        if updated == 0 {
            return Err(DataError::NotFound);
        }
        Ok(())
    }

    /// Moves one `active` account to `needs_reconnect`, leaving its grant and its sibling
    /// accounts alone. Returns whether it moved (false for an account in any other status).
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn mark_needs_reconnect(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: AccountId,
    ) -> Result<bool, DataError> {
        scope.require(Capability::OwnerOnly)?;
        let moved = sqlx::query!(
            "UPDATE connected_accounts SET status = 'needs_reconnect', updated_at = now(),
                    updated_by = $3
             WHERE owner_id = $1 AND id = $2 AND status = 'active'",
            scope.owner.as_uuid(),
            id.as_uuid(),
            scope.actor.as_uuid(),
        )
        .execute(&mut *conn)
        .await?
        .rows_affected();
        Ok(moved > 0)
    }

    /// Moves one `needs_reconnect` account back to `active`, only while its grant is `active`:
    /// a grant that needs a real reconnect keeps its accounts as they are. Returns whether it
    /// moved.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn mark_active(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: AccountId,
    ) -> Result<bool, DataError> {
        scope.require(Capability::OwnerOnly)?;
        let moved = sqlx::query!(
            "UPDATE connected_accounts AS a SET status = 'active', updated_at = now(),
                    updated_by = $3
             WHERE a.owner_id = $1 AND a.id = $2 AND a.status = 'needs_reconnect'
               AND EXISTS (SELECT 1 FROM account_grants g
                           WHERE g.id = a.grant_id AND g.owner_id = a.owner_id
                             AND g.status = 'active')",
            scope.owner.as_uuid(),
            id.as_uuid(),
            scope.actor.as_uuid(),
        )
        .execute(&mut *conn)
        .await?
        .rows_affected();
        Ok(moved > 0)
    }

    /// Records when the connection was last verified.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the owner has no such account.
    pub async fn mark_checked(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: AccountId,
        at: DateTime<Utc>,
    ) -> Result<(), DataError> {
        scope.require(Capability::OwnerOnly)?;
        let updated = sqlx::query!(
            "UPDATE connected_accounts SET last_checked_at = $3
             WHERE owner_id = $1 AND id = $2",
            scope.owner.as_uuid(),
            id.as_uuid(),
            at,
        )
        .execute(&mut *conn)
        .await?
        .rows_affected();
        if updated == 0 {
            return Err(DataError::NotFound);
        }
        Ok(())
    }

    /// Stores the account's own formats, or clears them to `NULL` when `formats` is `None`
    /// (the descriptor's formats apply). The caller has already checked the list meets the
    /// descriptor's rules.
    ///
    /// # Errors
    ///
    /// [`DataError::Scope`] unless the caller is the owner, and [`DataError::NotFound`] when
    /// the owner has no such account.
    pub async fn set_formats(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: AccountId,
        formats: Option<&[FormatSpec]>,
    ) -> Result<(), DataError> {
        scope.require(Capability::OwnerOnly)?;
        let value = formats
            .map(serde_json::to_value)
            .transpose()
            .map_err(|_| DataError::Conflict("account formats".to_owned()))?;
        let updated = sqlx::query!(
            "UPDATE connected_accounts SET formats = $3, updated_at = now(), updated_by = $4
             WHERE owner_id = $1 AND id = $2",
            scope.owner.as_uuid(),
            id.as_uuid(),
            value,
            scope.actor.as_uuid(),
        )
        .execute(&mut *conn)
        .await?
        .rows_affected();
        if updated == 0 {
            return Err(DataError::NotFound);
        }
        Ok(())
    }

    /// Deletes the rows that name a disconnected account: its token, post overrides and
    /// targets, inbox items, target-group memberships, and delegation account limits. Call it
    /// with the account row already locked: account row first, then link rows, the order
    /// `DelegationRepo` takes too, so a concurrent grant change waits instead of deadlocking.
    /// A grant left with no account stays live with an empty limit, and reconnecting the
    /// account does not restore it.
    async fn delete_links(
        conn: &mut PgConnection,
        owner: Uuid,
        account: Uuid,
    ) -> Result<Vec<Uuid>, DataError> {
        sqlx::query!(
            "DELETE FROM account_tokens WHERE owner_id = $1 AND account_id = $2",
            owner,
            account
        )
        .execute(&mut *conn)
        .await?;
        sqlx::query!(
            "DELETE FROM post_overrides WHERE owner_id = $1 AND account_id = $2",
            owner,
            account
        )
        .execute(&mut *conn)
        .await?;
        sqlx::query!(
            "DELETE FROM post_targets WHERE owner_id = $1 AND account_id = $2",
            owner,
            account
        )
        .execute(&mut *conn)
        .await?;
        sqlx::query!(
            "DELETE FROM inbox_items WHERE owner_id = $1 AND account_id = $2",
            owner,
            account
        )
        .execute(&mut *conn)
        .await?;
        sqlx::query!(
            "DELETE FROM target_group_accounts WHERE owner_id = $1 AND account_id = $2",
            owner,
            account
        )
        .execute(&mut *conn)
        .await?;
        let limits = sqlx::query_scalar!(
            "DELETE FROM delegation_accounts WHERE owner_id = $1 AND account_id = $2
             RETURNING delegation_id",
            owner,
            account
        )
        .fetch_all(&mut *conn)
        .await?;
        Ok(limits)
    }

    /// Disconnects an account in one transaction: it becomes `disconnected` with no grant, its
    /// tokens, post overrides and targets, inbox items, target-group memberships, delegation
    /// account limits, and recurrence targets are deleted, and recurrences left with no target
    /// are paused with reason `no_targets`.
    ///
    /// Pending and parked deliveries for the account are canceled by the publishing
    /// repository's `cancel_for_account`; the service calls both in one transaction.
    ///
    /// `emptied_limits` lists only grants still live at `now` (the caller's clock): a limited
    /// grant that expired but that the expiry job has not ended yet is not reported, so its
    /// delegate is not told the limit emptied right before being told the grant ended.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the owner has no such account.
    pub async fn disconnect(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: AccountId,
        now: DateTime<Utc>,
    ) -> Result<Disconnected, DataError> {
        scope.require(Capability::OwnerOnly)?;
        let owner = scope.owner.as_uuid();
        let account = id.as_uuid();
        let mut tx = conn.begin().await?;

        let current = sqlx::query!(
            "SELECT grant_id FROM connected_accounts WHERE owner_id = $1 AND id = $2 FOR UPDATE",
            owner,
            account,
        )
        .fetch_optional(&mut *tx)
        .await?
        .ok_or(DataError::NotFound)?;

        sqlx::query!(
            "UPDATE connected_accounts
             SET status = 'disconnected', grant_id = NULL, inbox_cursor = NULL,
                 inbox_next_poll_at = NULL, updated_at = now(), updated_by = $3
             WHERE owner_id = $1 AND id = $2",
            owner,
            account,
            scope.actor.as_uuid(),
        )
        .execute(&mut *tx)
        .await?;
        let touched = Self::delete_links(&mut tx, owner, account).await?;
        let emptied = sqlx::query!(
            "SELECT d.id, d.delegate_id FROM delegations d
             WHERE d.owner_id = $1 AND d.id = ANY($2) AND NOT d.all_accounts
               AND d.ended_at IS NULL AND (d.expires_at IS NULL OR d.expires_at > $3)
               AND NOT EXISTS (SELECT 1 FROM delegation_accounts a WHERE a.delegation_id = d.id)
             ORDER BY d.id",
            owner,
            &touched,
            now,
        )
        .fetch_all(&mut *tx)
        .await?;
        let affected = sqlx::query_scalar!(
            "DELETE FROM recurrence_targets WHERE owner_id = $1 AND account_id = $2
             RETURNING recurrence_id",
            owner,
            account
        )
        .fetch_all(&mut *tx)
        .await?;
        let paused = sqlx::query_scalar!(
            "UPDATE recurrences r
             SET paused = true, paused_reason = 'no_targets', updated_at = now(), updated_by = $3
             WHERE r.owner_id = $1 AND r.id = ANY($2) AND NOT r.paused
               AND NOT EXISTS (SELECT 1 FROM recurrence_targets t WHERE t.recurrence_id = r.id)
             RETURNING r.id",
            owner,
            &affected,
            scope.actor.as_uuid(),
        )
        .fetch_all(&mut *tx)
        .await?;

        let grant_now_unused = match current.grant_id {
            Some(grant) => sqlx::query_scalar!(
                "SELECT NOT EXISTS (SELECT 1 FROM connected_accounts
                                        WHERE owner_id = $1 AND grant_id = $2)",
                owner,
                grant,
            )
            .fetch_one(&mut *tx)
            .await?
            .unwrap_or(false),
            None => false,
        };
        tx.commit().await?;
        Ok(Disconnected {
            grant_now_unused,
            paused_recurrences: paused.into_iter().map(RecurrenceId::from).collect(),
            emptied_limits: emptied
                .into_iter()
                .map(|r| (DelegationId::from(r.id), UserId::from(r.delegate_id)))
                .collect(),
        })
    }
}

/// Persistence for `account_tokens`, the sealed access token of an OAuth account.
///
/// The row ID is the account ID, so a token is sealed with [`AccountTokenRepo::seal_context`].
pub struct AccountTokenRepo;

impl AccountTokenRepo {
    /// Where an account's token is sealed: the `access_token` column of its own row.
    #[must_use]
    pub fn seal_context(account: AccountId) -> SealContext {
        SealContext {
            table: "account_tokens",
            column: "access_token",
            row: account.as_uuid(),
        }
    }

    /// Stores or replaces the token of an account of the scope's owner.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the owner has no such account.
    pub async fn upsert(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        account: AccountId,
        token: &Sealed<Value>,
        expires_at: Option<DateTime<Utc>>,
    ) -> Result<(), DataError> {
        scope.require(Capability::OwnerOnly)?;
        let stored = sqlx::query!(
            "INSERT INTO account_tokens (id, owner_id, account_id, access_token, expires_at,
                                         created_by, updated_by)
             SELECT a.id, a.owner_id, a.id, $3, $4, $5, $5
             FROM connected_accounts a WHERE a.owner_id = $1 AND a.id = $2
             ON CONFLICT (account_id) DO UPDATE
             SET access_token = EXCLUDED.access_token, expires_at = EXCLUDED.expires_at,
                 updated_at = now(), updated_by = EXCLUDED.updated_by",
            scope.owner.as_uuid(),
            account.as_uuid(),
            token as &Sealed<Value>,
            expires_at,
            scope.actor.as_uuid(),
        )
        .execute(&mut *conn)
        .await?
        .rows_affected();
        if stored == 0 {
            return Err(DataError::NotFound);
        }
        Ok(())
    }

    /// The sealed token of an account the scope reaches, if it has one.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn get(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        account: AccountId,
    ) -> Result<Option<(Sealed<Value>, Option<DateTime<Utc>>)>, DataError> {
        scope.require(Capability::View)?;
        let filter = scope.account_filter();
        let row = sqlx::query!(
            r#"SELECT access_token AS "access_token: Sealed<Value>", expires_at
               FROM account_tokens
               WHERE owner_id = $1 AND account_id = $2
                 AND ($3::uuid[] IS NULL OR account_id = ANY($3))"#,
            scope.owner.as_uuid(),
            account.as_uuid(),
            filter.as_deref(),
        )
        .fetch_optional(&mut *conn)
        .await?;
        Ok(row.map(|r| (r.access_token, r.expires_at)))
    }

    /// Deletes the tokens of `accounts` that belong to the scope's owner; returns how many it
    /// deleted. Another owner's account in the list is left alone.
    ///
    /// # Errors
    ///
    /// [`DataError::Scope`] unless the caller is the owner, and [`DataError::Sql`] on a
    /// database failure.
    pub async fn delete_for_accounts(
        tx: &mut PgConnection,
        scope: &OwnerScope,
        accounts: &[AccountId],
    ) -> Result<u64, DataError> {
        scope.require(Capability::OwnerOnly)?;
        let ids: Vec<Uuid> = accounts.iter().map(AccountId::as_uuid).collect();
        let deleted = sqlx::query!(
            "DELETE FROM account_tokens WHERE owner_id = $1 AND account_id = ANY($2)",
            scope.owner.as_uuid(),
            &ids,
        )
        .execute(&mut *tx)
        .await?
        .rows_affected();
        Ok(deleted)
    }
}
