//! Asks an extension for the music video of a song. The picture and the
//! sound of a video have addresses of their own, which pass the checks of a
//! song's address.

use super::stream::checked_stream;
use crate::backend::Backend;
use crate::manager::ManagerError;
use mornye_core::cancellation::RequestLease;
use mornye_core::metadata::reenrich::text;
use serde_json::{Map, Value, json};
use std::sync::Arc;

const TIMEOUT_MS: u64 = 40_000;

impl Backend {
    /// The music video of the song in `track_json` from an extension with
    /// the `musicVideos` capability, or `null` when it has none.
    /// `options_json` may hold `max_height`, the `id` of a video found
    /// before, the ids to `skip` and `force_refresh`.
    pub fn get_extension_music_video_json(
        &self,
        id: &str,
        track_json: &str,
        options_json: &str,
        lease: Option<Arc<RequestLease>>,
    ) -> Result<String, String> {
        let _operation = self.enter()?;
        let track = serde_json::from_str::<Map<String, Value>>(track_json)
            .map_err(|error| format!("invalid song for a music video: {error}"))?;
        let options = serde_json::from_str::<Map<String, Value>>(options_json).unwrap_or_default();
        let manifest = self
            .download_manifest(id)
            .map_err(|error| error.to_string())?;
        if !manifest.has_capability("musicVideos") {
            return Err(format!("extension '{id}' has no music videos"));
        }
        let check = || {
            self.check()?;
            lease.as_ref().map_or(Ok(()), |lease| {
                lease.check_active().map_err(|error| error.to_string())
            })
        };
        // A lookup in the extension's own VM would hold up its searches.
        self.metadata_provider_work_result(&check, |lease| {
            let mut worker = self.manager.worker(id, &lease)?;
            let answer =
                worker.music_video(&json!([track, options]).to_string(), TIMEOUT_MS, &lease)?;
            if answer.is_null() {
                return Ok(Value::Null);
            }
            checked_video(&answer, &|url| worker.check_url(url)).map_err(ManagerError)
        })
        .map(|video| video.to_string())
        .map_err(|error| error.to_string())
    }
}

fn checked_video(
    answer: &Value,
    check_url: &dyn Fn(&str) -> Result<(), String>,
) -> Result<Value, String> {
    let id = text(answer, "id").trim();
    if id.is_empty() {
        return Err("the extension returned a music video without an id".into());
    }
    let mut video = checked_stream(answer, check_url)
        .map_err(|error| format!("the picture of the music video cannot be used: {error}"))?;
    video["id"] = id.into();
    for key in ["width", "height"] {
        if answer[key].as_i64().is_some_and(|value| value > 0) {
            video[key] = answer[key].clone();
        }
    }
    video["sound"] = checked_stream(&answer["sound"], check_url)
        .map_err(|error| format!("the sound of the music video cannot be used: {error}"))?;
    Ok(video)
}

#[cfg(test)]
mod tests {
    use super::super::stream_tests::Fixture;
    use super::*;

    const ID: &str = "example.video";
    const VIDEO: &str = "{id:'v1',title:'Signal',artist:'Band',url:'https://media.example.invalid/v1.mp4',
        mimeType:'video/mp4',headers:{'User-Agent':'Example'},width:1280,height:720,durationMs:201000,rangeBytes:1048576,
        sound:{url:'https://media.example.invalid/v1.m4a',mime_type:'audio/mp4'}}";

    fn scripted() -> Fixture {
        Fixture::new(&[(
            ID,
            json!({"capabilities":{"musicVideos":true}}),
            "getMusicVideo(track,options){
                return new Function('track','options',mode())(track,options);
            }",
        )])
    }

    fn ask(fixture: &Fixture, body: &str, options: &Value) -> Result<Value, String> {
        fixture.call(ID, "setMode", &json!([body]));
        fixture
            .backend
            .get_extension_music_video_json(
                ID,
                r#"{"name":"Signal","artists":"Band"}"#,
                &options.to_string(),
                None,
            )
            .map(|raw| serde_json::from_str(&raw).unwrap())
    }

    #[test]
    fn a_video_comes_with_its_picture_and_its_sound() {
        let fixture = scripted();
        let video = ask(&fixture, &format!("return {VIDEO};"), &json!({})).unwrap();
        assert_eq!(
            video,
            json!({
                "id":"v1","title":"Signal","artist":"Band","url":"https://media.example.invalid/v1.mp4",
                "protocol":"progressive","mime_type":"video/mp4","headers":{"User-Agent":"Example"},
                "width":1280,"height":720,"duration_ms":201_000,"range_bytes":1_048_576,
                "sound":{"url":"https://media.example.invalid/v1.m4a","protocol":"progressive",
                    "mime_type":"audio/mp4","container":"m4a"}
            })
        );
        // The extension is told the song and what is wanted of it.
        let body = format!(
            "return Object.assign({VIDEO},{{title:track.name+options.max_height+options.skip[0]}});"
        );
        let options = json!({"max_height":480,"skip":["v0"]});
        assert_eq!(
            ask(&fixture, &body, &options).unwrap()["title"],
            "Signal480v0"
        );
    }

    #[test]
    fn none_is_no_failure_and_a_bad_answer_is() {
        let fixture = scripted();
        for body in ["return null;", "return undefined;"] {
            assert_eq!(ask(&fixture, body, &json!({})).unwrap(), Value::Null);
        }
        for (change, reason) in [
            ("{id:''}", "without an id"),
            ("{url:'https://other.example.invalid/a'}", "picture"),
            ("{url:'file:///data/a.mp4'}", "picture"),
            ("{headers:{'Bad Name':'a'}}", "picture"),
            ("{sound:null}", "sound"),
            ("{sound:{url:'https://127.0.0.1/a'}}", "sound"),
        ] {
            let body = format!("return Object.assign({VIDEO},{change});");
            let error = ask(&fixture, &body, &json!({})).unwrap_err();
            assert!(error.contains(reason), "{change}: {error}");
        }
        let error = ask(&fixture, "throw new Error('no videos today');", &json!({})).unwrap_err();
        assert!(error.contains("no videos today"), "{error}");
    }

    #[test]
    fn only_extensions_with_music_videos_are_asked() {
        let fixture = Fixture::new(&[(
            "example.audio",
            json!({}),
            "getMusicVideo(){note('asked');return null;}",
        )]);
        let ask = |id: &str, track: &str| {
            fixture
                .backend
                .get_extension_music_video_json(id, track, "{}", None)
                .unwrap_err()
        };
        assert!(ask("example.audio", "{}").contains("has no music videos"));
        assert!(!ask("example.none", "{}").is_empty());
        assert!(ask("example.audio", "[]").contains("invalid song"));
        assert_eq!(fixture.notes("example.audio"), json!([]));
    }
}
