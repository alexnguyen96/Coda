//! The lyrics in Spotify's own apps, for a listener who linked an account.
//!
//! Spotify documents none of this. The addresses are those that librespot
//! (https://github.com/librespot-org/librespot) has written down.
use super::*;
use mornye_core::lyrics::payloads;
use serde::Deserialize;
use std::sync::{PoisonError, RwLock};

const HOST: &str = "https://spclient.wg.spotify.com";

/// How many songs are looked at to find the one meant.
const LOOKS: usize = 6;

/// What a request goes out with in the name of the listener. The app renews
/// it before it asks for lyrics; it stays out of every log and answer.
#[derive(Clone, Eq, PartialEq)]
pub struct SpotifyPass {
    pub access: String,
    /// What the service calls a client token.
    pub badge: String,
}

static PASS: RwLock<Option<SpotifyPass>> = RwLock::new(None);

/// Sets what Spotify is asked with, or with none that nobody is linked.
pub fn set_spotify_pass(pass: Option<SpotifyPass>) {
    *PASS.write().unwrap_or_else(PoisonError::into_inner) = pass;
}

fn pass() -> Option<SpotifyPass> {
    PASS.read().unwrap_or_else(PoisonError::into_inner).clone()
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Found {
    pages: Vec<Page>,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Page {
    tracks: Vec<Entry>,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Entry {
    uri: String,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Song {
    name: String,
    artist: Vec<Artist>,
    /// In milliseconds.
    duration: f64,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Artist {
    name: String,
}

/// Only a catalogue ID ever becomes part of an address.
pub(super) fn spotify_id(id: &str) -> Option<&str> {
    let id = id.trim();
    let id = id.strip_prefix("spotify:track:").unwrap_or(id);
    (id.len() == 22 && id.bytes().all(|byte| byte.is_ascii_alphanumeric())).then_some(id)
}

/// The 16 bytes behind a catalogue ID, in hex, as its records are named.
fn hex_id(id: &str) -> Option<String> {
    const DIGITS: &[u8] = b"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
    id.bytes()
        .try_fold(0_u128, |value, byte| {
            let digit = DIGITS.iter().position(|&digit| digit == byte)?;
            value.checked_mul(62)?.checked_add(digit as u128)
        })
        .map(|value| format!("{value:032x}"))
}

/// Answers for a path; None when nothing is there.
type Ask<'a> = dyn FnMut(&str) -> Result<Option<Vec<u8>>, LyricsError> + 'a;

fn read<T: Default + serde::de::DeserializeOwned>(
    ask: &mut Ask<'_>,
    path: &str,
) -> Result<T, LyricsError> {
    let Some(body) = ask(path)? else {
        return Ok(T::default());
    };
    serde_json::from_slice(&body)
        .map_err(|_| LyricsError::Unavailable("invalid Spotify response".into()))
}

fn song(search: &Search<'_>, check: &Check<'_>, ask: &mut Ask<'_>) -> Result<String, LyricsError> {
    let mut seen = Vec::new();
    search.find(check, |query| {
        let words: String = url::form_urlencoded::byte_serialize(query.as_bytes()).collect();
        let found: Found = read(ask, &format!("/context-resolve/v1/spotify:search:{words}"))?;
        let mut best = None;
        for entry in found.pages.iter().flat_map(|page| &page.tracks) {
            let Some(id) = entry
                .uri
                .starts_with("spotify:track:")
                .then(|| spotify_id(&entry.uri))
                .flatten()
            else {
                continue;
            };
            if seen.iter().any(|known| known == id) {
                continue;
            }
            if seen.len() == LOOKS {
                break;
            }
            seen.push(id.to_owned());
            let Some(record) = hex_id(id) else { continue };
            let song: Song = read(
                ask,
                &format!("/metadata/4/track/{record}?market=from_token"),
            )?;
            let artists: Vec<_> = song.artist.iter().map(|by| by.name.as_str()).collect();
            let rank = search.rank(&song.name, &artists.join(", "), song.duration / 1000.0);
            // The first of equals, in the order the service gave them.
            if rank.is_some() && rank > best.as_ref().and_then(|(rank, _)| *rank) {
                best = Some((rank, id.to_owned()));
            }
        }
        Ok(best.map(|(_, id)| id))
    })
}

fn lyrics(
    search: &Search<'_>,
    check: &Check<'_>,
    ask: &mut Ask<'_>,
) -> Result<LyricsResponse, LyricsError> {
    let id = match spotify_id(&search.request.spotify_id) {
        Some(id) => id.to_owned(),
        None => song(search, check, ask)?,
    };
    ask(&format!("/color-lyrics/v2/track/{id}"))?
        .map(|body| {
            payloads::spotify_lyrics(
                &text_from_bytes(&body),
                search.request.options.apple_elrc_word_sync,
            )
        })
        .transpose()
        .map_err(LyricsError::Unavailable)?
        .flatten()
        .ok_or_else(|| LyricsError::NotFound("Spotify has no lyrics for this song".into()))
}

impl BuiltinLyricsClient {
    pub(super) fn spotify(
        &self,
        search: &Search<'_>,
        check: &Check<'_>,
    ) -> Result<LyricsResponse, LyricsError> {
        let pass = pass().ok_or_else(|| LyricsError::NotFound("Spotify is not linked".into()))?;
        lyrics(search, check, &mut |path| {
            let endpoint = format!("{HOST}{path}");
            let mut get = Request::new(&endpoint);
            get.headers
                .insert("Authorization".into(), format!("Bearer {}", pass.access));
            if !pass.badge.is_empty() {
                get.headers
                    .insert("Client-Token".into(), pass.badge.clone());
            }
            get.allowed = &[200, 404];
            get.max_bytes = 2 << 20;
            get.unavailable_errors = true;
            get.isolated = true;
            let response = self.http.get(get, check)?;
            Ok((response.status == 200).then_some(response.body))
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    const LIVE: &str = "4uLU6hMCjMI75M1A2tKUQC";
    const STUDIO: &str = "7ajpbW6tBpqUI9foCtwlLw";

    fn request(id: &str) -> SearchRequest {
        SearchRequest {
            spotify_id: id.into(),
            track: "Song & Dance".into(),
            artist: "Ann".into(),
            duration: 200.0,
            ..SearchRequest::default()
        }
    }

    fn record(name: &str, seconds: u32) -> Value {
        json!({"name": name, "artist": [{"name": "Ann"}, {"name": "Bob"}], "duration": seconds * 1000})
    }

    /// Runs a search against made-up answers; gives what it asked for too.
    fn run(
        request: &SearchRequest,
        lyrics_of: &str,
    ) -> (Result<LyricsResponse, LyricsError>, Vec<String>) {
        let mut asked = Vec::new();
        let result = lyrics(
            &Search::new("spotify_account", request, true),
            &|| Ok(()),
            &mut |path| {
                asked.push(path.to_owned());
                let answer = if path.contains("/spotify:search:") {
                    json!({"pages": [{"tracks": [
                        {"uri": "spotify:artist:4uLU6hMCjMI75M1A2tKUQC"},
                        {"uri": format!("spotify:track:{LIVE}")},
                        {"uri": format!("spotify:track:{STUDIO}")},
                    ]}]})
                } else if path.contains(&hex_id(LIVE).unwrap()) {
                    record("Song & Dance", 290)
                } else if path.contains(&hex_id(STUDIO).unwrap()) {
                    record("Song & Dance", 201)
                } else if path.ends_with(lyrics_of) {
                    json!({"lyrics": {"syncType": "LINE_SYNCED", "lines": [
                        {"startTimeMs": "960", "words": "One", "endTimeMs": "0"}
                    ]}})
                } else {
                    return Ok(None);
                };
                Ok(Some(answer.to_string().into_bytes()))
            },
        );
        (result, asked)
    }

    #[test]
    fn a_known_song_is_asked_for_at_once() {
        let (lyrics, asked) = run(&request(&format!("spotify:track:{LIVE}")), LIVE);
        assert_eq!(lyrics.unwrap().lines()[0].words, "One");
        assert_eq!(asked, [format!("/color-lyrics/v2/track/{LIVE}")]);
    }

    #[test]
    fn another_song_is_found_by_name_and_length() {
        for id in ["", "deezer:12345", "../../../../secret/abc"] {
            let (lyrics, asked) = run(&request(id), STUDIO);
            assert_eq!(lyrics.unwrap().source, "Spotify", "{id}");
            assert!(asked[0].starts_with("/context-resolve/v1/spotify:search:"));
            assert!(asked[0].contains("%26"), "{}", asked[0]);
            assert_eq!(
                asked.last().unwrap(),
                &format!("/color-lyrics/v2/track/{STUDIO}")
            );
        }
    }

    #[test]
    fn a_song_without_lyrics_or_of_another_length_has_none() {
        let (lyrics, _) = run(&request(LIVE), STUDIO);
        assert!(matches!(lyrics, Err(LyricsError::NotFound(_))));
        let mut other = request("");
        other.duration = 100.0;
        let (lyrics, asked) = run(&other, STUDIO);
        assert!(matches!(lyrics, Err(LyricsError::NotFound(_))));
        // Each song is looked at once, whatever the words of the search.
        let looks = asked.iter().filter(|path| path.contains("/metadata/"));
        assert_eq!(looks.count(), 2);
    }

    #[test]
    fn only_catalogue_ids_reach_an_address() {
        assert_eq!(spotify_id(STUDIO), Some(STUDIO));
        assert_eq!(spotify_id(&format!("spotify:track:{STUDIO}")), Some(STUDIO));
        for other in [
            "",
            "dQw4w9WgXcQ",
            "../../../../secret/abc",
            "deezer:1234567890123456",
        ] {
            assert_eq!(spotify_id(other), None, "{other}");
        }
        assert_eq!(
            hex_id("0000000000000000000010").unwrap(),
            format!("{:032x}", 62)
        );
        assert_eq!(hex_id("ZZZZZZZZZZZZZZZZZZZZZZ"), None);
    }

    #[test]
    fn nobody_linked_finds_nothing() {
        let network = NetworkService::new().unwrap();
        let client = BuiltinLyricsClient::new(&network, "");
        let result = client.fetch("spotify_account", &request(LIVE), &|| Ok(()));
        assert!(matches!(result, Err(LyricsError::NotFound(_))));
    }
}
