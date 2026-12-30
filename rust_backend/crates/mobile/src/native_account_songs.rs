//! Songs that play with an account the person linked, for as long as they
//! play: Flutter finds the song and its file, and gets the address on this
//! device to play it from. A source that says no is an answer, not an error.
use mornye_network::NetworkService;
use mornye_providers::lyrics::builtin::{SpotifyPass, set_spotify_pass};
use mornye_spotify::{Failure, SongRequest, Spotify};
use serde_json::{Value, json};
use std::sync::{Mutex, OnceLock, PoisonError};

use crate::data_jobs::string;

static SPOTIFY: OnceLock<Spotify> = OnceLock::new();

pub(crate) fn execute(
    request: &Value,
    check: &(dyn Fn() -> Result<(), String> + Sync),
) -> Result<Value, String> {
    match string(request, "service")? {
        "spotify" => {}
        service => return Err(format!("No songs play with an account at {service}")),
    }
    match string(request, "operation")? {
        "account_songs_open" => {
            let song = song(request)?;
            match spotify()?.open(&song, check) {
                Ok(open) => Ok(json!({
                    "status": "open",
                    "url": open.url,
                    "container": open.container,
                    "bytes": open.bytes,
                })),
                Err(Failure::Cancelled) => Err("request cancelled".into()),
                Err(failure) => Ok(json!({
                    "status": failure.code(),
                    "message": failure.to_string(),
                })),
            }
        }
        "account_songs_lyrics" => {
            let access = string(request, "access")?;
            set_spotify_pass((!access.is_empty()).then(|| SpotifyPass {
                access: access.into(),
                badge: string(request, "badge").unwrap_or_default().into(),
            }));
            Ok(json!({"status": "ready"}))
        }
        "account_songs_speaker" => {
            let made = spotify()?.speaker_sign_in(
                string(request, "access")?,
                string(request, "device")?,
                string(request, "user")?,
                string(request, "speaker")?,
                string(request, "speaker_key")?,
                check,
            );
            made.map(|made| json!({"blob": made.blob, "key": made.key}))
                .map_err(|failure| failure.to_string())
        }
        "account_songs_sign_out" => {
            if let Some(spotify) = SPOTIFY.get() {
                spotify.sign_out();
            }
            Ok(json!({"status": "signed_out"}))
        }
        operation => Err(format!("Unknown native data operation: {operation}")),
    }
}

/// Started with the first song that needs it.
fn spotify() -> Result<&'static Spotify, String> {
    static STARTING: Mutex<()> = Mutex::new(());
    let _one = STARTING.lock().unwrap_or_else(PoisonError::into_inner);
    if let Some(spotify) = SPOTIFY.get() {
        return Ok(spotify);
    }
    let started = NetworkService::new()
        .map_err(|error| error.to_string())
        .and_then(|network| Spotify::new(&network).map_err(|error| error.to_string()))?;
    Ok(SPOTIFY.get_or_init(|| started))
}

fn song(request: &Value) -> Result<SongRequest, String> {
    let addresses = request
        .get("addresses")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .filter(|address| address.starts_with("https://"))
        .map(str::to_owned)
        .collect::<Vec<_>>();
    if addresses.is_empty() {
        return Err("Missing native data field: addresses".into());
    }
    Ok(SongRequest {
        access: string(request, "access")?.into(),
        device: string(request, "device")?.into(),
        track: id(request, "track")?,
        file: id(request, "file")?,
        addresses,
        samples: request.get("samples").and_then(Value::as_bool) == Some(true),
    })
}

/// The bytes written as hex in the field `name`.
fn id<const N: usize>(request: &Value, name: &str) -> Result<[u8; N], String> {
    let wrong = || format!("Invalid native data field: {name}");
    let hex = string(request, name)?;
    if hex.len() != N * 2 || !hex.bytes().all(|digit| digit.is_ascii_hexdigit()) {
        return Err(wrong());
    }
    let mut bytes = [0; N];
    for (byte, pair) in bytes.iter_mut().zip(hex.as_bytes().as_chunks::<2>().0) {
        let pair = std::str::from_utf8(pair).map_err(|_| wrong())?;
        *byte = u8::from_str_radix(pair, 16).map_err(|_| wrong())?;
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn request() -> Value {
        json!({
            "operation": "account_songs_open",
            "service": "spotify",
            "access": "token",
            "device": "device",
            "track": "00112233445566778899aabbccddeeff",
            "file": "000102030405060708090a0b0c0d0e0f10111213",
            "addresses": ["https://media.example.invalid/song", "http://plain.example.invalid"],
            "samples": true,
        })
    }

    #[test]
    fn a_request_names_the_song_its_file_and_where_that_lies() {
        let song = song(&request()).unwrap();
        assert_eq!((song.track[1], song.track[15]), (0x11, 0xff));
        assert_eq!((song.file[1], song.file[19]), (1, 0x13));
        assert_eq!(song.addresses, ["https://media.example.invalid/song"]);
        assert!(song.samples);
    }

    #[test]
    fn a_request_without_all_of_it_is_refused() {
        for (field, value) in [
            ("track", json!("0011")),
            ("track", json!("zz112233445566778899aabbccddeeff")),
            ("file", json!(null)),
            ("addresses", json!(["http://plain.example.invalid"])),
            ("access", json!(7)),
            ("service", json!("example")),
        ] {
            let mut request = request();
            request[field] = value;
            assert!(execute(&request, &|| Ok(())).is_err(), "{field}");
        }
    }

    #[test]
    fn the_lyrics_search_gets_a_sign_in_and_loses_it() {
        for access in ["token", ""] {
            let request = json!({
                "operation": "account_songs_lyrics", "service": "spotify", "access": access,
            });
            assert_eq!(
                execute(&request, &|| Ok(())),
                Ok(json!({"status": "ready"}))
            );
        }
    }

    #[test]
    fn a_song_nobody_waits_for_is_not_asked_for() {
        let cancelled = execute(&request(), &|| Err("cancelled".into()));
        assert_eq!(cancelled, Err("request cancelled".into()));
        let signed_out = execute(
            &json!({"operation": "account_songs_sign_out", "service": "spotify"}),
            &|| Ok(()),
        );
        assert_eq!(signed_out, Ok(json!({"status": "signed_out"})));
    }
}
