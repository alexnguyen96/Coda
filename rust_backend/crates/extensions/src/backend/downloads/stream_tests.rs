//! Which extension is asked for a song's audio address, in what order, and
//! what interrupts it. `stream_answer_tests` covers the answers themselves.

use super::*;
use crate::RuntimeLimits;
use mornye_core::cancellation::{CancellationDomain, CancellationRegistry};

pub(in crate::backend) struct Fixture {
    pub backend: Backend,
    _directory: tempfile::TempDir,
}

impl Fixture {
    /// Each extension is `(id, manifest fields, methods)`. The methods can use
    /// `note(name)` and `mode()`, which all VMs of an extension share.
    pub fn new(extensions: &[(&str, Value, &str)]) -> Self {
        let directory = tempfile::tempdir().unwrap();
        let sources = directory.path().join("sources");
        for (id, fields, methods) in extensions {
            let root = sources.join(id);
            std::fs::create_dir_all(&root).unwrap();
            let mut manifest = json!({
                "name":id,"displayName":format!("Shown {id}"),"version":"1",
                "description":"Generic stream fixture","type":["metadata_provider"],
                "capabilities":{"streaming":true},
                "permissions":{"storage":true,"network":["media.example.invalid"]}
            });
            for (key, value) in fields.as_object().into_iter().flatten() {
                manifest[key] = value.clone();
            }
            std::fs::write(root.join("manifest.json"), manifest.to_string()).unwrap();
            std::fs::write(
                root.join("index.js"),
                format!(
                    "const note=name=>{{
                        storage.set('notes',(storage.get('notes')||[]).concat([name]));
                        log.info('noted '+name);
                    }};
                    const mode=()=>storage.get('mode')||'';
                    const answer=(id,extra)=>Object.assign(
                        {{url:'https://media.example.invalid/'+id,title:'Signal',artist:'Band'}},extra);
                    let count=0;
                    registerExtension({{
                        count(){{return ++count;}},
                        notes(){{return storage.get('notes')||[];}},
                        setMode(value){{storage.set('mode',value);}},
                        {methods}
                    }});"
                ),
            )
            .unwrap();
        }
        let backend = Backend::new(
            &sources,
            &directory.path().join("data"),
            "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
            "1",
            RuntimeLimits::default(),
        )
        .unwrap();
        backend
            .environment()
            .log_buffer()
            .set_enabled(true)
            .unwrap();
        backend.load_all().unwrap();
        for (id, ..) in extensions {
            backend.set_enabled(id, true).unwrap();
        }
        Self {
            backend,
            _directory: directory,
        }
    }

    pub fn resolve(&self, fields: Value) -> Value {
        self.resolve_with(fields, None)
    }

    pub fn resolve_with(&self, fields: Value, lease: Option<Arc<RequestLease>>) -> Value {
        let mut request = json!({
            "track_name":"Signal","artist_name":"Band","duration_ms":200_000,"use_fallback":true
        });
        for (key, value) in fields.as_object().unwrap() {
            request[key] = value.clone();
        }
        let raw = self
            .backend
            .resolve_stream_by_strategy_json(&request.to_string(), lease)
            .unwrap();
        serde_json::from_str(&raw).unwrap()
    }

    pub fn call(&self, id: &str, method: &str, arguments: &Value) -> Value {
        let raw = self
            .backend
            .call(id, method, &arguments.to_string(), None, 5000)
            .unwrap();
        serde_json::from_str(&raw).unwrap()
    }

    pub fn notes(&self, id: &str) -> Value {
        self.call(id, "notes", &json!([]))
    }

    /// Reads the app's log, because the extension's primary VM may be busy.
    fn wait_for(&self, note: &str) {
        let start = Instant::now();
        while !self
            .backend
            .environment()
            .log_buffer()
            .all()
            .unwrap()
            .contains(&format!("noted {note}"))
        {
            assert!(start.elapsed() < Duration::from_secs(10), "no {note}");
            std::thread::sleep(Duration::from_millis(5));
        }
    }
}

/// Finds every song by search, under an id that names the extension's answer.
pub(super) const MATCHES: &str = "
    checkAvailability(isrc,title,artist,options){
        note('check');return {available:true,track_id:'found'};
    },
    resolveStream(id,quality,options){note('resolve '+id);return answer(id);}";

fn attempts(reply: &Value) -> Vec<&str> {
    reply["attempts"]
        .as_array()
        .unwrap()
        .iter()
        .map(|attempt| text(attempt, "provider"))
        .collect()
}

#[test]
fn only_an_enabled_extension_with_the_capability_is_asked() {
    let fixture = Fixture::new(&[(
        "example.files",
        json!({"type":["download_provider"],"capabilities":{}}),
        MATCHES,
    )]);
    for fields in [
        json!({"service":"example.files"}),
        json!({"service":"example.files","use_fallback":false}),
        json!({"source":"example.files","spotify_id":"own"}),
        json!({}),
    ] {
        let reply = fixture.resolve(fields);
        assert_eq!(reply["success"], false);
        assert_eq!(reply["error_type"], "no_stream_provider");
        assert_eq!(reply["attempts"], json!([]));
    }
    assert_eq!(fixture.notes("example.files"), json!([]));

    let fixture = Fixture::new(&[("example.off", json!({}), MATCHES)]);
    fixture.backend.set_enabled("example.off", false).unwrap();
    assert_eq!(
        fixture.resolve(json!({}))["error_type"],
        "no_stream_provider"
    );
}

#[test]
fn a_song_of_the_extension_itself_plays_by_its_own_id_without_a_search() {
    let own = "checkAvailability(){note('check');return {available:false};},
        resolveStream(id){note('resolve '+id);
            return answer(id,{title:'Another name',artist:'Someone',duration_ms:20000});}";
    let fixture = Fixture::new(&[
        ("example.chosen", json!({}), MATCHES),
        ("example.owner", json!({}), own),
    ]);
    fixture
        .backend
        .set_fallback_providers(Some(vec!["example.chosen".into()]))
        .unwrap();
    for (service, fallback) in [
        ("example.chosen", true),
        ("example.owner", false),
        ("", false),
    ] {
        let reply = fixture.resolve(json!({
            "source":"example.owner","spotify_id":"own/id#1","service":service,
            "use_fallback":fallback
        }));
        assert_eq!(reply["success"], true, "{reply}");
        assert_eq!(reply["provider"], "example.owner");
        assert_eq!(reply["provider_name"], "Shown example.owner");
        assert_eq!(reply["track_id"], "own/id#1");
        assert_eq!(reply["attempts"], json!([]));
    }
    assert_eq!(fixture.notes("example.chosen"), json!([]));
    assert_eq!(
        fixture.notes("example.owner"),
        json!(["resolve own/id#1", "resolve own/id#1", "resolve own/id#1"])
    );
    // Only an id of another service: the source has to search as well.
    let reply = fixture.resolve(json!({"source":"example.owner","deezer_id":"7"}));
    assert_eq!(reply["provider"], "example.chosen");
}

#[test]
fn a_pinned_provider_is_the_only_one_asked() {
    let refuses = "checkAvailability(){note('check');return {available:false,reason:'No match'};}";
    let fixture = Fixture::new(&[
        ("example.owner", json!({}), MATCHES),
        ("example.pinned", json!({}), refuses),
    ]);
    let reply = fixture.resolve(json!({
        "source":"example.owner","spotify_id":"own","service":"example.pinned",
        "use_fallback":false
    }));
    assert_eq!(reply["success"], false);
    assert_eq!(reply["error_type"], "not_found");
    assert_eq!(reply["provider"], "example.pinned");
    assert_eq!(
        reply["attempts"],
        json!([{"provider":"example.pinned","reason":"No match"}])
    );
    assert_eq!(fixture.notes("example.owner"), json!([]));

    // A pinned extension that is not there is not replaced by another one.
    let reply = fixture.resolve(json!({"service":"example.gone","use_fallback":false}));
    assert_eq!(reply["error_type"], "not_found");
    assert_eq!(fixture.notes("example.owner"), json!([]));
}

#[test]
fn fallback_follows_the_saved_order_and_reports_who_failed() {
    let throws = "checkAvailability(){return {available:true,track_id:'a'};},
        resolveStream(){note('resolve');throw new Error('HTTP 500');}";
    let files = json!({"type":["download_provider"]});
    let fixture = Fixture::new(&[
        ("example.a", files.clone(), throws),
        ("example.b", files.clone(), throws),
        ("example.c", files, throws),
        ("example.only-streams", json!({}), MATCHES),
    ]);
    let backend = &fixture.backend;
    backend
        .set_provider_priority("download", vec!["example.c".into(), "example.b".into()])
        .unwrap();
    // The saved fallback list can only name download extensions.
    backend
        .set_fallback_providers(Some(vec!["example.b".into(), "example.c".into()]))
        .unwrap();
    let reply = fixture.resolve(json!({"service":"example.a"}));
    assert_eq!(reply["success"], true, "{reply}");
    assert_eq!(reply["provider"], "example.only-streams");
    assert_eq!(reply["track_id"], "found");
    assert_eq!(attempts(&reply), ["example.a", "example.c", "example.b"]);
    assert_eq!(reply["attempts"][0]["reason"], "Error: HTTP 500");
    assert_eq!(
        attempts(&fixture.resolve(json!({}))),
        ["example.c", "example.b"]
    );
    // The provider that rejected the file on the device is not asked again.
    assert_eq!(
        attempts(&fixture.resolve(json!({"duration_retry_exclude":["example.c"]}))),
        ["example.b"]
    );

    // What only streams leaves the order of downloads alone.
    for (selected, fallback, expected) in [
        (
            "example.a",
            true,
            &["example.a", "example.c", "example.b"][..],
        ),
        ("", true, &["example.c", "example.b"]),
        ("example.b", false, &["example.b"]),
    ] {
        assert_eq!(
            backend
                .provider_order(ProviderKind::Download, selected, fallback)
                .unwrap(),
            expected
        );
    }
    assert!(!backend.fallback_allowed("example.a").unwrap());
}

#[test]
fn a_failed_own_song_is_searched_elsewhere_unless_the_source_forbids_it() {
    let owner = "checkAvailability(){note('check');
            return {available:true,track_id:'own',skip_fallback:mode()==='strict'};},
        resolveStream(id){note('resolve '+id);return null;}";
    let fixture = Fixture::new(&[
        ("example.other", json!({}), MATCHES),
        ("example.owner", json!({}), owner),
    ]);
    let request = json!({
        "source":"example.owner","spotify_id":"own","service":"example.other","isrc":"AABBC0000001"
    });
    let reply = fixture.resolve(request.clone());
    assert_eq!(reply["provider"], "example.other", "{reply}");
    assert_eq!(attempts(&reply), ["example.owner"]);
    assert_eq!(
        fixture.notes("example.owner"),
        json!(["resolve own", "check"])
    );

    fixture.call("example.owner", "setMode", &json!(["strict"]));
    let reply = fixture.resolve(request);
    assert_eq!(reply["success"], false, "{reply}");
    assert!(text(&reply, "error").contains("Fallback stopped by example.owner"));
    // The id that already gave no audio is not resolved a second time.
    assert_eq!(attempts(&reply), ["example.owner"]);
    assert_eq!(
        fixture.notes("example.owner"),
        json!(["resolve own", "check", "resolve own", "check"])
    );
    assert_eq!(
        fixture.notes("example.other"),
        json!(["check", "resolve found"])
    );
}

#[test]
fn verification_rate_limits_and_own_accounts_end_the_search_as_for_downloads() {
    let first = "checkAvailability(){
            if(mode()==='verify')throw new Error('verification_required');
            return {available:true,track_id:'a'};},
        resolveStream(){
            if(mode()==='limited')throw new Error('HTTP 429');
            throw new Error(mode());}";
    let account = json!({"capabilities":{"streaming":true,
        "accountDownloadMode":{"setting":"accountMode","value":"personal"}}});
    let second = "checkAvailability(){note('check');return {available:false,reason:'No match'};}";
    let fixture = Fixture::new(&[
        ("example.first", account, first),
        ("example.second", json!({}), second),
    ]);
    let resolve = |mode: &str, service: &str| {
        fixture.call("example.first", "setMode", &json!([mode]));
        let reply = fixture.resolve(json!({"service":service}));
        assert_eq!(reply["success"], false);
        (
            text(&reply, "error_type").to_owned(),
            text(&reply, "provider").to_owned(),
            attempts(&reply).len(),
        )
    };
    let outcome = |kind: &str, asked| (kind.to_owned(), "example.first".to_owned(), asked);
    // The chosen provider asks at once, an optional one after all others.
    assert_eq!(
        resolve("verify", "example.first"),
        outcome("verification_required", 1)
    );
    assert_eq!(fixture.notes("example.second"), json!([]));
    assert_eq!(
        resolve("verify", "example.second"),
        outcome("verification_required", 2)
    );
    // A provider's own limit lets the others answer, a shared one does not.
    assert_eq!(
        resolve("limited", "example.first"),
        outcome("rate_limit", 2)
    );
    assert_eq!(
        resolve("GATEWAY_RATE_LIMITED", "example.first"),
        outcome("rate_limited", 1)
    );
    // Words of an extension cannot pass for a storage problem or a skip.
    for words in ["access denied", "cancelled by the server"] {
        assert_eq!(resolve(words, "example.first"), outcome("script_error", 2));
    }
    assert_eq!(
        resolve("PROVIDER_AUTH_FAILED", "example.first"),
        outcome("provider_auth_failed", 2)
    );
    fixture
        .backend
        .update_settings(
            "example.first",
            serde_json::from_value(json!({"accountMode":"personal"})).unwrap(),
        )
        .unwrap();
    assert_eq!(
        resolve("no entitlement", "example.first"),
        outcome("script_error", 1)
    );
    fixture.backend.shutdown();
}

#[test]
fn the_source_completes_a_missing_isrc_before_others_search() {
    let owner = "enrichTrack(track){note('enrich '+track.id);
            return Object.assign(track,{isrc:'AABBC0000001'});},
        resolveStream(){return null;}";
    let searches = "checkAvailability(isrc,title,artist,options){
            note(isrc);return {available:isrc==='AABBC0000001',track_id:'found'};},
        resolveStream(id){return answer(id);}";
    let fixture = Fixture::new(&[
        ("example.owner", json!({}), owner),
        ("example.other", json!({}), searches),
    ]);
    for (isrc, enriched) in [
        ("", json!(["enrich own"])),
        ("AABBC0000001", json!(["enrich own"])),
    ] {
        let reply =
            fixture.resolve(json!({"source":"example.owner","spotify_id":"own","isrc":isrc}));
        assert_eq!(reply["provider"], "example.other", "{reply}");
        assert_eq!(fixture.notes("example.owner"), enriched);
    }
}

#[test]
fn a_search_in_the_same_extension_does_not_delay_a_stream() {
    let fixture = Fixture::new(&[(
        "example.busy",
        json!({"searchBehavior":{"enabled":true}}),
        &format!(
            "customSearch(){{note('searching');const end=Date.now()+3000;
                while(Date.now()<end){{}}return [];}},{MATCHES}"
        ),
    )]);
    assert_eq!(fixture.call("example.busy", "count", &json!([])), 1);
    std::thread::scope(|scope| {
        let search = scope.spawn(|| {
            fixture
                .backend
                .custom_search_json("example.busy", "query", "{}", None)
                .unwrap()
        });
        fixture.wait_for("searching");
        let reply = fixture.resolve(json!({"service":"example.busy"}));
        assert_eq!(reply["success"], true, "{reply}");
        assert!(!search.is_finished());
        assert_eq!(search.join().unwrap(), "[]");
    });
    assert_eq!(fixture.call("example.busy", "count", &json!([])), 2);
}

#[test]
fn a_cancelled_request_ends_before_or_during_the_extensions_code() {
    let fixture = Fixture::new(&[
        (
            "example.a",
            json!({}),
            "checkAvailability(){return {available:true,track_id:'a'};},
            resolveStream(id){note('resolve');while(mode()!=='done'){}return answer(id);}",
        ),
        ("example.b", json!({}), MATCHES),
    ]);
    assert_eq!(fixture.call("example.a", "count", &json!([])), 1);
    let registry = CancellationRegistry::new(CancellationDomain::ExtensionRequest);
    let request = json!({"service":"example.a"});

    registry.cancel("early").unwrap();
    let lease = Arc::new(registry.acquire("early").unwrap());
    let reply = fixture.resolve_with(request.clone(), Some(lease));
    assert_eq!(reply["error_type"], "cancelled");
    assert_eq!(fixture.notes("example.a"), json!([]));

    let lease = Arc::new(registry.acquire("late").unwrap());
    std::thread::scope(|scope| {
        let stream = scope.spawn(|| fixture.resolve_with(request.clone(), Some(lease)));
        fixture.wait_for("resolve");
        let start = Instant::now();
        registry.cancel("late").unwrap();
        let reply = stream.join().unwrap();
        assert_eq!(reply["success"], false);
        assert_eq!(reply["error_type"], "cancelled");
        assert!(start.elapsed() < Duration::from_secs(5));
    });
    assert_eq!(fixture.notes("example.b"), json!([]));
    // Neither the primary VM nor the next request is affected.
    assert_eq!(fixture.call("example.a", "count", &json!([])), 2);
    fixture.call("example.a", "setMode", &json!(["done"]));
    assert_eq!(fixture.resolve(request)["success"], true);
}

#[test]
fn an_extension_that_timed_out_works_again_for_the_next_song() {
    let limited = json!({"capabilities":{"streaming":true,"streamResolutionTimeoutSeconds":2}});
    let fixture = Fixture::new(&[(
        "example.slow",
        limited,
        "checkAvailability(){if(mode()==='')while(true){}return {available:true,track_id:'a'};},
        resolveStream(id){if(mode()==='check')while(true){}return answer(id);}",
    )]);
    assert_eq!(fixture.call("example.slow", "count", &json!([])), 1);
    let reply = fixture.resolve(json!({}));
    assert_eq!(reply["error_type"], "network", "{reply}");
    assert!(text(&reply, "error").contains("checkAvailability timeout"));
    fixture.call("example.slow", "setMode", &json!(["check"]));
    let reply = fixture.resolve(json!({}));
    assert_eq!(reply["error_type"], "timeout", "{reply}");
    assert!(text(&reply, "error").contains("stream resolution timeout"));
    fixture.call("example.slow", "setMode", &json!(["fine"]));
    assert_eq!(fixture.resolve(json!({}))["success"], true);
    assert_eq!(fixture.call("example.slow", "count", &json!([])), 2);
}

#[test]
fn an_extension_that_goes_away_while_asked_leaves_the_song_to_the_next() {
    for remove in [false, true] {
        let fixture = Fixture::new(&[
            (
                "example.a",
                json!({}),
                "checkAvailability(){return {available:true,track_id:'a'};},
                resolveStream(){note('resolve');while(true){}}",
            ),
            ("example.b", json!({}), MATCHES),
        ]);
        std::thread::scope(|scope| {
            let stream = scope.spawn(|| fixture.resolve(json!({"service":"example.a"})));
            fixture.wait_for("resolve");
            if remove {
                fixture.backend.remove("example.a").unwrap();
            } else {
                fixture.backend.set_enabled("example.a", false).unwrap();
            }
            let reply = stream.join().unwrap();
            assert_eq!(reply["provider"], "example.b", "{reply}");
            assert_eq!(attempts(&reply), ["example.a"]);
        });
    }
}

#[test]
fn shutdown_ends_a_running_request() {
    let fixture = Fixture::new(&[(
        "example.a",
        json!({}),
        "checkAvailability(){note('check');while(true){}}",
    )]);
    std::thread::scope(|scope| {
        let stream = scope.spawn(|| fixture.resolve(json!({})));
        fixture.wait_for("check");
        fixture.backend.shutdown();
        assert_eq!(stream.join().unwrap()["success"], false);
    });
    assert!(
        fixture
            .backend
            .resolve_stream_by_strategy_json("{}", None)
            .is_err()
    );
}
