use super::dash::read;
use super::stream::checked_stream;
use base64::{Engine, engine::general_purpose::STANDARD};
use serde_json::{Value, json};
use std::cell::RefCell;

fn manifest(attributes: &str, inside: &str) -> String {
    format!(
        r#"<?xml version="1.0"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" {attributes}>
  <Period id="0">{inside}</Period>
</MPD>"#
    )
}

/// A song of 9.5 seconds: two parts of four seconds and a short one.
fn flac() -> String {
    manifest(
        r#"mediaPresentationDuration="PT9.5S""#,
        r#"<AdaptationSet contentType="audio" mimeType="audio/mp4">
          <Representation id="FLAC,1" codecs="flac" bandwidth="900000" audioSamplingRate="44100">
            <SegmentTemplate timescale="44100" startNumber="1"
              initialization="https://media.example.invalid/a/0.mp4?token=a&amp;b=1"
              media="https://media.example.invalid/a/$Number$.mp4?token=a&amp;b=1">
              <SegmentTimeline><S d="176400" r="1"/><S d="66150"/></SegmentTimeline>
            </SegmentTemplate>
          </Representation>
        </AdaptationSet>"#,
    )
}

fn names(manifest: &str) -> Vec<String> {
    read(manifest)
        .unwrap()
        .addresses
        .iter()
        .map(ToString::to_string)
        .collect()
}

fn refusal(manifest: &str) -> String {
    read(manifest).unwrap_err()
}

#[test]
fn a_timeline_becomes_a_playlist() {
    let audio = read(&flac()).unwrap();
    assert_eq!(
        audio.playlist.as_deref(),
        Some(
            "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:4\n\
             #EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n\
             #EXT-X-MAP:URI=\"https://media.example.invalid/a/0.mp4?token=a&b=1\"\n\
             #EXTINF:4.00000,\nhttps://media.example.invalid/a/1.mp4?token=a&b=1\n\
             #EXTINF:4.00000,\nhttps://media.example.invalid/a/2.mp4?token=a&b=1\n\
             #EXTINF:1.50000,\nhttps://media.example.invalid/a/3.mp4?token=a&b=1\n\
             #EXT-X-ENDLIST\n"
        )
    );
    assert_eq!(audio.addresses.len(), 4);
    assert_eq!(audio.codec, "flac");
    assert_eq!(audio.sample_rate, Some(44_100));
    assert_eq!(audio.bitrate, Some(900_000));
    assert_eq!(audio.duration_ms, Some(9_500));
}

#[test]
fn the_best_audio_is_taken_and_names_are_filled() {
    let manifest = manifest(
        r#"mediaPresentationDuration="PT1M""#,
        r#"<BaseURL>https://media.example.invalid/song/</BaseURL>
        <AdaptationSet mimeType="video/mp4">
          <Representation id="v" bandwidth="9000000"><BaseURL>v.mp4</BaseURL></Representation>
        </AdaptationSet>
        <AdaptationSet mimeType="audio/mp4">
          <SegmentTemplate timescale="10" media="$RepresentationID$/$Bandwidth$-$Number%05d$-$Time$-$$.m4s"
            initialization="$RepresentationID$/init.mp4">
            <SegmentTimeline><S t="5" d="20"/><S d="20"/><S t="50" d="10"/></SegmentTimeline>
          </SegmentTemplate>
          <Representation id="low" bandwidth="1000"/>
          <Representation id="high" bandwidth="2000"><SegmentTemplate startNumber="7"/></Representation>
          <Representation id="same" bandwidth="2000"/>
        </AdaptationSet>"#,
    );
    let at = "https://media.example.invalid/song/high";
    assert_eq!(
        names(&manifest),
        [
            format!("{at}/init.mp4"),
            format!("{at}/2000-00007-5-$.m4s"),
            format!("{at}/2000-00008-25-$.m4s"),
            format!("{at}/2000-00009-50-$.m4s"),
        ]
    );
}

#[test]
fn parts_of_one_length_are_counted() {
    let of = |length: &str, attributes: &str| {
        manifest(
            length,
            &format!(
                r#"<AdaptationSet><Representation id="a">
                <SegmentTemplate media="https://media.example.invalid/$Number$" {attributes}/>
                </Representation></AdaptationSet>"#
            ),
        )
    };
    let whole = r#"mediaPresentationDuration="PT0H0M10.0S""#;
    let audio = read(&of(whole, r#"duration="4000" timescale="1000""#)).unwrap();
    assert_eq!(audio.addresses.len(), 3);
    assert!(audio.playlist.unwrap().contains("#EXTINF:2.00000,\n"));
    assert_eq!(
        names(&of(whole, r#"duration="5" startNumber="0""#)).len(),
        2
    );
    assert_eq!(names(&of("", r#"duration="5" endNumber="4""#)).len(), 4);
    assert!(refusal(&of("", r#"duration="5""#)).contains("how long the song is"));
    assert!(refusal(&of(whole, "")).contains("how long its parts are"));
    assert!(refusal(&of(whole, r#"duration="5" timescale="0""#)).contains("time scale"));
    assert!(refusal(&of(whole, r#"duration="1" timescale="90000""#)).contains("too many"));
}

#[test]
fn a_row_repeats_to_the_next_one_or_the_end() {
    let of = |rows: &str| {
        manifest(
            r#"mediaPresentationDuration="PT20S""#,
            &format!(
                r#"<AdaptationSet><Representation>
                <SegmentTemplate media="https://media.example.invalid/$Time$">
                <SegmentTimeline>{rows}</SegmentTimeline></SegmentTemplate>
                </Representation></AdaptationSet>"#
            ),
        )
    };
    let times = |rows: &str| {
        names(&of(rows))
            .iter()
            .map(|name| name.rsplit('/').next().unwrap().to_owned())
            .collect::<Vec<_>>()
    };
    assert_eq!(times(r#"<S d="6" r="-1"/>"#), ["0", "6", "12", "18"]);
    assert_eq!(
        times(r#"<S t="0" d="5" r="-1"/><S t="10" d="10"/>"#),
        ["0", "5", "10"]
    );
    assert!(refusal(&of(r#"<S d="1" r="99999999999"/>"#)).contains("too many"));
    assert!(refusal(&of(r#"<S d="1" r="18446744073709551615"/>"#)).contains("too many"));
    assert!(refusal(&of(r#"<S d="0"/>"#)).contains("without a length"));
    assert!(refusal(&of(r#"<S t="18446744073709551615" d="9"/>"#)).contains("invalid part"));
}

#[test]
fn a_list_and_a_single_file_are_read_too() {
    let list = manifest(
        "",
        r#"<BaseURL>https://media.example.invalid/song/</BaseURL><AdaptationSet>
        <Representation><SegmentList duration="4"><Initialization sourceURL="init.mp4"/>
        <SegmentURL media="a.m4s"/><SegmentURL media="b.m4s"/></SegmentList></Representation>
        </AdaptationSet>"#,
    );
    let audio = read(&list).unwrap();
    assert_eq!(audio.addresses.len(), 3);
    assert_eq!(audio.duration_ms, Some(8_000));

    let file = manifest(
        r#"mediaPresentationDuration="P0Y0M0DT0H3M20.25S""#,
        r#"<AdaptationSet mimeType="audio/mp4" codecs="mp4a.40.2"><Representation bandwidth="128000">
        <BaseURL>https://media.example.invalid/song.m4a</BaseURL>
        <SegmentBase indexRange="0-1"/></Representation></AdaptationSet>"#,
    );
    let audio = read(&file).unwrap();
    assert_eq!(audio.playlist, None);
    assert_eq!(audio.addresses.len(), 1);
    assert_eq!(audio.duration_ms, Some(200_250));
}

#[test]
fn what_cannot_play_is_refused() {
    for (found, words) in [
        ("not XML".to_owned(), "cannot be read"),
        ("<html/>".into(), "not DASH"),
        (r#"<MPD type="dynamic"/>"#.into(), "live broadcast"),
        ("<MPD/>".into(), "empty"),
        ("<MPD><Period/></MPD>".into(), "no audio"),
        ("<MPD><Period/><Period/></MPD>".into(), "several periods"),
        // Entities could name files, or grow without end.
        (
            r#"<!DOCTYPE MPD [<!ENTITY a "b">]><MPD>&a;</MPD>"#.into(),
            "cannot be read",
        ),
        (
            flac().replace(
                "<SegmentTemplate",
                r#"<ContentProtection schemeIdUri="urn:mpeg:dash:mp4protection:2011"/><SegmentTemplate"#,
            ),
            "encrypted",
        ),
        (flac().replace("$Number$", "$Number"), "part name"),
        (flac().replace("$Number$", "$Number%0xd$"), "part name"),
        (flac().replace("$Number$", "$Other$"), "part name"),
        (
            flac().replace("https://media.example.invalid/a/$", "$"),
            "leads nowhere",
        ),
        (" ".repeat(2 << 20), "too large"),
    ] {
        let error = refusal(&found);
        assert!(error.contains(words), "{words}: {error}");
    }
}

#[test]
fn an_answer_may_hold_a_manifest() {
    let asked = RefCell::new(Vec::new());
    let answer = |manifest: String, more: Value| {
        let mut answer = json!({"manifest":manifest,"headers":{"X-Key":"1"}});
        for (key, value) in more.as_object().unwrap() {
            answer[key] = value.clone();
        }
        asked.borrow_mut().clear();
        checked_stream(&answer, &|url| {
            asked.borrow_mut().push(url.to_owned());
            if url.contains("media.example.invalid") {
                Ok(())
            } else {
                Err("not allowed".into())
            }
        })
    };
    for manifest in [flac(), STANDARD.encode(flac())] {
        let stream = answer(manifest, json!({})).unwrap();
        assert_eq!(stream["protocol"], "hls");
        assert_eq!(
            stream["url"],
            "https://media.example.invalid/a/0.mp4?token=a&b=1"
        );
        assert!(
            stream["playlist"]
                .as_str()
                .unwrap()
                .starts_with("#EXTM3U\n")
        );
        assert_eq!(stream["headers"], json!({"X-Key":"1"}));
        assert_eq!(stream["codec"], "flac");
        assert_eq!(stream["duration_ms"], 9_500);
        // Once for a host.
        assert_eq!(asked.borrow().len(), 1);
    }
    let told = answer(
        flac(),
        json!({"codec":"FLAC","duration_ms":9_000,"bit_depth":24}),
    )
    .unwrap();
    assert_eq!(told["codec"], "FLAC");
    assert_eq!(told["duration_ms"], 9_000);
    assert_eq!(told["bit_depth"], 24);

    let elsewhere = flac().replace("invalid/a/$Number$", "test/$Number$");
    let error = answer(elsewhere, json!({})).unwrap_err();
    assert!(error.contains("audio address refused"), "{error}");
    assert!(answer("%%%".into(), json!({})).is_err());
}
