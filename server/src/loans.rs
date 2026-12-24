//! Loan history (plan 5 #4, third and last of the trio): a copy's loans now
//! sync like copies rather than living only on one device. Append-mostly —
//! the point is preserving history, so a loan is deleted only via its copy's
//! `ON DELETE CASCADE` (see `physical_copies::delete`); `DELETE /{id}` exists
//! for completeness (removing exactly one loan record) but no app code path
//! calls it today.

use axum::Json;
use axum::extract::{Path, Query, State};
use serde::{Deserialize, Serialize};

use crate::AppState;
use crate::access::loan_access;
use crate::auth::AuthUser;
use crate::books::{access_predicate, bind_changed_since, changed_since, tag_passes_on_book};
use crate::error::{AppError, AppResult};

#[derive(Serialize, sqlx::FromRow)]
pub struct LoanDto {
    pub id: String,
    pub copy_id: String,
    pub borrower: String,
    pub loaned_at: String,
    pub returned_at: Option<String>,
    pub updated_at: String,
    /// When the book is due back, or null for "no agreed date" — which is a
    /// normal arrangement, not missing data (plan 5 #27).
    pub due_at: Option<String>,
    pub borrower_contact: Option<String>,
    pub notes: Option<String>,
    pub reminder_sent_at: Option<String>,
    /// Whether this loan may send due-date reminders (migration 0037). True
    /// unless someone said otherwise for this loan in particular — a book lent
    /// across the kitchen table needs no email.
    pub remind: bool,
}

const LOAN_COLUMNS: &str = "id, copy_id, borrower, loaned_at, returned_at, updated_at, \
     due_at, borrower_contact, notes, reminder_sent_at, remind";

/// The same list qualified with `l.`, for the list query — which joins
/// `physical_copy`, and that table has a `notes` column too, so an unqualified
/// list is ambiguous SQL (caught immediately by the loan tests).
const LOAN_COLUMNS_ALIASED: &str = "l.id, l.copy_id, l.borrower, l.loaned_at, l.returned_at, \
     l.updated_at, l.due_at, l.borrower_contact, l.notes, l.reminder_sent_at, l.remind";

#[derive(Deserialize)]
pub struct LoanInput {
    /// Which copy this loan is for. Only meaningful at creation; [`upsert`]
    /// rejects a push that tries to move an existing loan to a different
    /// copy, same reasoning as `CopyInput::book_id`.
    pub copy_id: String,
    pub borrower: String,
    /// When the loan started. A loan can predate this device's first sync
    /// (lent before the app ever connected to a server), so — unlike
    /// `created_at` elsewhere — this must come from the client, not default
    /// to "now" at creation. Immutable after that, same as `copy_id`.
    pub loaned_at: String,
    pub returned_at: Option<String>,
    /// The pushing client's sync clock, same LWW convention as `CopyInput`.
    #[serde(default)]
    pub updated_at: Option<String>,
    /// Due date, contact and notes (plan 5 #27). Unlike `copy_id`/`loaned_at`
    /// these are editable for the life of the loan — a return date gets pushed
    /// back, a phone number gets filled in later.
    #[serde(default)]
    pub due_at: Option<String>,
    #[serde(default)]
    pub borrower_contact: Option<String>,
    #[serde(default)]
    pub notes: Option<String>,
    #[serde(default)]
    pub reminder_sent_at: Option<String>,
    /// Whether this loan sends due-date reminders.
    ///
    /// **Absent means "nothing to say", not "yes"** — the same rule this
    /// struct's `updated_at` follows. A client from before migration 0037
    /// sends no opinion, and reading that as yes let an ordinary edit from an
    /// old device switch reminders back on for a loan somebody had switched
    /// them off for, on every device. A new loan with no opinion still gets
    /// the column default, which is on.
    #[serde(default)]
    pub remind: Option<bool>,
}

/// Loans of copies the caller can see, joined through `access_predicate()` on
/// the parent book (via `physical_copy`) — a loan has no share/ownership of
/// its own, same reasoning as `physical_copies::visible_copies`.
async fn visible_loans(
    state: &AppState,
    user: &AuthUser,
    updated_since: Option<&str>,
) -> AppResult<Vec<LoanDto>> {
    let filter = if updated_since.is_some() {
        changed_since("l.updated_at")
    } else {
        String::new()
    };
    let sql = format!(
        "SELECT {LOAN_COLUMNS_ALIASED} \
         FROM loan l \
         JOIN physical_copy pc ON pc.id = l.copy_id \
         JOIN book b ON b.id = pc.book_id \
         WHERE {} {filter} ORDER BY l.id",
        access_predicate()
    );
    let mut query = sqlx::query_as::<_, LoanDto>(sqlx::AssertSqlSafe(sql.as_str()))
        .bind(&user.id)
        .bind(user.is_master)
        .bind(&user.id);
    if let Some(ts) = updated_since {
        query = bind_changed_since(query, user, ts);
    }
    Ok(query.fetch_all(&state.db).await?)
}

/// Query params: same `cursor`-presence convention as `physical_copies::list`.
#[derive(Deserialize)]
pub struct ListQuery {
    pub cursor: Option<String>,
}

pub async fn list(
    State(state): State<AppState>,
    user: AuthUser,
    Query(q): Query<ListQuery>,
) -> AppResult<Json<serde_json::Value>> {
    let since = q.cursor.as_deref().map(str::trim).filter(|c| !c.is_empty());
    let loans = visible_loans(&state, &user, since).await?;

    if q.cursor.is_some() {
        let server_now: String = sqlx::query_scalar("SELECT datetime('now')")
            .fetch_one(&state.db)
            .await?;
        Ok(Json(serde_json::json!({
            "server_now": server_now,
            "loans": loans,
        })))
    } else {
        Ok(Json(serde_json::to_value(loans)?))
    }
}

/// One row per physical copy the caller can see, with whoever currently has it.
///
/// The sync endpoints are shaped for sync: [`list`] returns bare loans, and a
/// loan says only which *copy* it is for. The console needs the question a
/// person actually asks — "who has my books, and what is free to lend?" — which
/// is a copy-shaped question, including copies nobody has borrowed. Hence a
/// left join, and hence a view of its own rather than making the app's sync
/// payload carry titles it already knows.
#[derive(Serialize, sqlx::FromRow)]
pub struct CopyLoanDto {
    pub copy_id: String,
    pub book_id: String,
    pub book_title: String,
    pub location: Option<String>,
    /// Null when the copy is on the shelf — the free copies are the point of
    /// the view, not an absence to filter out.
    pub loan_id: Option<String>,
    pub borrower: Option<String>,
    pub loaned_at: Option<String>,
    pub due_at: Option<String>,
    /// Whether this caller may lend or return this copy, so the console can
    /// show a reader the state without offering buttons that would 403.
    pub can_edit: bool,
}

/// `GET /api/loans/overview`
pub async fn overview(
    State(state): State<AppState>,
    user: AuthUser,
) -> AppResult<Json<Vec<CopyLoanDto>>> {
    // `can_edit` says the same thing as `access::book_access` returning
    // `Editor` — owner, master, or a share whose permission is 'editor' — but
    // as SQL, because calling it per row would be a query per copy.
    let can_edit = concat!(
        "( b.owner_id = ? \
            OR ? = 1 \
            OR EXISTS ( \
                SELECT 1 FROM share s WHERE s.grantee_id = ? AND s.permission = 'editor' AND ( \
                    (s.scope = 'all'   AND s.owner_id = b.owner_id) OR \
                    (s.scope = 'book'  AND s.scope_id = b.id) OR \
                    (s.scope = 'group' AND ",
        tag_passes_on_book!(),
        ") )) )"
    );
    let sql = format!(
        "SELECT pc.id AS copy_id, pc.book_id, b.title AS book_title, pc.location, \
                l.id AS loan_id, l.borrower, l.loaned_at, l.due_at, \
                {can_edit} AS can_edit \
         FROM physical_copy pc \
         JOIN book b ON b.id = pc.book_id \
         LEFT JOIN loan l ON l.copy_id = pc.id AND l.returned_at IS NULL \
         WHERE {} \
         ORDER BY b.title, pc.id",
        access_predicate()
    );
    // Bind order follows the SQL text: the SELECT list is read before WHERE.
    let rows = sqlx::query_as::<_, CopyLoanDto>(sqlx::AssertSqlSafe(sql.as_str()))
        .bind(&user.id)
        .bind(user.is_master)
        .bind(&user.id)
        .bind(&user.id)
        .bind(user.is_master)
        .bind(&user.id)
        .fetch_all(&state.db)
        .await?;
    Ok(Json(rows))
}

/// Upsert a loan at a caller-chosen id: creates it (requires editor access to
/// `copy_id`'s book) if absent, otherwise updates it (requires editor access
/// to the loan, i.e. to its copy's book — see `access::loan_access`).
pub async fn upsert(
    State(state): State<AppState>,
    user: AuthUser,
    Path(id): Path<String>,
    Json(input): Json<LoanInput>,
) -> AppResult<Json<LoanDto>> {
    crate::ids::check("loan", &id)?;
    if input.borrower.trim().is_empty() {
        return Err(AppError::BadRequest("borrower is required".into()));
    }
    let existing: Option<(String, String)> =
        sqlx::query_as("SELECT copy_id, updated_at FROM loan WHERE id = ?")
            .bind(&id)
            .fetch_optional(&state.db)
            .await?;

    let is_update = match &existing {
        Some((stored_copy_id, stored_updated_at)) => {
            if &input.copy_id != stored_copy_id {
                return Err(AppError::BadRequest(
                    "a loan cannot change which copy it belongs to".into(),
                ));
            }
            if !loan_access(&state, &user, &id).await?.can_edit() {
                return Err(AppError::Forbidden(
                    "you have read-only access to this loan".into(),
                ));
            }
            if let Some(incoming) = input.updated_at.as_deref()
                && incoming <= stored_updated_at.as_str()
            {
                return fetch_loan(&state, &id).await;
            }
            true
        }
        None => {
            let book_id: Option<String> =
                sqlx::query_scalar("SELECT book_id FROM physical_copy WHERE id = ?")
                    .bind(&input.copy_id)
                    .fetch_optional(&state.db)
                    .await?;
            let Some(book_id) = book_id else {
                return Err(AppError::BadRequest("no such physical copy".into()));
            };
            if !crate::access::book_access(&state, &user, &book_id)
                .await?
                .can_edit()
            {
                return Err(AppError::Forbidden(
                    "you have read-only access to this book".into(),
                ));
            }
            false
        }
    };

    // One copy, one borrower (migration 0028). The unique index is the actual
    // rule; this check exists so the answer is "that copy is already lent out"
    // rather than a 500 with a constraint name in it. A returning loan is
    // always allowed — closing one is how the copy becomes free again.
    if input.returned_at.is_none() {
        let clash: Option<String> = sqlx::query_scalar(
            "SELECT borrower FROM loan \
             WHERE copy_id = ? AND returned_at IS NULL AND id <> ?",
        )
        .bind(&input.copy_id)
        .bind(&id)
        .fetch_optional(&state.db)
        .await?;
        if let Some(borrower) = clash {
            return Err(AppError::Conflict(format!(
                "that copy is already lent to {borrower} — mark it returned first"
            )));
        }
    }

    // Whether the arrangement itself changed, which is what makes an already
    // sent reminder stale — see the delete below.
    let mut due_changed = !is_update;
    // No-op guard, same reasoning as physical_copies::upsert.
    if is_update {
        let current = fetch_loan(&state, &id).await?.0;
        due_changed = current.due_at != input.due_at;
        let tombstoned: bool = sqlx::query_scalar(
            "SELECT EXISTS(SELECT 1 FROM deletion WHERE entity_id = ? AND kind = 'loan')",
        )
        .bind(&id)
        .fetch_one(&state.db)
        .await?;
        // The guard has to know about every editable field, or a push that only
        // moves the due date would be silently dropped (the same trap #17's
        // series edit hit).
        if current.borrower == input.borrower.trim()
            && current.returned_at == input.returned_at
            && current.due_at == input.due_at
            && current.borrower_contact == input.borrower_contact
            && current.notes == input.notes
            && current.reminder_sent_at == input.reminder_sent_at
            && input.remind.is_none_or(|remind| current.remind == remind)
            && !tombstoned
        {
            return Ok(Json(current));
        }
    }

    let mut tx = crate::write_tx(&state.db).await?;
    if is_update {
        sqlx::query(
            "UPDATE loan SET borrower = ?, returned_at = ?, due_at = ?, \
                borrower_contact = ?, notes = ?, reminder_sent_at = ?, \
                remind = COALESCE(?, remind), updated_at = datetime('now') \
             WHERE id = ?",
        )
        .bind(input.borrower.trim())
        .bind(&input.returned_at)
        .bind(&input.due_at)
        .bind(&input.borrower_contact)
        .bind(&input.notes)
        .bind(&input.reminder_sent_at)
        .bind(input.remind)
        .bind(&id)
        .execute(&mut *tx)
        .await?;
    } else {
        sqlx::query(
            "INSERT INTO loan (id, copy_id, borrower, loaned_at, returned_at, \
                due_at, borrower_contact, notes, reminder_sent_at, remind) \
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(?, 1))",
        )
        .bind(&id)
        .bind(&input.copy_id)
        .bind(input.borrower.trim())
        .bind(&input.loaned_at)
        .bind(&input.returned_at)
        .bind(&input.due_at)
        .bind(&input.borrower_contact)
        .bind(&input.notes)
        .bind(&input.reminder_sent_at)
        .bind(input.remind)
        .execute(&mut *tx)
        .await?;
    }
    // A due date that moved is a different arrangement: whatever was already
    // said about the old one should be sayable about the new. Clearing the
    // record here is the whole reason reminders are rows rather than a counter
    // (migration 0037).
    if due_changed {
        sqlx::query("DELETE FROM loan_reminder WHERE loan_id = ?")
            .bind(&id)
            .execute(&mut *tx)
            .await?;
    }
    sqlx::query("DELETE FROM deletion WHERE entity_id = ? AND kind = 'loan'")
        .bind(&id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;

    crate::events::publish(&state, "loan", &id, "upsert");
    fetch_loan(&state, &id).await
}

/// Delete — restricted to the loan's copy's book's owner or the master, same
/// as `physical_copies::delete`. Exists for completeness (removing exactly
/// one loan record); no app code path calls this today, since a copy delete
/// cascades its loans instead (see the module doc comment).
pub async fn delete(
    State(state): State<AppState>,
    user: AuthUser,
    Path(id): Path<String>,
) -> AppResult<Json<serde_json::Value>> {
    let owner: Option<Option<String>> = sqlx::query_scalar(
        "SELECT b.owner_id FROM loan l \
         JOIN physical_copy pc ON pc.id = l.copy_id \
         JOIN book b ON b.id = pc.book_id \
         WHERE l.id = ?",
    )
    .bind(&id)
    .fetch_optional(&state.db)
    .await?;
    let Some(owner_id) = owner else {
        return Err(AppError::NotFound("loan not found".into()));
    };
    if !user.is_master && owner_id.as_deref() != Some(user.id.as_str()) {
        return Err(AppError::Forbidden(
            "only the book's owner may delete this loan".into(),
        ));
    }

    let mut tx = crate::write_tx(&state.db).await?;
    sqlx::query(
        "INSERT OR REPLACE INTO deletion (entity_id, owner_id, kind) VALUES (?, ?, 'loan')",
    )
    .bind(&id)
    .bind(&owner_id)
    .execute(&mut *tx)
    .await?;
    sqlx::query("DELETE FROM loan WHERE id = ?")
        .bind(&id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;

    crate::events::publish(&state, "loan", &id, "delete");
    Ok(Json(serde_json::json!({ "deleted": id })))
}

async fn fetch_loan(state: &AppState, id: &str) -> AppResult<Json<LoanDto>> {
    let loan = sqlx::query_as::<_, LoanDto>(sqlx::AssertSqlSafe(format!(
        "SELECT {LOAN_COLUMNS} FROM loan WHERE id = ?"
    )))
    .bind(id)
    .fetch_optional(&state.db)
    .await?
    .ok_or_else(|| AppError::NotFound("loan not found".into()))?;
    Ok(Json(loan))
}
