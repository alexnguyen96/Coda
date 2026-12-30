//! NetEase Cloud Music's lyrics, and the AMLL TTML database of word-timed
//! lyrics made by hand, whose files are named after the IDs of services.
use super::*;
use mornye_core::lyrics::payloads;
use serde::Deserialize;

const REFERER: &str = "https://music.163.com/";

#[derive(Default, Deserialize)]
#[serde(default)]
struct Answer {
    code: i64,
    result: Option<Songs>,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Songs {
    songs: Vec<Song>,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Song {
    id: i64,
    name: String,
    artists: Vec<Artist>,
    /// In milliseconds.
    duration: f64,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Artist {
    name: Option<String>,
}

impl Song {
    fn artist(&self) -> String {
        let names: Vec<_> = self
            .artists
            .iter()
            .filter_map(|artist| artist.name.as_deref())
            .filter(|name| !name.trim().is_empty())
            .collect();
        names.join(", ")
    }
}

/// Only a catalogue ID ever becomes part of the address of a document.
fn spotify_id(id: &str) -> Option<&str> {
    let id = id.trim();
    let id = id.strip_prefix("spotify:track:").unwrap_or(id);
    (id.len() == 22 && id.bytes().all(|byte| byte.is_ascii_alphanumeric())).then_some(id)
}

impl BuiltinLyricsClient {
    fn netease_get(
        &self,
        endpoint: &str,
        params: Params,
        check: &Check<'_>,
    ) -> Result<Vec<u8>, LyricsError> {
        let mut get = Request::new(endpoint);
        get.params = params;
        get.max_bytes = 2 << 20;
        get.unavailable_errors = true;
        // A search that brings back the service's own cookie gets songs that
        // have nothing to do with it.
        get.isolated = true;
        get.headers = pairs(&[("Referer", REFERER), ("User-Agent", http::BROWSER_UA)]);
        Ok(self.http.get(get, check)?.body)
    }

    fn netease_song(&self, search: &Search<'_>, check: &Check<'_>) -> Result<i64, LyricsError> {
        search.find(check, |query| {
            let body = self.netease_get(
                "https://music.163.com/api/search/get",
                pairs(&[("s", query), ("type", "1"), ("limit", "10")]),
                check,
            )?;
            let answer: Answer = http::decode(&body, false, check)
                .map_err(|_| LyricsError::Unavailable("invalid NetEase search response".into()))?;
            // It answers with another code to an address it turned away.
            if answer.code != 200 {
                return Err(LyricsError::Unavailable(format!(
                    "NetEase search returned code {}",
                    answer.code
                )));
            }
            Ok(answer
                .result
                .unwrap_or_default()
                .songs
                .into_iter()
                .filter(|song| song.id > 0)
                .filter_map(|song| {
                    let rank = search.rank(&song.name, &song.artist(), song.duration / 1000.0)?;
                    Some((rank, song.id))
                })
                // The first of equals, in the order the service gave them.
                .rev()
                .max_by_key(|(rank, _)| *rank)
                .map(|(_, id)| id))
        })
    }

    pub(super) fn netease(
        &self,
        search: &Search<'_>,
        check: &Check<'_>,
    ) -> Result<LyricsResponse, LyricsError> {
        let id = self.netease_song(search, check)?.to_string();
        let mut params = pairs(&[("id", &id), ("cp", "false"), ("kv", "0")]);
        for part in ["lv", "tv", "rv", "yv", "ytv", "yrv"] {
            params.insert(part.into(), "-1".into());
        }
        let body = self.netease_get("https://music.163.com/api/song/lyric/v1", params, check)?;
        payloads::netease_lyrics(
            &text_from_bytes(&body),
            search.request.options.apple_elrc_word_sync,
        )
        .map_err(LyricsError::Unavailable)?
        .ok_or_else(|| LyricsError::NotFound("NetEase has no lyrics for this song".into()))
    }

    /// The database's document for the song `id` of a service; None without.
    fn amll_document(
        &self,
        folder: &str,
        id: &str,
        request: &SearchRequest,
        check: &Check<'_>,
    ) -> Result<Option<LyricsResponse>, LyricsError> {
        let endpoint = format!(
            "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main/{folder}/{id}.ttml"
        );
        let mut get = Request::new(&endpoint);
        get.allowed = &[200, 404];
        get.max_bytes = 4 << 20;
        get.unavailable_errors = true;
        let response = self.http.get(get, check)?;
        if response.status == 404 {
            return Ok(None);
        }
        self.ttml(&text_from_bytes(&response.body), "AMLL TTML DB", request)
            .map(Some)
    }

    pub(super) fn amll(
        &self,
        search: &Search<'_>,
        check: &Check<'_>,
    ) -> Result<LyricsResponse, LyricsError> {
        let request = search.request;
        if let Some(id) = spotify_id(&request.spotify_id)
            && let Some(lyrics) = self.amll_document("spotify-lyrics", id, request, check)?
        {
            return Ok(lyrics);
        }
        // Nearly every document is filed under its NetEase ID as well.
        let id = self.netease_song(search, check)?.to_string();
        self.amll_document("ncm-lyrics", &id, request, check)?
            .ok_or_else(|| LyricsError::NotFound("AMLL TTML DB does not have this song".into()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_catalogue_ids_reach_the_document_path() {
        let id = "7ajpbW6tBpqUI9foCtwlLw";
        assert_eq!(spotify_id(id), Some(id));
        assert_eq!(spotify_id(&format!("spotify:track:{id}")), Some(id));
        for other in [
            "",
            "dQw4w9WgXcQ",
            "../../../../secret/abc",
            "deezer:1234567890123456",
        ] {
            assert_eq!(spotify_id(other), None, "{other}");
        }
    }

    #[test]
    #[ignore = "requires live NetEase and GitHub access"]
    fn live_netease_and_amll_answer_with_word_times() {
        let network = NetworkService::new().unwrap();
        let client = BuiltinLyricsClient::new(&network, "");
        let request = |track: &str, artist: &str, duration: f64| {
            let mut request = SearchRequest {
                track: track.into(),
                artist: artist.into(),
                duration,
                ..SearchRequest::default()
            };
            request.options.apple_elrc_word_sync = true;
            request
        };
        for (provider, source, request) in [
            (
                "netease_music",
                "NetEase",
                request("Perfect", "Ed Sheeran", 263.4),
            ),
            (
                "amll",
                "AMLL TTML DB",
                request("Shape of You", "Ed Sheeran", 233.7),
            ),
        ] {
            let lyrics = client.fetch(provider, &request, &|| Ok(())).unwrap();
            assert_eq!(lyrics.source, source);
            assert!(lyrics.is_synced(), "{provider}");
            assert!(lyrics.lines().len() > 25, "{provider}");
            assert!(lyrics.lines()[3].words.contains('<'), "{provider}");
        }
        let mut request = request("祝福", "YOASOBI", 0.0);
        request.spotify_id = "7ajpbW6tBpqUI9foCtwlLw".into();
        let lyrics = client.fetch("amll", &request, &|| Ok(())).unwrap();
        assert_eq!(
            lyrics.lines()[0].romanization.as_deref(),
            Some("ha ru ka to o ku ni u ka bu ho shi wo")
        );
    }
}
