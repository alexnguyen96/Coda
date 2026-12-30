//! What an extension is told when it is asked for an audio address, and which
//! of its answers reach the player.

use super::stream::checked_stream;
use super::stream_tests::{Fixture, MATCHES};
use super::*;

/// An extension whose `resolveStream` body is given with the request.
fn scripted(availability: &str) -> Fixture {
    let methods = format!(
        "checkAvailability(){{return Object.assign({{available:true,track_id:'a'}},{availability});}},
        resolveStream(id,quality,options){{
            return new Function('id','quality','options','answer',mode())(id,quality,options,answer);
        }}"
    );
    Fixture::new(&[("example.audio", json!({}), &methods)])
}

fn resolve(fixture: &Fixture, body: &str, fields: Value) -> Value {
    fixture.call("example.audio", "setMode", &json!([body]));
    fixture.resolve(fields)
}

#[test]
fn answers_without_audio_fail_the_provider() {
    let fixture = scripted("{}");
    for (body, kind) in [
        ("return null;", "not_found"),
        ("return undefined;", "not_found"),
        (
            "return 'https://media.example.invalid/a';",
            "extension_error",
        ),
        ("return {};", "extension_error"),
        ("return {url:5};", "extension_error"),
        ("return {url:' '};", "extension_error"),
        ("return answer(id,{protocol:'dash'});", "extension_error"),
        ("return answer(id,{headers:'Referer'});", "script_error"),
        ("return answer(id,{headers:['Referer']});", "script_error"),
        ("throw new Error('no audio today');", "script_error"),
    ] {
        let reply = resolve(&fixture, body, json!({}));
        assert_eq!(reply["success"], false, "{body}");
        assert_eq!(reply["error_type"], kind, "{body}: {reply}");
        assert_eq!(reply["attempts"].as_array().unwrap().len(), 1);
        assert!(reply.get("stream").is_none());
    }
    // A song the extension does not implement is one it does not have.
    let fixture = Fixture::new(&[(
        "example.audio",
        json!({}),
        "checkAvailability(){return {available:true,track_id:'a'};}",
    )]);
    assert_eq!(fixture.resolve(json!({}))["error_type"], "not_found");
}

#[test]
fn addresses_outside_the_extensions_permissions_are_refused() {
    let methods = "checkAvailability(){return {available:true,track_id:'a'};},
        resolveStream(){return answer('',{url:mode()});}";
    for (network, addresses) in [
        (
            json!([
                "media.example.invalid",
                "192.168.1.2",
                "127.0.0.1",
                "localhost"
            ]),
            &[
                "https://other.example.invalid/a",
                "http://media.example.invalid/a",
                "https://192.168.1.2/a",
                "https://127.0.0.1/a",
                "https://localhost/a",
                "https://user:secret@media.example.invalid/a",
                "https://other.example.invalid\\@media.example.invalid/a",
                "https://media.example.invalid/a b",
                "file:///data/a.m4a",
                "media.example.invalid/a",
            ][..],
        ),
        (json!(["*"]), &["https://10.0.0.1/a", "https://[::1]/a"]),
    ] {
        let fixture = Fixture::new(&[(
            "example.audio",
            json!({"permissions":{"storage":true,"network":network}}),
            methods,
        )]);
        for address in addresses {
            fixture.call("example.audio", "setMode", &json!([address]));
            let reply = fixture.resolve(json!({}));
            assert_eq!(reply["success"], false, "{address}");
            assert_eq!(reply["error_type"], "extension_error", "{reply}");
        }
        let address = "https://media.example.invalid/a?token=x%20y";
        fixture.call("example.audio", "setMode", &json!([address]));
        assert_eq!(fixture.resolve(json!({}))["stream"]["url"], address);
    }
}

#[test]
fn a_full_answer_keeps_its_documented_fields() {
    let fixture = scripted("{}");
    let reply = resolve(
        &fixture,
        "return answer(id,{protocol:'HLS',mimeType:'audio/mp4; codecs=\"mp4a.40.2\"',
            container:'.MP4',codec:'aac',bitrate:128000,sample_rate:44100,bit_depth:0,
            duration_ms:200400.7,expires_at:4102444800123,range_bytes:10485760,
            album:'Album',isrc:'AABBC0000001',quality:'AAC 128',private:'internal',
            headers:{'User-Agent':'Fixture/1',Range:'bytes=0-',HOST:'other',Referer:7}});",
        json!({}),
    );
    assert_eq!(
        reply,
        json!({
            "success":true,"provider":"example.audio","provider_name":"Shown example.audio",
            "track_id":"a","quality":"","attempts":[],
            "stream":{
                "url":"https://media.example.invalid/a","protocol":"hls",
                "headers":{"User-Agent":"Fixture/1","Referer":"7"},
                "mime_type":"audio/mp4; codecs=\"mp4a.40.2\"","container":"m4a","codec":"aac",
                "bitrate":128_000,"sample_rate":44_100,"duration_ms":200_400,
                // Beyond 32 bits, and exact.
                "expires_at":4_102_444_800_123_i64,"range_bytes":10_485_760,
                "title":"Signal","artist":"Band","album":"Album","isrc":"AABBC0000001",
                "quality":"AAC 128"
            }
        })
    );
}

#[test]
fn headers_are_cleaned_or_refused() {
    let checked = |headers: Value| {
        checked_stream(
            &json!({"url":"https://media.example.invalid/a","headers":headers}),
            &|_| Ok(()),
        )
    };
    let stream = checked(json!({
        "Host":"a","Content-Length":"1","transfer-encoding":"chunked","CONNECTION":"close",
        "Accept-Encoding":"gzip","range":"bytes=0-1","Cookie":"a=b","cookie":"c=d"
    }))
    .unwrap();
    assert_eq!(stream["headers"], json!({"Cookie":"a=b"}));
    assert_eq!(checked(json!({"Range":"x"})).unwrap().get("headers"), None);
    for (name, value) in [
        ("X\r\nInjected", "1"),
        ("X Space", "1"),
        ("", "1"),
        ("X", "1\r\nInjected: 2"),
        ("X", "1\n"),
        ("X", "a\u{0}b"),
        ("X", "caf\u{e9}"),
    ] {
        assert!(checked(json!({name:value})).is_err(), "{name:?}: {value:?}");
    }
    let many = |count: usize| -> Value {
        (0..count)
            .map(|index| (format!("X-{index}"), json!("1")))
            .collect()
    };
    assert!(checked(many(20)).is_ok());
    assert!(checked(many(21)).is_err());
}

#[test]
fn the_container_comes_from_the_answer_or_its_type() {
    for (container, mime_type, expected) in [
        ("M4A", "", Some("m4a")),
        (".mp4", "audio/webm", Some("m4a")),
        ("", "audio/webm; codecs=opus", Some("webm")),
        ("", "audio/mpeg", Some("mp3")),
        ("../../a", "audio/x-flac", Some("flac")),
        ("hls", "", None),
        ("", "application/json", None),
    ] {
        let stream = checked_stream(
            &json!({"url":"https://media.example.invalid/a","container":container,"mime_type":mime_type}),
            &|_| Ok(()),
        )
        .unwrap();
        let playlist = if container == "hls" {
            "hls"
        } else {
            "progressive"
        };
        assert_eq!(stream["protocol"], playlist);
        assert_eq!(
            stream.get("container").and_then(Value::as_str),
            expected,
            "{container} {mime_type}"
        );
    }
}

#[test]
fn a_song_found_by_search_has_to_be_the_wanted_one() {
    let unnamed = "return {url:'https://media.example.invalid/a',duration_ms:200000};";
    let wrong = "return answer(id,{title:'Another Song',artist:'Someone Else'});";
    let fixture = scripted("{}");
    for (body, request, plays) in [
        ("return answer(id);", json!({}), true),
        (wrong, json!({}), false),
        ("return answer(id,{duration_ms:30000});", json!({}), false),
        // The same recording may carry another title.
        (
            "return answer(id,{title:'Another Song',isrc:'aabbc0000001'});",
            json!({"isrc":"AABBC0000001"}),
            true,
        ),
        // Nothing tells which song this is.
        (unnamed, json!({}), false),
        (
            "return {url:'https://media.example.invalid/a',isrc:'AABBC0000002'};",
            json!({"isrc":"AABBC0000001"}),
            false,
        ),
        // The song is known by the extension's own id, not by a search.
        (
            wrong,
            json!({"source":"example.audio","spotify_id":"own"}),
            true,
        ),
    ] {
        let reply = resolve(&fixture, body, request);
        assert_eq!(reply["success"], plays, "{body}: {reply}");
        if !plays {
            assert_eq!(reply["error_type"], "not_found");
            assert!(text(&reply, "error").contains("different track"));
        }
    }
    // Without names in the answer, what checkAvailability said counts.
    for (availability, plays) in [
        ("{title:'Signal',artist:'Band'}", true),
        ("{title:'Another Song',artist:'Someone Else'}", false),
        ("{isrc:'AABBC0000001'}", true),
    ] {
        let reply = resolve(
            &scripted(availability),
            unnamed,
            json!({"isrc":"AABBC0000001"}),
        );
        assert_eq!(reply["success"], plays, "{availability}: {reply}");
    }
}

#[test]
fn the_quality_is_one_of_the_extension() {
    let options = json!([
        {"id":"standard","kind":"lossy","label":"Standard"},
        {"id":"best","kind":"lossless","label":"Best"}
    ]);
    let fixture = Fixture::new(&[
        ("example.audio", json!({"qualityOptions":options}), MATCHES),
        ("example.plain", json!({}), MATCHES),
    ]);
    for (service, requested, expected) in [
        ("example.audio", "BEST", "best"),
        ("example.audio", "standard", "standard"),
        ("example.audio", "LOSSLESS", "best"),
        ("example.audio", "no such quality", "standard"),
        ("example.audio", "", "standard"),
        ("example.plain", "LOSSLESS", ""),
    ] {
        let reply = fixture.resolve(json!({"service":service,"quality":requested}));
        assert_eq!(reply["success"], true, "{reply}");
        assert_eq!(reply["quality"], expected, "{service} {requested}");
    }
}

#[test]
fn a_general_quality_is_never_lossless_where_there_is_a_smaller_one() {
    let fixture = Fixture::new(&[
        (
            "example.wide",
            json!({"qualityOptions":[
                {"id":"flac","kind":"lossless","label":"Lossless"},
                {"id":"320","kind":"lossy","label":"320"},
                {"id":"96","kind":"lossy","label":"96"}
            ]}),
            MATCHES,
        ),
        (
            "example.named",
            json!({"qualityOptions":[
                {"id":"best","kind":"lossy","label":"Best"},
                {"id":"high","kind":"lossy","label":"High"},
                {"id":"low","kind":"lossy","label":"Low"},
                {"id":"tiny","kind":"lossy","label":"Tiny"}
            ]}),
            MATCHES,
        ),
        (
            "example.lossless",
            json!({"qualityOptions":[
                {"id":"flac","kind":"lossless","label":"Lossless"}
            ]}),
            MATCHES,
        ),
        ("example.plain", json!({}), MATCHES),
    ]);
    for (service, requested, expected) in [
        ("example.wide", "", "flac"),
        ("example.wide", "high", "320"),
        ("example.wide", "low", "96"),
        ("example.named", "high", "high"),
        ("example.named", "Low", "low"),
        ("example.lossless", "high", "flac"),
        ("example.lossless", "low", "flac"),
        ("example.plain", "low", ""),
    ] {
        let reply = fixture.resolve(json!({"service":service,"quality":requested}));
        assert_eq!(reply["success"], true, "{reply}");
        assert_eq!(reply["quality"], expected, "{service} {requested}");
    }
}

#[test]
fn the_extension_learns_what_the_player_needs() {
    let fixture = scripted("{prepared_context:{token:'t'}}");
    let body = "return answer(id,{quality:JSON.stringify(options)});";
    let options = |fields: Value| -> Value {
        let reply = resolve(&fixture, body, fields);
        serde_json::from_str(text(&reply["stream"], "quality")).unwrap()
    };
    let plain = options(json!({}));
    let allowance = plain["resolutionTimeoutMs"].as_u64().unwrap();
    assert!((1..=30_000).contains(&allowance), "{allowance}");
    assert_eq!(plain["preparedContext"]["token"], "t");
    assert_eq!(plain["preparedContext"]["host_track"]["name"], "Signal");
    assert!(plain.get("forceRefresh").is_none());
    assert!(plain.get("containers").is_none());
    let full = options(json!({
        "stream_force_refresh":true,"stream_containers":["M4A"," webm ","","hls"]
    }));
    assert_eq!(full["forceRefresh"], true);
    assert_eq!(full["containers"], json!(["m4a", "webm", "hls"]));
}
