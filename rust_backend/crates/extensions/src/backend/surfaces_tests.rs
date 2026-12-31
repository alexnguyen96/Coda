use super::super::downloads::Fixture;
use super::*;

const ID: &str = "example.surfaces";
const METHODS: &str = "
    getBlocks(surface,context){
        if(surface==='menu')return null;
        if(context.long)return ['x'.repeat(600*1024)];
        note('blocks '+surface);
        return [{type:'text',text:context.title,when:undefined}];
    },
    onBlockTap(action,surface,context){
        if(action==='throw')throw Error('no such song');
        if(action==='stuck')while(true){}
        return {message:action+' on '+surface+' '+context.id};
    },
    onPlaybackEvent(event){note(event.type);},
    getPage(){return {title:'Page',html:'<p>'+(storage.get('told')||'')+'</p>'};},
    onPageMessage(message){storage.set('told',message.name);return {hello:message.name};},
    onSignIn(result){storage.set('told',result.url);return {message:'In'};},
    getWebPlayer(){return {address:'https://play.example.com/',script:'operate()'};},
    findWebPlayerSong(track){return track.name==='Known'?{id:'7'}:null;}";

fn fixture(capabilities: Value) -> Fixture {
    Fixture::new(&[(ID, json!({ "capabilities": capabilities }), METHODS)])
}

fn ask(fixture: &Fixture, hook: &str, arguments: Value) -> Result<Value, String> {
    fixture
        .backend
        .ask_extension_surface_json(ID, hook, &arguments.to_string(), None)
        .map(|raw| serde_json::from_str(&raw).unwrap())
}

#[test]
fn an_extension_adds_blocks_and_takes_their_taps() {
    let fixture = fixture(json!({"surfaces":["home","menu"]}));
    assert_eq!(
        ask(&fixture, "blocks", json!(["home", {"title":"Hi 🎵"}])).unwrap(),
        json!([{"type":"text","text":"Hi 🎵"}])
    );
    assert_eq!(
        ask(&fixture, "blocks", json!(["menu", {}])).unwrap(),
        Value::Null
    );
    assert_eq!(
        ask(&fixture, "tap", json!(["go", "home", {"id":7}])).unwrap(),
        json!({"message":"go on home 7"})
    );
    let error = ask(&fixture, "tap", json!(["throw", "home", {}])).unwrap_err();
    assert!(error.contains("no such song"), "{error}");
    let error = ask(&fixture, "blocks", json!(["home", {"long":true}])).unwrap_err();
    assert!(error.contains("too long"), "{error}");
    assert_eq!(fixture.notes(ID), json!(["blocks home"]));
}

#[test]
fn only_what_the_manifest_names_is_asked() {
    let offered = fixture(json!({"surfaces":["home"]}));
    for (hook, arguments) in [
        ("blocks", json!(["search", {}])),
        ("blocks", json!([])),
        ("tap", json!(["go", "search", {}])),
        ("playback", json!([{}])),
        ("page", json!([])),
        ("message", json!(["x"])),
        ("signIn", json!([{}])),
        ("player", json!([])),
        ("playerSong", json!([{}])),
        ("download", json!([])),
    ] {
        assert!(ask(&offered, hook, arguments).is_err(), "{hook}");
    }
    assert_eq!(offered.notes(ID), json!([]));
    offered.backend.set_enabled(ID, false).unwrap();
    assert!(ask(&offered, "blocks", json!(["home", {}])).is_err());
}

#[test]
fn events_and_a_page_share_the_storage_of_the_extension() {
    let fixture = fixture(json!({"playbackEvents":true,"page":true}));
    assert_eq!(
        ask(&fixture, "playback", json!([{"type":"start"}])).unwrap(),
        Value::Null
    );
    assert_eq!(fixture.notes(ID), json!(["start"]));
    assert_eq!(
        ask(&fixture, "message", json!([{"name":"Ada"}])).unwrap(),
        json!({"hello":"Ada"})
    );
    assert_eq!(
        ask(&fixture, "page", json!([])).unwrap(),
        json!({"title":"Page","html":"<p>Ada</p>"})
    );
}

#[test]
fn a_finished_sign_in_reaches_the_extension() {
    let fixture = fixture(json!({"webSignIn":true,"page":true}));
    assert_eq!(
        ask(&fixture, "signIn", json!([{"url":"example://done?code=1"}])).unwrap(),
        json!({"message":"In"})
    );
    assert_eq!(
        ask(&fixture, "page", json!([])).unwrap()["html"],
        "<p>example://done?code=1</p>"
    );
}

#[test]
fn a_web_player_comes_with_the_script_that_operates_it() {
    let fixture = fixture(json!({"webPlayer":true}));
    assert_eq!(
        ask(&fixture, "player", json!([])).unwrap(),
        json!({"address":"https://play.example.com/","script":"operate()"})
    );
    assert_eq!(
        ask(&fixture, "playerSong", json!([{"name":"Known"}])).unwrap(),
        json!({"id":"7"})
    );
    assert_eq!(
        ask(&fixture, "playerSong", json!([{"name":"Other"}])).unwrap(),
        Value::Null
    );
}

#[test]
fn leaving_a_page_stops_what_it_asked() {
    use mornye_core::cancellation::{CancellationDomain, CancellationRegistry};
    let fixture = fixture(json!({"surfaces":["home"]}));
    let registry = CancellationRegistry::new(CancellationDomain::ExtensionRequest);
    let lease = Arc::new(registry.acquire("page").unwrap());
    std::thread::scope(|scope| {
        scope.spawn(|| {
            std::thread::sleep(std::time::Duration::from_millis(200));
            registry.cancel("page").unwrap();
        });
        let error = fixture
            .backend
            .ask_extension_surface_json(ID, "tap", r#"["stuck","home",{}]"#, Some(lease))
            .unwrap_err();
        assert!(error.contains("cancelled"), "{error}");
    });
}

#[test]
fn the_included_extensions_hand_over_their_web_players() {
    let packages = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../assets/extensions")
        .read_dir()
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|kind| kind == "mornye-ext"));
    let directory = tempfile::tempdir().unwrap();
    let backend = Backend::new(
        &directory.path().join("sources"),
        &directory.path().join("data"),
        "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
        "99.0.0",
        crate::RuntimeLimits::default(),
    )
    .unwrap();
    let mut players = 0;
    for package in packages {
        backend.manager.install(&package).unwrap();
        let id = package.file_stem().unwrap().to_str().unwrap();
        backend.set_enabled(id, true).unwrap();
        let manifest = backend.manager.download_manifest(id).unwrap();
        if !manifest.has_capability("webPlayer") {
            continue;
        }
        players += 1;
        let raw = backend
            .ask_extension_surface_json(id, "player", "[]", None)
            .unwrap();
        let player: Value = serde_json::from_str(&raw).unwrap();
        let text = |name: &str| player[name].as_str().unwrap().to_owned();
        assert!(text("address").starts_with("https://"), "{id}");
        assert!(text("sign_in").starts_with("https://"), "{id}");
        assert!(text("script").contains("window.codaPlayer = {"), "{id}");
    }
    assert!(players > 0);
}
