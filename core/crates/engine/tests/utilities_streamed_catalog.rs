#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::utilities::{
    CatalogItem, ToolItem, ToolKind, UtilityContext, UtilityEvent, UtilitySession,
};
use engine::{Base, Engine, EngineConfig, InputScheme};

fn fixture() -> (Engine, UtilitySession, UtilityContext) {
    (
        Engine::new(
            Base::from_tsv(engine::testkit::SAMPLE_TSV).unwrap(),
            EngineConfig::new(InputScheme::QuanPin),
        ),
        UtilitySession::new(),
        UtilityContext {
            now_ms: 0,
            target_token: 7,
            secure: false,
        },
    )
}
fn item(n: usize, text: &str) -> CatalogItem {
    CatalogItem {
        item: ToolItem {
            id: format!("p{n}"),
            label: format!("name{n}"),
            text: text.into(),
            kind: ToolKind::Phrase,
        },
        abbreviation: None,
        name: None,
    }
}
fn begin(
    s: &mut UtilitySession,
    e: &mut Engine,
    c: UtilityContext,
    id: u64,
    revision: u64,
    query: &str,
) {
    s.process(
        e,
        UtilityEvent::BeginCatalogSearch {
            search_id: id,
            catalog_revision: revision,
            query: query.into(),
        },
        c,
    );
}
#[test]
fn phrase_search_finds_match_after_first_batch_and_fills_only_requested_page() {
    let (mut e, mut s, c) = fixture();
    s.process(&mut e, UtilityEvent::Open(ToolKind::Phrase), c);
    begin(&mut s, &mut e, c, 1, 1, "needle");
    s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 1,
            items: (0..50).map(|n| item(n, "other")).collect(),
            complete: false,
        },
        c,
    );
    let result = s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 1,
            items: (50..70)
                .map(|n| item(n, if n == 69 { "needle" } else { "other" }))
                .collect(),
            complete: true,
        },
        c,
    );
    assert_eq!(result.utility.requested_item_ids, ["p69"]);
    assert!(result.utility.items.is_empty());
    let filled = s.process(
        &mut e,
        UtilityEvent::ReplaceCatalogItems {
            search_id: 1,
            catalog_revision: 1,
            items: vec![item(69, "needle").item],
        },
        c,
    );
    let token = filled.utility.items[0].token;
    begin(&mut s, &mut e, c, 2, 2, "other");
    assert!(
        s.process(&mut e, UtilityEvent::Select(token), c)
            .commit
            .is_none()
    );
    let stale = s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 1,
            items: vec![item(69, "needle")],
            complete: true,
        },
        c,
    );
    assert!(stale.utility.requested_item_ids.is_empty());
}
#[test]
fn phrase_catalog_ranking_paging_and_body_fill_preserve_order() {
    let (mut e, mut s, c) = fixture();
    s.process(&mut e, UtilityEvent::Open(ToolKind::Phrase), c);
    begin(&mut s, &mut e, c, 1, 1, "key");
    let mut entries: Vec<_> = (0..70).map(|n| item(n, "key body")).collect();
    entries[68].name = Some("key name".into());
    entries[69].abbreviation = Some("key".into());
    s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 1,
            items: entries[..50].to_vec(),
            complete: false,
        },
        c,
    );
    let first = s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 1,
            items: entries[50..].to_vec(),
            complete: true,
        },
        c,
    );
    assert_eq!(&first.utility.requested_item_ids[..3], ["p69", "p68", "p0"]);
    assert!(first.utility.has_more);
    let bodies = first
        .utility
        .requested_item_ids
        .iter()
        .rev()
        .map(|id| {
            entries
                .iter()
                .find(|v| &v.item.id == id)
                .unwrap()
                .item
                .clone()
        })
        .collect();
    let filled = s.process(
        &mut e,
        UtilityEvent::ReplaceCatalogItems {
            search_id: 1,
            catalog_revision: 1,
            items: bodies,
        },
        c,
    );
    assert_eq!(filled.utility.items[0].item.id, "p69");
    let old = filled.utility.items[0].token;
    let next = s.process(&mut e, UtilityEvent::Page(1), c);
    assert_eq!(next.utility.requested_item_ids.len(), 20);
    assert_eq!(next.utility.requested_item_ids[0], "p48");
    assert!(!next.utility.has_more);
    assert!(
        s.process(&mut e, UtilityEvent::Select(old), c)
            .commit
            .is_none()
    );
}

#[test]
fn catalog_limits_duplicates_and_context_changes_fail_closed() {
    let (mut e, mut s, c) = fixture();
    s.process(&mut e, UtilityEvent::Open(ToolKind::Phrase), c);
    begin(&mut s, &mut e, c, 1, 1, "");
    let invalid = s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 1,
            items: vec![item(0, "a"), item(0, "b")],
            complete: true,
        },
        c,
    );
    assert!(invalid.utility.requested_item_ids.is_empty());
    begin(&mut s, &mut e, c, 2, 1, "");
    for batch in 0..20 {
        s.process(
            &mut e,
            UtilityEvent::SearchCatalogBatch {
                search_id: 2,
                items: (batch * 50..batch * 50 + 50)
                    .map(|n| item(n, "body"))
                    .collect(),
                complete: batch == 19,
            },
            c,
        );
    }
    let ready = s.frame_snapshot();
    assert_eq!(ready.requested_item_ids.len(), 50);
    assert!(ready.has_more);
    // Duplicate completion must not destroy a completed search.
    let late = s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 2,
            items: vec![],
            complete: true,
        },
        c,
    );
    assert_eq!(late.utility.requested_item_ids, ready.requested_item_ids);
    begin(&mut s, &mut e, c, 3, 0, "stale revision");
    assert_eq!(s.frame_snapshot().query, "");
    s.process(&mut e, UtilityEvent::Search("changed".into()), c);
    let late = s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 2,
            items: vec![],
            complete: true,
        },
        c,
    );
    assert!(late.utility.requested_item_ids.is_empty());
    begin(&mut s, &mut e, c, 3, 2, "");
    let over = s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 3,
            items: (0..51).map(|n| item(n, "body")).collect(),
            complete: true,
        },
        c,
    );
    assert!(over.utility.notice.is_some());
    begin(&mut s, &mut e, c, 4, 2, "");
    s.process(&mut e, UtilityEvent::PrivacyChanged(true), c);
    assert!(
        s.process(
            &mut e,
            UtilityEvent::SearchCatalogBatch {
                search_id: 4,
                items: vec![item(1, "body")],
                complete: true
            },
            c
        )
        .utility
        .items
        .is_empty()
    );
    s.process(&mut e, UtilityEvent::Open(ToolKind::Clipboard), c);
    begin(&mut s, &mut e, c, 5, 1, "");
    let clipboard = |n| {
        let mut entry = item(n, "clip");
        entry.item.kind = ToolKind::Clipboard;
        entry
    };
    let over = s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 5,
            items: (0..21).map(clipboard).collect(),
            complete: true,
        },
        c,
    );
    assert!(over.utility.notice.is_some());
    begin(&mut s, &mut e, c, 6, 2, "");
    s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 6,
            items: (0..20).map(clipboard).collect(),
            complete: true,
        },
        c,
    );
    let filled = s.process(
        &mut e,
        UtilityEvent::ReplaceCatalogItems {
            search_id: 6,
            catalog_revision: 2,
            items: (0..20).map(|n| clipboard(n).item).collect(),
        },
        c,
    );
    assert_eq!(filled.utility.items.len(), 20);
    let token = filled.utility.items[0].token;
    let moved = UtilityContext {
        target_token: 8,
        ..c
    };
    assert!(
        s.process(&mut e, UtilityEvent::Select(token), moved)
            .commit
            .is_none()
    );
}

#[test]
fn catalog_commit_is_single_use_and_never_registers_learning() {
    let learner = engine::testkit::FakeLearner::default();
    let log = learner.log.clone();
    let (engine, mut s, c) = fixture();
    let mut e = engine.with_learner(Box::new(learner));
    s.process(&mut e, UtilityEvent::Open(ToolKind::Phrase), c);
    begin(&mut s, &mut e, c, 1, 1, "");
    s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 1,
            items: vec![item(0, "phrase")],
            complete: true,
        },
        c,
    );
    let filled = s.process(
        &mut e,
        UtilityEvent::ReplaceCatalogItems {
            search_id: 1,
            catalog_revision: 1,
            items: vec![item(0, "phrase").item],
        },
        c,
    );
    let token = filled.utility.items[0].token;
    let selected = s.process(&mut e, UtilityEvent::Select(token), c);
    let plan = selected.commit.unwrap();
    assert_eq!(plan.text, "phrase");
    assert!(selected.frame.usage.is_none());
    assert!(selected.frame.confirmed_expression.is_none());
    s.process(
        &mut e,
        UtilityEvent::CommitApplied {
            plan_id: plan.id,
            applied: true,
        },
        c,
    );
    assert!(
        s.process(&mut e, UtilityEvent::Select(token), c)
            .commit
            .is_none()
    );
    // A delayed duplicate fill must not resurrect a spent selection token.
    let duplicate = s.process(
        &mut e,
        UtilityEvent::ReplaceCatalogItems {
            search_id: 1,
            catalog_revision: 1,
            items: vec![item(0, "phrase").item],
        },
        c,
    );
    assert_eq!(duplicate.utility.items[0].token, token);
    assert!(log.commits().is_empty());
    assert!(!e.persist_hint());
}

#[test]
fn catalog_rejects_1001_records_and_rejects_old_revision_fills() {
    let (mut e, mut s, c) = fixture();
    s.process(&mut e, UtilityEvent::Open(ToolKind::Phrase), c);
    begin(&mut s, &mut e, c, 1, 1, "");
    for batch in 0..20 {
        s.process(
            &mut e,
            UtilityEvent::SearchCatalogBatch {
                search_id: 1,
                items: (batch * 50..batch * 50 + 50)
                    .map(|n| item(n, "body"))
                    .collect(),
                complete: false,
            },
            c,
        );
    }
    let over = s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 1,
            items: vec![item(1000, "body")],
            complete: true,
        },
        c,
    );
    assert!(over.utility.requested_item_ids.is_empty());
    assert!(over.utility.notice.is_some());
    begin(&mut s, &mut e, c, 2, 2, "");
    s.process(
        &mut e,
        UtilityEvent::SearchCatalogBatch {
            search_id: 2,
            items: vec![item(0, "new")],
            complete: true,
        },
        c,
    );
    let stale = s.process(
        &mut e,
        UtilityEvent::ReplaceCatalogItems {
            search_id: 1,
            catalog_revision: 1,
            items: vec![item(0, "old").item],
        },
        c,
    );
    assert!(stale.utility.items.is_empty());
    let wrong = s.process(
        &mut e,
        UtilityEvent::ReplaceCatalogItems {
            search_id: 2,
            catalog_revision: 2,
            items: vec![item(99, "wrong ID").item],
        },
        c,
    );
    assert!(wrong.utility.items.is_empty());
    let valid = s.process(
        &mut e,
        UtilityEvent::ReplaceCatalogItems {
            search_id: 2,
            catalog_revision: 2,
            items: vec![item(0, "new").item],
        },
        c,
    );
    assert_eq!(valid.utility.items[0].item.text, "new");
    let token = valid.utility.items[0].token;
    begin(&mut s, &mut e, c, 3, 3, "");
    assert!(
        s.process(&mut e, UtilityEvent::Select(token), c)
            .commit
            .is_none()
    );
}
