//! Personal shelves (migration 0029).
//!
//! Shelves sync, and until now everything that syncs was visible to whoever the
//! library was shared with — so a private arrangement ("books I mean to
//! reread") turned up in other people's chip rows next to the collections the
//! library genuinely shares. `personal = 1` separates the two: the shelf is
//! still the owner's on every device they use, but no share reaches it.
//!
//! The default matters as much as the flag. A client that predates this sends
//! no `personal` field, and its shelves have to stay public — quietly hiding
//! shelves that people can already see would be a change nobody asked for.

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::json;
use tower::ServiceExt;
use vellum_server::{AppState, EventBus, RateLimiter, connect_db, router};

async fn app() -> axum::Router {
    let id = uuid::Uuid::new_v4();
    let path = std::env::temp_dir().join(format!("vellum_shelves_{id}.db"));
    let db = connect_db(path.to_str().unwrap()).await.unwrap();
    router(AppState {
        db,
        public_base_url: "http://test.local".into(),
        data_dir: std::env::temp_dir().join(format!("vellum_shelves_data_{id}")),
        http: reqwest::Client::new(),
        max_upload_bytes: 8 * 1024 * 1024,
        throttle: std::sync::Arc::default(),
        render_semaphore: std::sync::Arc::new(tokio::sync::Semaphore::new(1)),
        enrich_semaphore: std::sync::Arc::new(tokio::sync::Semaphore::new(1)),
        basic_cache: std::sync::Arc::default(),
        public_limiter: std::sync::Arc::new(RateLimiter::new(
            1000,
            std::time::Duration::from_secs(60),
        )),
        search_limiter: std::sync::Arc::new(RateLimiter::new(
            1000,
            std::time::Duration::from_secs(60),
        )),
        send_limiter: std::sync::Arc::new(RateLimiter::new(
            1000,
            std::time::Duration::from_secs(60),
        )),
        events: EventBus::new(),
        mailer: None,
        index_text: false,
        audit: false,
        text_notify: std::sync::Arc::new(tokio::sync::Notify::new()),
        tls_cert: None,
    })
}

async fn call(
    app: &axum::Router,
    method: &str,
    uri: &str,
    token: Option<&str>,
    body: Option<serde_json::Value>,
) -> (StatusCode, serde_json::Value) {
    let mut builder = Request::builder().method(method).uri(uri);
    if let Some(token) = token {
        builder = builder.header("authorization", format!("Bearer {token}"));
    }
    let request = match body {
        Some(json) => builder
            .header("content-type", "application/json")
            .body(Body::from(json.to_string()))
            .unwrap(),
        None => builder.body(Body::empty()).unwrap(),
    };
    let res = app.clone().oneshot(request).await.unwrap();
    let status = res.status();
    let bytes = axum::body::to_bytes(res.into_body(), usize::MAX)
        .await
        .unwrap();
    (
        status,
        serde_json::from_slice(&bytes).unwrap_or(serde_json::Value::Null),
    )
}

/// The master (who owns the shelves) and a second account the whole library is
/// shared with — an all-scope share is the only kind that reaches shelves.
async fn two_people(app: &axum::Router) -> (String, String) {
    let (_, body) = call(
        app,
        "POST",
        "/api/auth/register",
        None,
        Some(json!({
            "email": "owner@lib.test",
            "password": "a long enough passphrase",
            "display_name": "Owner",
        })),
    )
    .await;
    let owner = body["token"].as_str().unwrap().to_string();

    let (status, _) = call(
        app,
        "POST",
        "/api/users",
        Some(&owner),
        Some(json!({
            "email": "friend@lib.test",
            "password": "another good passphrase",
            "display_name": "Friend",
        })),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "creating the second account");
    let (_, login) = call(
        app,
        "POST",
        "/api/auth/login",
        None,
        Some(json!({
            "email": "friend@lib.test",
            "password": "another good passphrase",
        })),
    )
    .await;
    let friend = login["token"].as_str().unwrap().to_string();

    let (status, body) = call(
        app,
        "POST",
        "/api/shares",
        Some(&owner),
        Some(json!({
            "scope": "all",
            "grantee_email": "friend@lib.test",
            "permission": "viewer",
        })),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "sharing the library: {body}");
    (owner, friend)
}

async fn put_shelf(
    app: &axum::Router,
    token: &str,
    id: &str,
    name: &str,
    body: serde_json::Value,
) -> serde_json::Value {
    let (status, got) = call(app, "PUT", &format!("/api/shelves/{id}"), Some(token), {
        let mut b = body;
        b["name"] = json!(name);
        Some(b)
    })
    .await;
    assert_eq!(status, StatusCode::OK, "creating shelf {name}: {got}");
    got
}

async fn shelf_names(app: &axum::Router, token: &str) -> Vec<String> {
    let (status, body) = call(app, "GET", "/api/shelves", Some(token), None).await;
    assert_eq!(status, StatusCode::OK);
    body.as_array()
        .unwrap()
        .iter()
        .map(|s| s["name"].as_str().unwrap().to_string())
        .collect()
}

#[tokio::test]
async fn a_personal_shelf_is_the_owners_alone() {
    let app = app().await;
    let (owner, friend) = two_people(&app).await;

    put_shelf(&app, &owner, "s-public", "Cookbooks", json!({})).await;
    put_shelf(
        &app,
        &owner,
        "s-mine",
        "Reread",
        json!({ "personal": true }),
    )
    .await;

    let mine = shelf_names(&app, &owner).await;
    assert!(mine.contains(&"Cookbooks".to_string()));
    assert!(
        mine.contains(&"Reread".to_string()),
        "a personal shelf is still the owner's on every device they use"
    );

    let theirs = shelf_names(&app, &friend).await;
    assert_eq!(
        theirs,
        vec!["Cookbooks".to_string()],
        "the whole library is shared, but not the shelf kept back from it"
    );
}

#[tokio::test]
async fn a_shelf_with_no_flag_is_public() {
    // The compatibility case: an app built before 0029 sends `{name, book_ids}`
    // and nothing else. Its shelves were shared when they were made, and they
    // stay shared.
    let app = app().await;
    let (owner, friend) = two_people(&app).await;
    put_shelf(&app, &owner, "s-old", "From an old client", json!({})).await;

    let created = call(&app, "GET", "/api/shelves", Some(&owner), None)
        .await
        .1;
    assert_eq!(created[0]["personal"], false, "the flag is reported");
    assert_eq!(shelf_names(&app, &friend).await.len(), 1);
}

#[tokio::test]
async fn a_shelf_can_be_made_personal_later_and_public_again() {
    let app = app().await;
    let (owner, friend) = two_people(&app).await;
    put_shelf(&app, &owner, "s1", "Cookbooks", json!({})).await;
    assert_eq!(shelf_names(&app, &friend).await.len(), 1);

    // Withdrawing a shelf: it stops being visible without being deleted, so the
    // books on it are untouched and the owner keeps their arrangement.
    put_shelf(&app, &owner, "s1", "Cookbooks", json!({ "personal": true })).await;
    assert!(
        shelf_names(&app, &friend).await.is_empty(),
        "withdrawn from the share"
    );
    assert_eq!(
        shelf_names(&app, &owner).await.len(),
        1,
        "still the owner's"
    );

    put_shelf(
        &app,
        &owner,
        "s1",
        "Cookbooks",
        json!({ "personal": false }),
    )
    .await;
    assert_eq!(
        shelf_names(&app, &friend).await.len(),
        1,
        "and it can be shared again"
    );
}

#[tokio::test]
async fn flipping_only_the_flag_is_not_treated_as_a_no_op() {
    // Shelf upsert skips writes that would change nothing, comparing name,
    // order and membership. If `personal` were left out of that comparison,
    // making an existing shelf private would be silently discarded — the
    // failure mode is invisible, which is exactly why it is asserted.
    let app = app().await;
    let (owner, friend) = two_people(&app).await;
    put_shelf(&app, &owner, "s1", "Cookbooks", json!({})).await;
    put_shelf(&app, &owner, "s1", "Cookbooks", json!({ "personal": true })).await;
    assert!(shelf_names(&app, &friend).await.is_empty());
}

// ---- Smart shelves (migration 0049) ----------------------------------------
//
// A shelf with rules is worked out by each reader's own app, from things that
// are personal ("unread", a rating). So the server keeps the rules, hands them
// to their owner's devices alone, and never holds a list of books for them.

const RULES: &str = r#"{"v":1,"match":"all","rules":[{"rule":"status","is":["unread"]},{"rule":"from-2031","x":1}]}"#;

/// `GET /api/shelves` as an app that knows smart shelves asks it.
async fn smart_list(app: &axum::Router, token: &str, cursor: &str) -> Vec<serde_json::Value> {
    let uri = format!("/api/shelves?smart=1&cursor={cursor}");
    let (status, body) = call(app, "GET", &uri, Some(token), None).await;
    assert_eq!(status, StatusCode::OK);
    body["shelves"].as_array().unwrap().clone()
}

#[tokio::test]
async fn rules_come_back_exactly_as_they_were_sent() {
    let app = app().await;
    let (owner, _) = two_people(&app).await;
    put_shelf(&app, &owner, "s1", "To read", json!({ "rules": RULES })).await;

    let listed = smart_list(&app, &owner, "").await;
    assert_eq!(listed.len(), 1);
    assert_eq!(
        listed[0]["rules"], RULES,
        "a rule this server has never heard of is not its business"
    );

    // And a shelf filled by hand says so, rather than saying nothing: the key
    // is how an app knows this server understands rules at all.
    put_shelf(&app, &owner, "s2", "By hand", json!({})).await;
    let listed = smart_list(&app, &owner, "").await;
    let by_hand = listed.iter().find(|s| s["id"] == "s2").unwrap();
    assert!(by_hand.as_object().unwrap().contains_key("rules"));
    assert!(by_hand["rules"].is_null());
}

#[tokio::test]
async fn a_smart_shelf_reaches_nobody_but_its_owner() {
    let app = app().await;
    let (master, friend) = two_people(&app).await;

    // Whatever the push says about sharing, and whatever books it names.
    call(
        &app,
        "PUT",
        "/api/books/b1",
        Some(&master),
        Some(json!({ "title": "Dune" })),
    )
    .await;
    let made = put_shelf(
        &app,
        &master,
        "s1",
        "Unread",
        json!({ "rules": RULES, "personal": false, "book_ids": ["b1"] }),
    )
    .await;
    assert_eq!(made["personal"], true);
    assert_eq!(made["book_ids"], json!([]), "the server holds no matches");
    assert!(smart_list(&app, &friend, "").await.is_empty());

    // Not even a master sees somebody else's: their own app would fill it with
    // the master's reading, under the friend's name.
    put_shelf(&app, &friend, "s2", "Mine", json!({ "rules": RULES })).await;
    let masters: Vec<_> = smart_list(&app, &master, "").await;
    assert_eq!(masters.len(), 1);
    assert_eq!(masters[0]["id"], "s1");

    let (status, _) = call(
        &app,
        "PUT",
        "/api/shelves/s2",
        Some(&master),
        Some(json!({ "name": "Taken" })),
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn an_older_app_neither_sees_nor_spoils_a_smart_shelf() {
    let app = app().await;
    let (owner, _) = two_people(&app).await;
    put_shelf(&app, &owner, "s1", "To read", json!({ "rules": RULES })).await;

    // Listing the way every app before this did: no empty shelf turns up.
    assert!(shelf_names(&app, &owner).await.is_empty());
    let (_, body) = call(&app, "GET", "/api/shelves?cursor=", Some(&owner), None).await;
    assert!(body["shelves"].as_array().unwrap().is_empty());

    // And if one pushes the shelf anyway, without rules because it knows of
    // none, as an ordinary shared shelf with books on it: only the name takes.
    call(
        &app,
        "PUT",
        "/api/books/b1",
        Some(&owner),
        Some(json!({ "title": "Dune" })),
    )
    .await;
    put_shelf(
        &app,
        &owner,
        "s1",
        "Renamed",
        json!({ "personal": false, "book_ids": ["b1"] }),
    )
    .await;
    let listed = smart_list(&app, &owner, "").await;
    assert_eq!(listed[0]["name"], "Renamed");
    assert_eq!(listed[0]["rules"], RULES);
    assert_eq!(listed[0]["personal"], true);
    assert_eq!(listed[0]["book_ids"], json!([]));
}

#[tokio::test]
async fn an_app_that_just_learned_about_smart_shelves_catches_up() {
    // Its cursor is already past the shelf: it was made while the app was old.
    let app = app().await;
    let (owner, _) = two_people(&app).await;
    put_shelf(&app, &owner, "s1", "To read", json!({ "rules": RULES })).await;
    put_shelf(&app, &owner, "s2", "By hand", json!({})).await;

    let listed = smart_list(&app, &owner, "2999-01-01%2000:00:00").await;
    assert_eq!(listed.len(), 1, "the ordinary shelf is still a delta");
    assert_eq!(listed[0]["id"], "s1");
}

#[tokio::test]
async fn changing_only_the_rules_is_a_change() {
    let app = app().await;
    let (owner, _) = two_people(&app).await;
    put_shelf(&app, &owner, "s1", "To read", json!({ "rules": RULES })).await;
    let other = r#"{"v":1,"match":"any","rules":[]}"#;
    let got = put_shelf(&app, &owner, "s1", "To read", json!({ "rules": other })).await;
    assert_eq!(got["rules"], other);

    // Null is an answer, unlike silence: the shelf is filled by hand from now.
    let got = put_shelf(&app, &owner, "s1", "To read", json!({ "rules": null })).await;
    assert!(got["rules"].is_null());
}

#[tokio::test]
async fn rules_that_could_not_be_read_back_are_refused() {
    let app = app().await;
    let (owner, _) = two_people(&app).await;
    let long = format!(r#"{{"v":1,"x":"{}"}}"#, "a".repeat(70_000));
    for bad in ["", "unread", "[]", long.as_str()] {
        let (status, _) = call(
            &app,
            "PUT",
            "/api/shelves/s1",
            Some(&owner),
            Some(json!({ "name": "To read", "rules": bad })),
        )
        .await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{:.20}", bad);
    }
}

#[tokio::test]
async fn deleting_a_smart_shelf_leaves_a_tombstone() {
    let app = app().await;
    let (owner, _) = two_people(&app).await;
    put_shelf(&app, &owner, "s1", "To read", json!({ "rules": RULES })).await;
    let (status, _) = call(&app, "DELETE", "/api/shelves/s1", Some(&owner), None).await;
    assert_eq!(status, StatusCode::OK);
    assert!(smart_list(&app, &owner, "").await.is_empty());
    let (_, gone) = call(&app, "GET", "/api/deletions?kind=shelf", Some(&owner), None).await;
    assert_eq!(gone.as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn smart_shelves_are_advertised() {
    let app = app().await;
    let (_, body) = call(&app, "GET", "/api/capabilities", None, None).await;
    let features = body["features"].as_array().unwrap();
    assert!(features.contains(&json!("smart_shelves")));
}
