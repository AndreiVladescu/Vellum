//! Migrations run against a database that **has rows in it**.
//!
//! Every other test here starts from an empty file, and that blindness shipped
//! a broken migration: SQLite rejects a non-constant `DEFAULT` on
//! `ALTER TABLE ... ADD COLUMN`, but *only when the table already has rows*. So
//! `DEFAULT (datetime('now'))` in migration 0023 passed the whole suite and
//! failed on the first real server, which had an account in it.
//!
//! An empty database exercises the schema. Only a populated one exercises the
//! *migration*, which is a different thing and the one users actually run.

use sqlx::Row;
use sqlx::sqlite::SqlitePoolOptions;
use vellum_server::connect_db;

/// Applies migrations up to and including `through`, so rows can be inserted
/// into the schema as it stood before the migration under test.
async fn migrate_partially(path: &str, through: i64) -> sqlx::SqlitePool {
    let pool = SqlitePoolOptions::new()
        .connect(&format!("sqlite://{path}?mode=rwc"))
        .await
        .unwrap();
    let migrator = sqlx::migrate!("./migrations");
    for migration in migrator.iter() {
        if migration.version > through {
            break;
        }
        // Mirrors what the real migrator does, including recording it, so the
        // remaining migrations run normally afterwards.
        sqlx::query(migration.sql.clone())
            .execute(&pool)
            .await
            .unwrap_or_else(|e| panic!("setup migration {}: {e}", migration.version));
    }
    // Record what we applied, so `connect_db`'s migrator picks up where we
    // stopped rather than trying to re-run it.
    sqlx::query(
        "CREATE TABLE IF NOT EXISTS _sqlx_migrations (\
            version BIGINT PRIMARY KEY, description TEXT NOT NULL, \
            installed_on TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP, \
            success BOOLEAN NOT NULL, checksum BLOB NOT NULL, \
            execution_time BIGINT NOT NULL)",
    )
    .execute(&pool)
    .await
    .unwrap();
    for migration in migrator.iter() {
        if migration.version > through {
            break;
        }
        sqlx::query(
            "INSERT INTO _sqlx_migrations \
             (version, description, success, checksum, execution_time) \
             VALUES (?, ?, 1, ?, 0)",
        )
        .bind(migration.version)
        .bind(migration.description.as_ref())
        .bind(migration.checksum.as_ref())
        .execute(&pool)
        .await
        .unwrap();
    }
    pool
}

/// A database that stops just before the personal-data migration, holding the
/// rows that make it fail: an account, a book, a copy, a loan.
#[tokio::test]
async fn a_populated_database_upgrades_to_the_latest_schema() {
    let path = std::env::temp_dir().join(format!("vellum_popmig_{}.db", uuid::Uuid::new_v4()));
    let path = path.to_str().unwrap().to_string();

    {
        let pool = migrate_partially(&path, 22).await;
        sqlx::query(
            "INSERT INTO app_user (id, email, display_name, password_hash, is_master) \
             VALUES ('u1', 'someone@lib.test', 'Someone', 'x', 1)",
        )
        .execute(&pool)
        .await
        .unwrap();
        sqlx::query(
            "INSERT INTO book (id, title, updated_at) VALUES ('b1', 'Dune', datetime('now'))",
        )
        .execute(&pool)
        .await
        .unwrap();
        sqlx::query(
            "INSERT INTO physical_copy (id, book_id, updated_at) \
             VALUES ('c1', 'b1', datetime('now'))",
        )
        .execute(&pool)
        .await
        .unwrap();
        // Three *open* loans on the one copy — the state 0028 makes impossible,
        // and which therefore has to survive being made impossible. A real
        // database can hold this: nothing checked before 0028, so lending an
        // already-lent copy simply inserted.
        for (id, borrower, day) in [
            ("l1", "A friend", "2026-01-01 10:00:00"),
            ("l2", "Another friend", "2026-02-01 10:00:00"),
            ("l3", "Whoever has it now", "2026-03-01 10:00:00"),
        ] {
            sqlx::query(
                "INSERT INTO loan (id, copy_id, borrower, loaned_at, updated_at) \
                 VALUES (?, 'c1', ?, ?, datetime('now'))",
            )
            .bind(id)
            .bind(borrower)
            .bind(day)
            .execute(&pool)
            .await
            .unwrap();
        }

        // And two shares saying the same thing, which 0032 has to clean up
        // before it can add its unique index — the state every server that ever
        // double-clicked "Grant" is in.
        sqlx::query(
            "INSERT INTO app_user (id, email, display_name, password_hash, is_master) \
             VALUES ('u2', 'ana@lib.test', 'Ana', 'x', 0)",
        )
        .execute(&pool)
        .await
        .unwrap();
        for (id, permission) in [("sh1", "viewer"), ("sh2", "editor")] {
            sqlx::query(
                "INSERT INTO share (id, owner_id, grantee_id, scope, scope_id, permission) \
                 VALUES (?, 'u1', 'u2', 'all', NULL, ?)",
            )
            .bind(id)
            .bind(permission)
            .execute(&pool)
            .await
            .unwrap();
        }
        // Tombstones under the old key, so 0025's table rebuild has rows to
        // carry across rather than migrating an empty table.
        for (id, kind) in [("gone-1", "book"), ("gone-2", "shelf")] {
            sqlx::query(
                "INSERT INTO deletion (book_id, owner_id, kind, deleted_at) \
                 VALUES (?, 'u1', ?, datetime('now'))",
            )
            .bind(id)
            .bind(kind)
            .execute(&pool)
            .await
            .unwrap();
        }
        pool.close().await;
    }

    // The whole point: this is what `cargo run` does on a real server.
    let db = connect_db(&path)
        .await
        .expect("a database with rows in it must migrate");

    // The rows survived.
    let books: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM book")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(books, 1, "the library survived the upgrade");

    // 0028's backfill: the history is all still there, but only the most recent
    // loan is still open, and the earlier two were closed when the next one
    // started rather than at some invented date.
    let loans: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM loan")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(loans, 3, "no loan was deleted to satisfy the index");
    let open: Vec<String> =
        sqlx::query_scalar("SELECT id FROM loan WHERE returned_at IS NULL ORDER BY id")
            .fetch_all(&db)
            .await
            .unwrap();
    assert_eq!(open, vec!["l3".to_string()], "one copy, one open loan");
    let closed: Vec<(String, String)> = sqlx::query_as(
        "SELECT id, returned_at FROM loan WHERE returned_at IS NOT NULL ORDER BY id",
    )
    .fetch_all(&db)
    .await
    .unwrap();
    assert_eq!(
        closed,
        vec![
            ("l1".to_string(), "2026-02-01 10:00:00".to_string()),
            ("l2".to_string(), "2026-03-01 10:00:00".to_string()),
        ],
        "each closed when the next lend began, not when the last one did"
    );
    let second_loan = sqlx::query(
        "INSERT INTO loan (id, copy_id, borrower, loaned_at, updated_at) \
         VALUES ('l4', 'c1', 'Someone else', datetime('now'), datetime('now'))",
    )
    .execute(&db)
    .await;
    assert!(second_loan.is_err(), "a copy cannot be lent twice at once");

    // 0032's dedupe: one share left, and it is the editor one — the permission
    // that was already deciding access.
    let shares: Vec<(String, String)> =
        sqlx::query_as("SELECT id, permission FROM share ORDER BY id")
            .fetch_all(&db)
            .await
            .unwrap();
    assert_eq!(shares, vec![("sh2".to_string(), "editor".to_string())]);
    let duplicate = sqlx::query(
        "INSERT INTO share (id, owner_id, grantee_id, scope, scope_id, permission) \
         VALUES ('sh3', 'u1', 'u2', 'all', NULL, 'viewer')",
    )
    .execute(&db)
    .await;
    assert!(
        duplicate.is_err(),
        "the same person cannot be granted the same thing twice"
    );

    // And the column that broke it is present, populated, and not the epoch —
    // the backfill ran rather than leaving the placeholder behind.
    let row = sqlx::query("SELECT profile_updated_at FROM app_user WHERE id = 'u1'")
        .fetch_one(&db)
        .await
        .unwrap();
    let stamp: String = row.get(0);
    assert!(
        stamp.as_str() > "2000-01-01",
        "existing accounts are backfilled, not left at the placeholder: {stamp}"
    );

    // 0025 rebuilds `deletion` around a (kind, entity_id) key. A rebuild that
    // loses rows would silently resurrect everything anyone had deleted.
    let kept: Vec<(String, String, Option<String>)> =
        sqlx::query_as("SELECT entity_id, kind, owner_id FROM deletion ORDER BY entity_id")
            .fetch_all(&db)
            .await
            .unwrap();
    assert_eq!(
        kept,
        vec![
            ("gone-1".into(), "book".into(), Some("u1".into())),
            ("gone-2".into(), "shelf".into(), Some("u1".into())),
        ],
        "the tombstones came through the rebuild intact"
    );

    let _ = std::fs::remove_file(&path);
}

/// 0038 adds the rating to rows that already exist. Their rating must come out
/// *unknown* (no rating clock) rather than "unrated", and each row must be handed to the
/// devices again so they can publish the ratings they hold.
#[tokio::test]
async fn existing_statuses_gain_an_unknown_rating_and_are_redelivered() {
    let path = std::env::temp_dir().join(format!("vellum_popmig_{}.db", uuid::Uuid::new_v4()));
    let path = path.to_str().unwrap().to_string();
    {
        let pool = migrate_partially(&path, 37).await;
        for sql in [
            "INSERT INTO app_user (id, email, display_name, password_hash, is_master) \
             VALUES ('u1', 'someone@lib.test', 'Someone', 'x', 1)",
            "INSERT INTO book (id, title, updated_at) VALUES ('b1', 'Dune', datetime('now'))",
            "INSERT INTO book_status (user_id, book_id, status, read_count, updated_at, synced_at) \
             VALUES ('u1', 'b1', 'finished', 1, '2026-08-20 10:00:00', '2026-08-20 10:00:00')",
        ] {
            sqlx::query(sql).execute(&pool).await.unwrap();
        }
        pool.close().await;
    }

    let db = connect_db(&path)
        .await
        .expect("a database with statuses in it must migrate");
    let row = sqlx::query(
        "SELECT status, rating_updated_at, status_inferred, updated_at, synced_at \
         FROM book_status",
    )
    .fetch_one(&db)
    .await
    .unwrap();
    assert_eq!(row.get::<String, _>(0), "finished");
    assert_eq!(
        row.get::<Option<String>, _>(1),
        None,
        "an undated rating: unknown, not unrated"
    );
    assert_eq!(
        row.get::<i64, _>(2),
        0,
        "nothing was inferred before it could be"
    );
    assert_eq!(
        row.get::<String, _>(3),
        "2026-08-20 10:00:00",
        "the reader's own clock is untouched"
    );
    assert!(
        row.get::<String, _>(4).as_str() > "2026-08-20 10:00:00",
        "re-stamped so every device pulls it once more"
    );
    let _ = std::fs::remove_file(&path);
}

/// 0043 adds the audio columns to `book_file` and `reading_progress`, both of
/// which a real server has rows in. Existing rows must come out as text files
/// and text positions: every new column null.
#[tokio::test]
async fn existing_files_and_positions_upgrade_to_audiobooks() {
    let path = std::env::temp_dir().join(format!("vellum_popmig_{}.db", uuid::Uuid::new_v4()));
    let path = path.to_str().unwrap().to_string();
    {
        let pool = migrate_partially(&path, 42).await;
        for sql in [
            "INSERT INTO app_user (id, email, display_name, password_hash, is_master) \
             VALUES ('u1', 'someone@lib.test', 'Someone', 'x', 1)",
            "INSERT INTO book (id, title, updated_at) VALUES ('b1', 'Dune', datetime('now'))",
            "INSERT INTO book_file (id, book_id, format, path, size_bytes, sha256) \
             VALUES ('f1', 'b1', 'epub', 'f1.epub', 10, 'abc')",
            "INSERT INTO reading_progress (book_id, user_id, device_id, progress, page, unit, \
             updated_at) VALUES ('b1', 'u1', 'd1', 0.5, 12, 'chapter', '2026-11-01 10:00:00')",
        ] {
            sqlx::query(sql).execute(&pool).await.unwrap();
        }
        pool.close().await;
    }

    let db = connect_db(&path)
        .await
        .expect("a database with files and positions in it must migrate");
    let file = sqlx::query("SELECT format, duration_ms, track, label, narrator FROM book_file")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(file.get::<String, _>(0), "epub");
    assert_eq!(file.get::<Option<i64>, _>(1), None);
    assert_eq!(file.get::<Option<i64>, _>(2), None);
    assert_eq!(file.get::<Option<String>, _>(3), None);
    assert_eq!(file.get::<Option<String>, _>(4), None);
    let pos = sqlx::query("SELECT page, audio_position, audio_duration FROM reading_progress")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(pos.get::<i64, _>(0), 12, "the text position is untouched");
    assert_eq!(pos.get::<Option<f64>, _>(1), None);
    assert_eq!(pos.get::<Option<f64>, _>(2), None);
    let _ = std::fs::remove_file(&path);
}

/// 0039 adds a table, not columns — but it hangs off `app_user`, so it is
/// checked against a server that already has accounts: they come through
/// with no app passwords, and can be given one, which goes when they do.
#[tokio::test]
async fn existing_accounts_upgrade_to_app_passwords() {
    let path = std::env::temp_dir().join(format!("vellum_popmig_{}.db", uuid::Uuid::new_v4()));
    let path = path.to_str().unwrap().to_string();
    {
        let pool = migrate_partially(&path, 38).await;
        for sql in [
            "INSERT INTO app_user (id, email, display_name, password_hash, is_master) \
             VALUES ('u1', 'someone@lib.test', 'Someone', 'x', 1)",
            "INSERT INTO app_user (id, email, display_name, password_hash, is_master) \
             VALUES ('u2', 'ana@lib.test', 'Ana', 'x', 0)",
            "INSERT INTO session (token_hash, user_id, expires_at) \
             VALUES ('h', 'u1', datetime('now', '+1 day'))",
        ] {
            sqlx::query(sql).execute(&pool).await.unwrap();
        }
        pool.close().await;
    }

    let db = connect_db(&path)
        .await
        .expect("a database with accounts in it must migrate");
    let none: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM app_password")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(none, 0);
    let sessions: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM session")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(sessions, 1, "existing sign-ins are untouched");

    sqlx::query(
        "INSERT INTO app_password (id, user_id, label, prefix, secret_hash) \
         VALUES ('a1', 'u2', 'Kobo', 'abcd', 'hash')",
    )
    .execute(&db)
    .await
    .unwrap();
    let created: Option<String> =
        sqlx::query_scalar("SELECT created_at FROM app_password WHERE id = 'a1'")
            .fetch_one(&db)
            .await
            .unwrap();
    assert!(created.is_some(), "created_at defaults on insert");
    sqlx::query("DELETE FROM app_user WHERE id = 'u2'")
        .execute(&db)
        .await
        .unwrap();
    let left: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM app_password")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(left, 0, "an account's app passwords go with it");
    let _ = std::fs::remove_file(&path);
}

/// 0040 adds tables only, hanging off `app_user`: existing accounts come
/// through with two-factor off and their sessions intact, can turn it on, and
/// take all of it with them when they go.
#[tokio::test]
async fn existing_accounts_upgrade_to_two_factor() {
    let path = std::env::temp_dir().join(format!("vellum_popmig_{}.db", uuid::Uuid::new_v4()));
    let path = path.to_str().unwrap().to_string();
    {
        let pool = migrate_partially(&path, 39).await;
        for sql in [
            "INSERT INTO app_user (id, email, display_name, password_hash, is_master) \
             VALUES ('u1', 'someone@lib.test', 'Someone', 'x', 1)",
            "INSERT INTO app_user (id, email, display_name, password_hash, is_master) \
             VALUES ('u2', 'ana@lib.test', 'Ana', 'x', 0)",
            "INSERT INTO session (token_hash, user_id, expires_at) \
             VALUES ('h', 'u2', datetime('now', '+1 day'))",
            "INSERT INTO app_password (id, user_id, label, prefix, secret_hash) \
             VALUES ('a1', 'u2', 'Kobo', 'abcd', 'hash')",
        ] {
            sqlx::query(sql).execute(&pool).await.unwrap();
        }
        pool.close().await;
    }

    let db = connect_db(&path)
        .await
        .expect("a database with accounts in it must migrate");
    let on: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM user_totp")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(on, 0, "nobody has two-factor until they turn it on");
    let sessions: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM session")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(sessions, 1, "existing sign-ins are untouched");

    for sql in [
        "INSERT INTO user_totp (user_id, secret) VALUES ('u2', 'JBSWY3DPEHPK3PXP')",
        "INSERT INTO totp_recovery_code (user_id, code_hash) VALUES ('u2', 'c1')",
        "INSERT INTO login_challenge (token_hash, user_id, expires_at) \
         VALUES ('t', 'u2', datetime('now', '+5 minutes'))",
    ] {
        sqlx::query(sql).execute(&db).await.unwrap();
    }
    let (enabled_at, last_step, created_at): (Option<String>, i64, Option<String>) =
        sqlx::query_as("SELECT enabled_at, last_step, created_at FROM user_totp")
            .fetch_one(&db)
            .await
            .unwrap();
    assert!(enabled_at.is_none(), "a new secret starts pending");
    assert_eq!(last_step, 0);
    assert!(created_at.is_some());

    sqlx::query("DELETE FROM app_user WHERE id = 'u2'")
        .execute(&db)
        .await
        .unwrap();
    for sql in [
        "SELECT COUNT(*) FROM user_totp",
        "SELECT COUNT(*) FROM totp_recovery_code",
        "SELECT COUNT(*) FROM login_challenge",
    ] {
        let left: i64 = sqlx::query_scalar(sql).fetch_one(&db).await.unwrap();
        assert_eq!(left, 0, "{sql}: rows go with the account");
    }
    let _ = std::fs::remove_file(&path);
}

/// A known, deliberate exception, and the only one.
///
/// `0010` carries the same mistake and cannot be fixed: it is applied on every
/// existing server, and sqlx validates migration checksums — editing it would
/// make every one of them refuse to start. That is a certain harm traded for an
/// unlikely one, since it only bites a server upgrading from *before* migration
/// 10 that already has loans, and any server that old passed it long ago.
const KNOWN_EXCEPTIONS: &[&str] = &["0010_sync_loans.sql"];

/// The general form, so this can't come back in a *future* migration either:
/// no `ADD COLUMN` may carry a parenthesised (non-constant) default.
///
/// A source check rather than a behavioural one, because the behaviour only
/// shows up when the table happens to be non-empty — which is exactly the
/// condition that made this ship.
#[test]
fn no_migration_adds_a_column_with_a_non_constant_default() {
    let mut offenders = Vec::new();
    for entry in std::fs::read_dir("migrations").unwrap() {
        let path = entry.unwrap().path();
        if path.extension().and_then(|e| e.to_str()) != Some("sql") {
            continue;
        }
        let name = path.file_name().unwrap().to_string_lossy().to_string();
        if KNOWN_EXCEPTIONS.contains(&name.as_str()) {
            continue;
        }
        let sql = std::fs::read_to_string(&path).unwrap();
        // Statement by statement, with comments stripped: the explanation of
        // this very rule contains the pattern it forbids.
        for statement in sql.split(';') {
            let code: String = statement
                .lines()
                .filter(|l| !l.trim_start().starts_with("--"))
                .collect::<Vec<_>>()
                .join(" ")
                .to_uppercase();
            if code.contains("ADD COLUMN") && code.contains("DEFAULT (") {
                offenders.push(format!("{}: {}", path.display(), code.trim()));
            }
        }
    }
    assert!(
        offenders.is_empty(),
        "SQLite rejects these on any table that already has rows — use a \
         constant default and a backfilling UPDATE:\n{}",
        offenders.join("\n")
    );
}

/// 0044 adds `kind` (with a constant default) and two nullable columns to
/// `reading_session`, which a real server has rows in. Every existing sitting
/// must come out as reading, with its pages untouched.
#[tokio::test]
async fn existing_sittings_upgrade_to_reading_sittings() {
    let path = std::env::temp_dir().join(format!("vellum_popmig_{}.db", uuid::Uuid::new_v4()));
    let path = path.to_str().unwrap().to_string();
    {
        let pool = migrate_partially(&path, 43).await;
        for sql in [
            "INSERT INTO app_user (id, email, display_name, password_hash, is_master) \
             VALUES ('u1', 'someone@lib.test', 'Someone', 'x', 1)",
            "INSERT INTO book (id, title, updated_at) VALUES ('b1', 'Dune', datetime('now'))",
            "INSERT INTO reading_session (id, user_id, book_id, started_at, ended_at, \
             start_page, end_page) VALUES ('s1', 'u1', 'b1', '2026-11-01 10:00:00', \
             '2026-11-01 10:30:00', 3, 20)",
        ] {
            sqlx::query(sql).execute(&pool).await.unwrap();
        }
        pool.close().await;
    }

    let db = connect_db(&path)
        .await
        .expect("a database with sittings in it must migrate");
    let row = sqlx::query("SELECT kind, start_second, end_second, end_page FROM reading_session")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(row.get::<String, _>(0), "read");
    assert_eq!(row.get::<Option<i64>, _>(1), None);
    assert_eq!(row.get::<Option<i64>, _>(2), None);
    assert_eq!(row.get::<i64, _>(3), 20);
    let _ = std::fs::remove_file(&path);
}

/// 0045 adds `koreader_send_position` with a constant default of 0: an app
/// password made before it keeps doing what its owner was told it does —
/// KOReader gets back only what KOReader sent — until they switch it on.
#[tokio::test]
async fn existing_koreader_app_passwords_keep_not_sending_vellums_position() {
    let path = std::env::temp_dir().join(format!("vellum_popmig_{}.db", uuid::Uuid::new_v4()));
    let path = path.to_str().unwrap().to_string();
    {
        let pool = migrate_partially(&path, 44).await;
        for sql in [
            "INSERT INTO app_user (id, email, display_name, password_hash, is_master) \
             VALUES ('u1', 'someone@lib.test', 'Someone', 'x', 1)",
            "INSERT INTO app_password (id, user_id, label, prefix, secret_hash) \
             VALUES ('a1', 'u1', 'KOReader', 'abcd', 'hash')",
            "INSERT INTO koreader_key (key_hash, app_password_id) VALUES ('k', 'a1')",
        ] {
            sqlx::query(sql).execute(&pool).await.unwrap();
        }
        pool.close().await;
    }

    let db = connect_db(&path)
        .await
        .expect("a database with app passwords in it must migrate");
    let send: i64 = sqlx::query_scalar("SELECT koreader_send_position FROM app_password")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(send, 0);
    let keys: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM koreader_key")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(keys, 1, "its KOReader key still works");
    let _ = std::fs::remove_file(&path);
}

/// 0046 stamps tag entries, and the ones that exist get the time of the upgrade:
/// the next pull sends those books once more, to the devices that missed them.
#[tokio::test]
async fn existing_tag_entries_are_stamped_with_the_upgrade() {
    let path = std::env::temp_dir().join(format!("vellum_popmig_{}.db", uuid::Uuid::new_v4()));
    let path = path.to_str().unwrap().to_string();
    {
        let pool = migrate_partially(&path, 45).await;
        for sql in [
            "INSERT INTO app_user (id, email, display_name, password_hash, is_master) \
             VALUES ('u1', 'someone@lib.test', 'Someone', 'x', 1)",
            "INSERT INTO book (id, title, updated_at) VALUES ('b1', 'Dune', '2026-01-01 00:00:00')",
            "INSERT INTO book_group (id, name, owner_id) VALUES ('g1', 'Travel', 'u1')",
            "INSERT INTO book_group_item (group_id, book_id) VALUES ('g1', 'b1')",
        ] {
            sqlx::query(sql).execute(&pool).await.unwrap();
        }
        pool.close().await;
    }

    let db = connect_db(&path)
        .await
        .expect("a database with tags in it must migrate");
    let recent: bool =
        sqlx::query_scalar("SELECT added_at >= datetime('now', '-1 hour') FROM book_group_item")
            .fetch_one(&db)
            .await
            .unwrap();
    assert!(recent);
    let book: String = sqlx::query_scalar("SELECT updated_at FROM book")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(book, "2026-01-01 00:00:00", "the book's own clock stays");
    let _ = std::fs::remove_file(&path);
}

/// 0047 queues the EPUBs already indexed, whose text was read incompletely.
#[tokio::test]
async fn existing_epub_text_is_queued_again_and_pdf_text_is_not() {
    let path = std::env::temp_dir().join(format!("vellum_popmig_{}.db", uuid::Uuid::new_v4()));
    let path = path.to_str().unwrap().to_string();
    {
        let pool = migrate_partially(&path, 46).await;
        for sql in [
            "INSERT INTO book (id, title) VALUES ('b1', 'Dune')",
            "INSERT INTO book_file (id, book_id, format, path, size_bytes, sha256) VALUES \
             ('f1', 'b1', 'epub', 'f1.epub', 10, 'abc'), ('f2', 'b1', 'pdf', 'f2.pdf', 10, 'def')",
            "INSERT INTO book_text (file_id, book_id, status) VALUES \
             ('f1', 'b1', 'ok'), ('f2', 'b1', 'ok')",
        ] {
            sqlx::query(sql).execute(&pool).await.unwrap();
        }
        pool.close().await;
    }

    let db = connect_db(&path)
        .await
        .expect("a database with indexed text must migrate");
    let statuses: Vec<(String, String)> =
        sqlx::query_as("SELECT file_id, status FROM book_text ORDER BY file_id")
            .fetch_all(&db)
            .await
            .unwrap();
    assert_eq!(
        statuses,
        [("f1".into(), "pending".into()), ("f2".into(), "ok".into())]
    );
    let _ = std::fs::remove_file(&path);
}

/// 0050 gives the books that are already there no language, which is "nobody
/// has said" and not "none".
#[tokio::test]
async fn existing_books_have_no_language_yet() {
    let path = std::env::temp_dir().join(format!("vellum_popmig_{}.db", uuid::Uuid::new_v4()));
    let path = path.to_str().unwrap().to_string();
    {
        let pool = migrate_partially(&path, 49).await;
        sqlx::query(
            "INSERT INTO book (id, title, updated_at) VALUES ('b1', 'Dune', '2026-01-01 00:00:00')",
        )
        .execute(&pool)
        .await
        .unwrap();
        pool.close().await;
    }

    let db = connect_db(&path).await.expect("must migrate");
    let book: (Option<String>, String) =
        sqlx::query_as("SELECT language, updated_at FROM book WHERE id = 'b1'")
            .fetch_one(&db)
            .await
            .unwrap();
    assert_eq!(book, (None, "2026-01-01 00:00:00".into()));
    let _ = std::fs::remove_file(&path);
}

/// 0049 adds the rules column to shelves that already hold books: every one of
/// them stays a shelf filled by hand, with its books on it.
#[tokio::test]
async fn existing_shelves_stay_filled_by_hand() {
    let path = std::env::temp_dir().join(format!("vellum_popmig_{}.db", uuid::Uuid::new_v4()));
    let path = path.to_str().unwrap().to_string();
    {
        let pool = migrate_partially(&path, 47).await;
        for sql in [
            "INSERT INTO app_user (id, email, display_name, password_hash, is_master) \
             VALUES ('u1', 'someone@lib.test', 'Someone', 'x', 1)",
            "INSERT INTO book (id, title, updated_at) VALUES ('b1', 'Dune', datetime('now'))",
            "INSERT INTO shelf (id, owner_id, name) VALUES ('s1', 'u1', 'Favourites')",
            "INSERT INTO shelf_book (shelf_id, book_id, position) VALUES ('s1', 'b1', 0)",
        ] {
            sqlx::query(sql).execute(&pool).await.unwrap();
        }
        pool.close().await;
    }

    let db = connect_db(&path).await.expect("must migrate");
    let shelf: (String, Option<String>, bool) =
        sqlx::query_as("SELECT name, rules, personal FROM shelf WHERE id = 's1'")
            .fetch_one(&db)
            .await
            .unwrap();
    assert_eq!(shelf, ("Favourites".to_string(), None, false));
    let books: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM shelf_book")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(books, 1);
}
