#![allow(clippy::unwrap_used, clippy::expect_used)]

use engine::utilities::{ToolKind, UtilityContext, UtilityEvent, UtilitySession};
use engine::{Base, Engine, EngineConfig, InputScheme};

#[test]
fn emoji_search_pages_are_rust_owned_and_old_tokens_cannot_commit() {
    let mut engine = Engine::new(
        Base::from_tsv(engine::testkit::SAMPLE_TSV).unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    );
    let mut session = UtilitySession::new();
    let context = UtilityContext {
        now_ms: 0,
        target_token: 7,
        secure: false,
    };
    let mut resource = engine::EMOJI_SEARCH_RESOURCE_HEADER.to_owned();
    for n in 0..55 {
        resource.push_str(&format!("\ne{n:03}\temoji\t笑{n}\tsmile{n}\txiao\t😀{n}"));
    }
    resource.push_str("\ns000\tarrow\t右箭头\tright arrow\tyoujiantou\t→");
    session.process(
        &mut engine,
        UtilityEvent::LoadEmojiSearch(resource),
        context,
    );
    session.process(&mut engine, UtilityEvent::Open(ToolKind::Emoji), context);
    let first = session.process(&mut engine, UtilityEvent::Search("xiao".into()), context);
    assert_eq!(first.utility.items.len(), 50);
    assert!(first.utility.has_more);
    let old = first.utility.items[0].token;
    let next = session.process(&mut engine, UtilityEvent::Page(1), context);
    assert_eq!(next.utility.items.len(), 5);
    assert!(!next.utility.has_more);
    assert!(
        session
            .process(&mut engine, UtilityEvent::Select(old), context)
            .commit
            .is_none()
    );
    session.process(&mut engine, UtilityEvent::Open(ToolKind::Symbol), context);
    let symbol = session.process(
        &mut engine,
        UtilityEvent::Search("youjiantou".into()),
        context,
    );
    assert_eq!(symbol.utility.items.len(), 1);
    assert_eq!(symbol.utility.items[0].item.text, "→");
    let selected = session.process(
        &mut engine,
        UtilityEvent::Select(symbol.utility.items[0].token),
        context,
    );
    assert_eq!(selected.commit.unwrap().text, "→");
}
