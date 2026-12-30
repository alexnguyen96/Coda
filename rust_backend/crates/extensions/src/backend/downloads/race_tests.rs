use super::super::stream_tests::{Fixture, MATCHES};
use super::*;
use serde_json::json;

/// Has every song, but is busy until it is stopped.
const STUCK: &str = "
    checkAvailability(){note('stuck');while(true){}},
    resolveStream(id){return answer(id);}";
/// Knows after a second that it does not have the song.
const SLOW_MISS: &str = "
    checkAvailability(){const end=Date.now()+1000;while(Date.now()<end){}
        note('missed');return {available:false,reason:'no results'};},
    resolveStream(id){return answer(id);}";
/// Has every song after a second.
const SLOW: &str = "
    checkAvailability(){const end=Date.now()+1000;while(Date.now()<end){}
        return {available:true,track_id:'found'};},
    resolveStream(id){return answer(id);}";

fn reasons(reply: &Value) -> Vec<(String, String)> {
    reply["attempts"]
        .as_array()
        .unwrap()
        .iter()
        .map(|attempt| {
            let text = |key: &str| attempt[key].as_str().unwrap().to_owned();
            (text("provider"), text("reason"))
        })
        .collect()
}

#[test]
fn a_source_that_answers_in_time_is_the_only_one_asked() {
    let fixture = Fixture::new(&[
        ("example.first", json!({}), MATCHES),
        ("example.second", json!({}), MATCHES),
    ]);
    let reply = fixture.resolve(json!({}));
    assert_eq!(reply["provider"], "example.first");
    assert_eq!(fixture.notes("example.second"), json!([]));
}

#[test]
fn the_next_source_looks_ahead_but_waits_its_turn() {
    let fixture = Fixture::new(&[
        ("example.first", json!({}), SLOW),
        ("example.second", json!({}), MATCHES),
    ]);
    let reply = fixture.resolve(json!({}));
    assert_eq!(reply["provider"], "example.first", "{reply}");
    assert_eq!(reply["attempts"], json!([]));
    assert_eq!(
        fixture.notes("example.second"),
        json!(["check", "resolve found"])
    );
}

#[test]
fn an_answer_found_ahead_plays_at_once_when_its_turn_comes() {
    let fixture = Fixture::new(&[
        ("example.first", json!({}), SLOW_MISS),
        ("example.second", json!({}), MATCHES),
    ]);
    let reply = fixture.resolve(json!({}));
    assert_eq!(reply["provider"], "example.second", "{reply}");
    assert_eq!(
        reasons(&reply),
        [("example.first".into(), "no results".into())]
    );
    let log = fixture.backend.environment().log_buffer().all().unwrap();
    let at = |note: &str| log.find(note).unwrap();
    assert!(at("noted check") < at("noted missed"), "{log}");
}

#[test]
fn a_source_that_keeps_the_listener_waiting_is_passed() {
    let fixture = Fixture::new(&[
        ("example.first", json!({}), STUCK),
        ("example.second", json!({}), MATCHES),
    ]);
    let begun = Instant::now();
    let reply = fixture.resolve(json!({}));
    assert_eq!(reply["provider"], "example.second", "{reply}");
    assert_eq!(
        reasons(&reply),
        [(
            "example.first".into(),
            "timeout: another source was ready first".into()
        )]
    );
    assert!(begun.elapsed() < Duration::from_secs(10));
}

#[test]
fn the_source_the_listener_chose_is_waited_for() {
    let fixture = Fixture::new(&[
        (
            "example.chosen",
            json!({"capabilities":{"streaming":true,"streamResolutionTimeoutSeconds":4}}),
            STUCK,
        ),
        ("example.second", json!({}), MATCHES),
    ]);
    let begun = Instant::now();
    let reply = fixture.resolve(json!({"service":"example.chosen"}));
    assert_eq!(reply["provider"], "example.second", "{reply}");
    assert!(begun.elapsed() >= Duration::from_secs(4));
    // Nobody looks ahead when there is no one to fall back to.
    let reply = fixture.resolve(json!({"service":"example.chosen","use_fallback":false}));
    assert_eq!(reply["success"], false);
    assert_eq!(
        fixture.notes("example.second"),
        json!(["check", "resolve found"])
    );
}

#[test]
fn a_song_the_listener_gives_up_stops_every_source() {
    let fixture = Fixture::new(&[
        ("example.first", json!({}), STUCK),
        ("example.second", json!({}), STUCK),
    ]);
    let registry = CancellationRegistry::new(CancellationDomain::ExtensionRequest);
    let lease = Arc::new(registry.acquire("tap").unwrap());
    std::thread::scope(|scope| {
        scope.spawn(|| {
            std::thread::sleep(Duration::from_millis(900));
            registry.cancel("tap").unwrap();
        });
        let begun = Instant::now();
        let reply = fixture.resolve_with(json!({}), Some(lease));
        assert_eq!(reply["error_type"], "cancelled", "{reply}");
        assert!(begun.elapsed() < Duration::from_secs(5));
    });
}

#[test]
fn a_source_with_too_many_requests_goes_to_the_end_for_a_while() {
    let fixture = Fixture::new(&[
        (
            "example.first",
            json!({}),
            "checkAvailability(){note('check');throw Error('HTTP 429: too many requests');}",
        ),
        ("example.second", json!({}), MATCHES),
    ]);
    let reply = fixture.resolve(json!({}));
    assert_eq!(reply["provider"], "example.second", "{reply}");
    assert_eq!(reasons(&reply)[0].0, "example.first");
    let reply = fixture.resolve(json!({}));
    assert_eq!(reply["provider"], "example.second");
    assert_eq!(
        reasons(&reply),
        [(
            "example.first".into(),
            "Not asked: it had too many requests".into()
        )]
    );
    assert_eq!(fixture.notes("example.first"), json!(["check"]));
    // The one the listener chose is asked all the same.
    fixture.resolve(json!({"service":"example.first"}));
    assert_eq!(fixture.notes("example.first"), json!(["check", "check"]));
}

#[test]
fn rests_grow_with_the_failures_and_end_with_an_answer() {
    let rests = Rests::default();
    let resting = |id: &str| rests.reason(id).is_some();
    for _ in 0..2 {
        rests.note("a", "network", 0);
        assert!(!resting("a"));
    }
    rests.note("a", "timeout", 0);
    assert_eq!(rests.reason("a"), Some("it could not be reached"));
    let left = |id: &str| {
        let rests = rests.0.lock().unwrap();
        (rests[id].until.unwrap() - Instant::now()).as_secs()
    };
    assert!((25..=30).contains(&left("a")));
    rests.note("a", "network", 0);
    assert!((55..=60).contains(&left("a")));
    for _ in 0..40 {
        rests.note("a", "network", 0);
    }
    assert!((895..=900).contains(&left("a")));
    rests.note("b", "rate_limit", 120);
    assert!((115..=120).contains(&left("b")));
    rests.note("b", "rate_limit", 1);
    assert!((25..=30).contains(&left("b")));
    let mut order = ["a", "b", "c", "d"].map(String::from);
    rests.last(&mut order);
    assert_eq!(order, ["c", "d", "a", "b"]);
    rests.note("a", "", 0);
    rests.note("b", "not_found", 0);
    assert!(!resting("a") && !resting("b"));
}

#[test]
fn the_fastest_server_of_an_extension_answers() {
    let lanes = json!({"capabilities":{"streaming":true,"lanes":["stuck","empty","quick"]}});
    let methods = "
        checkAvailability(isrc,title,artist,options){
            if(options.lane==='stuck')while(true){}
            if(options.lane==='empty')return {available:false,reason:'no results'};
            return {available:true,track_id:'at-'+options.lane};
        },
        resolveStream(id,quality,options){return answer(id+'-'+options.lane);}";
    let fixture = Fixture::new(&[("example.lanes", lanes, methods)]);
    let reply = fixture.resolve(json!({}));
    assert_eq!(
        reply["stream"]["url"], "https://media.example.invalid/at-quick-quick",
        "{reply}"
    );
    // A song of the extension itself is not searched for, but still raced.
    let own = "resolveStream(id,quality,options){
        if(options.lane!=='b')throw Error('server down');return answer(id+options.lane);}";
    let lanes = json!({"capabilities":{"streaming":true,"lanes":["a","b"]}});
    let fixture = Fixture::new(&[("example.own", lanes, own)]);
    let reply = fixture.resolve(json!({"source":"example.own","spotify_id":"x"}));
    assert_eq!(
        reply["stream"]["url"], "https://media.example.invalid/xb",
        "{reply}"
    );
}

#[test]
fn without_a_good_answer_the_first_lane_counts() {
    let registry = CancellationRegistry::new(CancellationDomain::ExtensionRequest);
    let lease = Arc::new(registry.acquire("").unwrap());
    let lanes = ["a", "b", "c"].map(String::from);
    let ask = |lane: &str, _: &Arc<RequestLease>| lane.to_owned();
    assert_eq!(first_lane(&lanes, &lease, ask, |_| false), "a");
    assert_eq!(first_lane(&lanes, &lease, ask, |lane| lane == "c"), "c");
    assert_eq!(first_lane(&[], &lease, ask, |_| true), "");
}
