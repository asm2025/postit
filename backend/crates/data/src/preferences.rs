//! Per-user preferences.

use std::collections::BTreeMap;

use chrono::{DateTime, Utc};
use postit_core::{NotificationKind, UserId, Weekday};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sqlx::{Connection, PgConnection};

use crate::error::DataError;
use crate::text::corrupt;

/// A user's choice for one kind of notification; `None` means "use the kind's default".
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChannelSwitch {
    /// Whether to push this kind.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub push: Option<bool>,
    /// Whether to email this kind.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub email: Option<bool>,
}

/// The user's per-kind notification overrides.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct NotificationSwitches(pub BTreeMap<NotificationKind, ChannelSwitch>);

impl NotificationSwitches {
    /// Whether `kind` is pushed: the user's choice, else the kind's default.
    #[must_use]
    pub fn push(&self, kind: NotificationKind) -> bool {
        self.0
            .get(&kind)
            .and_then(|s| s.push)
            .unwrap_or_else(|| kind.default_push())
    }

    /// Whether `kind` is emailed: the user's choice, else the kind's default. Always `false`
    /// for a kind that may not be emailed.
    #[must_use]
    pub fn email(&self, kind: NotificationKind) -> bool {
        kind.email_allowed()
            && self
                .0
                .get(&kind)
                .and_then(|s| s.email)
                .unwrap_or_else(|| kind.default_email())
    }
}

/// The fields of [`UserPreferencesRepo::upsert`]; only `Some` fields change.
#[derive(Debug, Clone, Default)]
pub struct PreferencesUpdate {
    /// A BCP 47 language tag.
    pub locale: Option<String>,
    /// An IANA time zone name; changes the stored zone.
    pub timezone: Option<String>,
    /// The IANA time zone name a client detected; saved only while no zone is stored.
    pub device_timezone: Option<String>,
    /// The master switch for emails about activity.
    pub email_notifications: Option<bool>,
    /// Per-kind overrides, merged per kind: a kind given here replaces that kind's stored
    /// choice (a choice with neither channel set removes it); other kinds stay.
    pub switches: Option<NotificationSwitches>,
    /// Whether comment notifications are emailed as a daily digest.
    pub comment_digest: Option<bool>,
    /// Whether the user's AI prompts are kept with their generations.
    pub store_ai_prompts: Option<bool>,
    /// `true` records that setup is done, keeping the first time; `false` changes nothing
    /// (setup is never reopened).
    pub setup_completed: Option<bool>,
    /// Whether the setup checklist is hidden.
    pub checklist_dismissed: Option<bool>,
    /// The first day of the week; the outer `None` changes nothing, the inner `None` returns
    /// it to automatic.
    pub week_starts_on: Option<Option<Weekday>>,
    /// The work week; the outer `None` changes nothing, the inner `None` returns it to
    /// automatic.
    pub work_days: Option<Option<Vec<Weekday>>>,
}

/// A user's settings, one row per user.
#[allow(clippy::struct_excessive_bools)] // one independent switch per column
#[derive(Debug, Clone)]
pub struct UserPreferences {
    /// The user these preferences belong to.
    pub user_id: UserId,
    /// Whether the user wants emails about their activity.
    pub email_notifications: bool,
    /// IANA time zone name used to display and schedule times; `None` until the user picks
    /// one or a client saves the device's.
    pub timezone: Option<String>,
    /// BCP 47 language tag for the user's interface and emails.
    pub locale: String,
    /// Whether AI prompts are kept after generation.
    pub store_ai_prompts: bool,
    /// When this user, as an admin, last received an approval-request email.
    pub last_approval_email_at: Option<DateTime<Utc>>,
    /// Per-kind push and email overrides.
    pub notification_switches: NotificationSwitches,
    /// Whether comment notifications are emailed as a daily digest.
    pub comment_digest: bool,
    /// When this user last received the comment digest.
    pub last_comment_digest_at: Option<DateTime<Utc>>,
    /// When the user finished or skipped first-run setup.
    pub setup_completed_at: Option<DateTime<Utc>>,
    /// Whether the user hid the dashboard's setup checklist.
    pub checklist_dismissed: bool,
    /// The first day of the week on the calendar; `None` follows the client's language and
    /// region.
    pub week_starts_on: Option<Weekday>,
    /// The work week on the calendar; `None` follows the client's language and region.
    pub work_days: Option<Vec<Weekday>>,
}

impl UserPreferences {
    /// The user's time zone, or `UTC` when none was saved.
    #[must_use]
    pub fn zone_or_utc(&self) -> &str {
        self.timezone.as_deref().unwrap_or("UTC")
    }
}

#[allow(clippy::struct_excessive_bools)] // mirrors the columns
struct Row {
    user_id: uuid::Uuid,
    email_notifications: bool,
    timezone: Option<String>,
    locale: String,
    store_ai_prompts: bool,
    last_approval_email_at: Option<DateTime<Utc>>,
    notification_switches: Value,
    comment_digest: bool,
    last_comment_digest_at: Option<DateTime<Utc>>,
    setup_completed_at: Option<DateTime<Utc>>,
    checklist_dismissed: bool,
    week_starts_on: Option<String>,
    work_days: Option<Vec<String>>,
}

fn parse_day(name: &str) -> Result<Weekday, DataError> {
    Weekday::from_name(name).ok_or_else(|| corrupt(crate::users::ParseEnumError(name.to_owned())))
}

impl TryFrom<Row> for UserPreferences {
    type Error = DataError;

    fn try_from(row: Row) -> Result<Self, DataError> {
        let week_starts_on = row.week_starts_on.as_deref().map(parse_day).transpose()?;
        let work_days = row
            .work_days
            .as_deref()
            .map(|days| {
                days.iter()
                    .map(|day| parse_day(day))
                    .collect::<Result<Vec<_>, DataError>>()
            })
            .transpose()?;
        Ok(Self {
            user_id: UserId::from(row.user_id),
            email_notifications: row.email_notifications,
            timezone: row.timezone,
            locale: row.locale,
            store_ai_prompts: row.store_ai_prompts,
            last_approval_email_at: row.last_approval_email_at,
            notification_switches: serde_json::from_value(row.notification_switches)
                .map_err(corrupt)?,
            comment_digest: row.comment_digest,
            last_comment_digest_at: row.last_comment_digest_at,
            setup_completed_at: row.setup_completed_at,
            checklist_dismissed: row.checklist_dismissed,
            week_starts_on,
            work_days,
        })
    }
}

/// What the daily digest needs to know about one user.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DigestCandidate {
    /// The user.
    pub user_id: UserId,
    /// IANA time zone name; may not name a known zone.
    pub timezone: String,
    /// When the user last received the digest.
    pub last_comment_digest_at: Option<DateTime<Utc>>,
}

/// Persistence for user preferences.
pub struct UserPreferencesRepo;

impl UserPreferencesRepo {
    /// Creates the default preferences row for a newly provisioned user. Called by
    /// `postit-identity` inside the same transaction as `UsersRepo::provision`, so a user
    /// never exists without preferences.
    ///
    /// # Errors
    ///
    /// Returns [`DataError::Sql`] on a database failure (including a unique-violation if
    /// called twice for the same user).
    pub async fn create_default(
        conn: &mut PgConnection,
        user_id: UserId,
        timezone: Option<&str>,
        locale: &str,
    ) -> Result<UserPreferences, DataError> {
        let row = sqlx::query_as!(
            Row,
            r#"INSERT INTO user_preferences (user_id, timezone, locale)
               VALUES ($1, $2, $3)
               RETURNING user_id, email_notifications, timezone, locale, store_ai_prompts,
                         last_approval_email_at, notification_switches, comment_digest,
                         last_comment_digest_at, setup_completed_at, checklist_dismissed,
                         week_starts_on, work_days"#,
            user_id.as_uuid(),
            timezone,
            locale,
        )
        .fetch_one(&mut *conn)
        .await?;
        row.try_into()
    }

    /// # Errors
    ///
    /// Returns [`DataError::Sql`] on a database failure.
    pub async fn get(
        conn: &mut PgConnection,
        user_id: UserId,
    ) -> Result<Option<UserPreferences>, DataError> {
        let row = sqlx::query_as!(
            Row,
            r#"SELECT user_id, email_notifications, timezone, locale, store_ai_prompts, last_approval_email_at,
                      notification_switches, comment_digest, last_comment_digest_at,
                      setup_completed_at, checklist_dismissed, week_starts_on, work_days
               FROM user_preferences WHERE user_id = $1"#,
            user_id.as_uuid(),
        )
        .fetch_optional(&mut *conn)
        .await?;
        row.map(TryInto::try_into).transpose()
    }

    /// # Errors
    ///
    /// Returns [`DataError::NotFound`] if no preferences row exists for `user_id`,
    /// [`DataError::Sql`] otherwise.
    pub async fn update(
        conn: &mut PgConnection,
        user_id: UserId,
        email_notifications: bool,
        timezone: &str,
        store_ai_prompts: bool,
    ) -> Result<UserPreferences, DataError> {
        let row = sqlx::query_as!(
            Row,
            r#"UPDATE user_preferences
               SET email_notifications = $2, timezone = $3, store_ai_prompts = $4
               WHERE user_id = $1
               RETURNING user_id, email_notifications, timezone, locale, store_ai_prompts,
                         last_approval_email_at, notification_switches, comment_digest,
                         last_comment_digest_at, setup_completed_at, checklist_dismissed,
                         week_starts_on, work_days"#,
            user_id.as_uuid(),
            email_notifications,
            timezone,
            store_ai_prompts,
        )
        .fetch_optional(&mut *conn)
        .await?;
        row.ok_or(DataError::NotFound)?.try_into()
    }

    /// Sets only the user's locale.
    ///
    /// # Errors
    ///
    /// Returns [`DataError::NotFound`] if no preferences row exists for `user_id`,
    /// [`DataError::Sql`] otherwise.
    pub async fn set_locale(
        conn: &mut PgConnection,
        user_id: UserId,
        locale: &str,
    ) -> Result<UserPreferences, DataError> {
        let row = sqlx::query_as!(
            Row,
            r#"UPDATE user_preferences SET locale = $2
               WHERE user_id = $1
               RETURNING user_id, email_notifications, timezone, locale, store_ai_prompts,
                         last_approval_email_at, notification_switches, comment_digest,
                         last_comment_digest_at, setup_completed_at, checklist_dismissed,
                         week_starts_on, work_days"#,
            user_id.as_uuid(),
            locale,
        )
        .fetch_optional(&mut *conn)
        .await?;
        row.ok_or(DataError::NotFound)?.try_into()
    }

    /// Records when `user_id` (an admin) was last sent the coalesced approval email. Upserts:
    /// a user without a preferences row gets one with the column defaults, so the marker is
    /// never silently lost.
    ///
    /// # Errors
    ///
    /// Returns [`DataError::Sql`] on a database failure (including a foreign-key violation
    /// if `user_id` does not exist).
    pub async fn set_last_approval_email_at(
        conn: &mut PgConnection,
        user_id: UserId,
        at: DateTime<Utc>,
    ) -> Result<(), DataError> {
        sqlx::query!(
            r#"INSERT INTO user_preferences (user_id, last_approval_email_at)
               VALUES ($1, $2)
               ON CONFLICT (user_id) DO UPDATE SET last_approval_email_at = EXCLUDED.last_approval_email_at"#,
            user_id.as_uuid(),
            at,
        )
        .execute(&mut *conn)
        .await?;
        Ok(())
    }

    /// Applies the `Some` fields of `update`, creating the row with the column defaults when
    /// the user has none, and returns the result.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure (including a foreign-key violation if `user_id`
    /// does not exist).
    pub async fn upsert(
        conn: &mut PgConnection,
        user_id: UserId,
        update: &PreferencesUpdate,
    ) -> Result<UserPreferences, DataError> {
        let mut tx = conn.begin().await?;
        sqlx::query!(
            "INSERT INTO user_preferences (user_id) VALUES ($1) ON CONFLICT (user_id) DO NOTHING",
            user_id.as_uuid(),
        )
        .execute(&mut *tx)
        .await?;
        let stored = sqlx::query_scalar!(
            "SELECT notification_switches FROM user_preferences WHERE user_id = $1 FOR UPDATE",
            user_id.as_uuid(),
        )
        .fetch_one(&mut *tx)
        .await?;
        let switches = match &update.switches {
            None => None,
            Some(given) => {
                let mut merged: NotificationSwitches =
                    serde_json::from_value(stored).map_err(corrupt)?;
                for (kind, choice) in &given.0 {
                    if *choice == ChannelSwitch::default() {
                        merged.0.remove(kind);
                    } else {
                        merged.0.insert(*kind, *choice);
                    }
                }
                Some(serde_json::to_value(&merged).map_err(corrupt)?)
            }
        };
        let week_starts_on = update.week_starts_on.flatten().map(Weekday::name);
        let work_days = match &update.work_days {
            Some(Some(days)) => Some(
                days.iter()
                    .map(|day| day.name().to_owned())
                    .collect::<Vec<_>>(),
            ),
            Some(None) | None => None,
        };
        let row = sqlx::query_as!(
            Row,
            r#"UPDATE user_preferences
               SET locale = COALESCE($2, locale),
                   timezone = COALESCE($3, timezone, $4),
                   week_starts_on = CASE WHEN $5::bool THEN $6 ELSE week_starts_on END,
                   work_days = CASE WHEN $7::bool THEN $8 ELSE work_days END,
                   email_notifications = COALESCE($9, email_notifications),
                   notification_switches = COALESCE($10, notification_switches),
                   comment_digest = COALESCE($11, comment_digest),
                   store_ai_prompts = COALESCE($12, store_ai_prompts),
                   setup_completed_at = CASE WHEN $13::bool IS TRUE
                                             THEN COALESCE(setup_completed_at, now())
                                             ELSE setup_completed_at END,
                   checklist_dismissed = COALESCE($14, checklist_dismissed)
               WHERE user_id = $1
               RETURNING user_id, email_notifications, timezone, locale, store_ai_prompts,
                         last_approval_email_at, notification_switches, comment_digest,
                         last_comment_digest_at, setup_completed_at, checklist_dismissed,
                         week_starts_on, work_days"#,
            user_id.as_uuid(),
            update.locale.as_deref(),
            update.timezone.as_deref(),
            update.device_timezone.as_deref(),
            update.week_starts_on.is_some(),
            week_starts_on,
            update.work_days.is_some(),
            work_days.as_deref(),
            update.email_notifications,
            switches,
            update.comment_digest,
            update.store_ai_prompts,
            update.setup_completed,
            update.checklist_dismissed,
        )
        .fetch_one(&mut *tx)
        .await?;
        tx.commit().await?;
        row.try_into()
    }

    /// Records when `user_id` was last sent the comment digest. Upserts, like
    /// [`Self::set_last_approval_email_at`].
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure (including a foreign-key violation if `user_id`
    /// does not exist).
    pub async fn set_last_comment_digest_at(
        conn: &mut PgConnection,
        user_id: UserId,
        at: DateTime<Utc>,
    ) -> Result<(), DataError> {
        sqlx::query!(
            r#"INSERT INTO user_preferences (user_id, last_comment_digest_at)
               VALUES ($1, $2)
               ON CONFLICT (user_id) DO UPDATE SET last_comment_digest_at = EXCLUDED.last_comment_digest_at"#,
            user_id.as_uuid(),
            at,
        )
        .execute(&mut *conn)
        .await?;
        Ok(())
    }

    /// The active users with a verified email address who want the comment digest by email:
    /// the daily digest switch and the master email switch are both on. Ordered by user ID.
    ///
    /// The hourly digest run reads every such user and decides in Rust whose local hour it
    /// is. That is deliberate: the time zone rules live in `chrono-tz`, not the database, and
    /// the list is one short row per opted-in user, small for a deployment of this size.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn digest_candidates(
        conn: &mut PgConnection,
    ) -> Result<Vec<DigestCandidate>, DataError> {
        let rows = sqlx::query!(
            r#"SELECT p.user_id, COALESCE(p.timezone, 'UTC') AS "timezone!", p.last_comment_digest_at
               FROM user_preferences p JOIN users u ON u.id = p.user_id
               WHERE p.comment_digest AND p.email_notifications AND u.status = 'active'
                 AND u.email_verified AND u.email IS NOT NULL
               ORDER BY p.user_id"#
        )
        .fetch_all(&mut *conn)
        .await?;
        Ok(rows
            .into_iter()
            .map(|r| DigestCandidate {
                user_id: UserId::from(r.user_id),
                timezone: r.timezone,
                last_comment_digest_at: r.last_comment_digest_at,
            })
            .collect())
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    #[test]
    fn parse_day_reads_known_names() {
        assert_eq!(parse_day("monday").unwrap(), Weekday::Mo);
        assert_eq!(parse_day("sunday").unwrap(), Weekday::Su);
    }

    #[test]
    fn parse_day_rejects_a_corrupt_stored_name() {
        let err = parse_day("funday").unwrap_err();
        assert!(matches!(err, DataError::Sql(sqlx::Error::Decode(_))));
    }
}
