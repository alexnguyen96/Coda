//! The lyrics in Spotify's own apps: lines with the time each begins, and
//! where it has them, the time of each word.
use super::{ApplePayload, PaxLine, format_apple_payload, ttml::push};
use crate::lyrics::{LyricsLine, LyricsResponse};
use serde::{Deserialize, Deserializer};

const NAME: &str = "Spotify";

#[derive(Default, Deserialize)]
#[serde(default)]
struct Answer {
    lyrics: Lyrics,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Lyrics {
    sync_type: String,
    lines: Vec<Line>,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Line {
    #[serde(deserialize_with = "millis")]
    start_time_ms: i64,
    #[serde(deserialize_with = "millis")]
    end_time_ms: i64,
    words: String,
    syllables: Option<Vec<Syllable>>,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Syllable {
    #[serde(deserialize_with = "millis")]
    start_time_ms: i64,
    #[serde(deserialize_with = "millis")]
    end_time_ms: i64,
    words: String,
}

/// Its numbers come as text; 0 stands for none.
fn millis<'de, D: Deserializer<'de>>(deserializer: D) -> Result<i64, D::Error> {
    Ok(match serde_json::Value::deserialize(deserializer)? {
        serde_json::Value::String(text) => text.parse().unwrap_or_default(),
        value => value.as_i64().unwrap_or_default(),
    }
    .max(0))
}

/// It shows a note where nobody sings.
fn sung(words: &str) -> bool {
    !words.chars().all(|ch| ch == '♪' || ch.is_whitespace())
}

/// The lines word by word; None when the words lack their times.
fn word_lines(lines: &[Line]) -> Option<Vec<PaxLine>> {
    let mut timed = Vec::new();
    for line in lines.iter().filter(|line| sung(&line.words)) {
        let syllables = line.syllables.as_deref().unwrap_or_default();
        let mut words = Vec::new();
        for (index, syllable) in syllables.iter().enumerate() {
            let end = match syllable.end_time_ms {
                0 => syllables
                    .get(index + 1)
                    .map_or(line.end_time_ms, |next| next.start_time_ms),
                end => end,
            };
            push(
                &mut words,
                &syllable.words,
                Some(syllable.start_time_ms),
                (end > syllable.start_time_ms).then_some(end),
            );
        }
        // Syllables that leave out words would hide a part of the line.
        let spelled = |text: &str| text.split_whitespace().collect::<String>();
        let all: String = syllables.iter().map(|part| part.words.as_str()).collect();
        if words.is_empty() || spelled(&all) != spelled(&line.words) {
            return None;
        }
        timed.push(PaxLine {
            text: Some(words),
            timestamp: line.start_time_ms as isize,
            endtime: line.end_time_ms as isize,
            ..PaxLine::default()
        });
    }
    (!timed.is_empty()).then_some(timed)
}

/// What Spotify answered for one song. `Ok(None)` means it has no lyrics.
pub fn spotify_lyrics(raw: &str, word_timing: bool) -> Result<Option<LyricsResponse>, String> {
    let answer: Answer =
        serde_json::from_str(raw).map_err(|_| "invalid Spotify lyrics response".to_owned())?;
    let Lyrics { sync_type, lines } = answer.lyrics;
    if !lines.iter().any(|line| sung(&line.words)) {
        return Ok(None);
    }
    if sync_type == "UNSYNCED" {
        let text: Vec<_> = lines.iter().map(|line| line.words.trim()).collect();
        return Ok(Some(LyricsResponse::from_text(
            &text.join("\n"),
            NAME,
            NAME,
        )));
    }
    if word_timing && let Some(words) = word_lines(&lines) {
        let payload = ApplePayload {
            kind: "Syllable".into(),
            content: Some(words),
            ..ApplePayload::default()
        };
        let text = format_apple_payload(&payload, NAME, false, true)?;
        return Ok(Some(LyricsResponse::from_text(&text, NAME, NAME)));
    }
    let next: Vec<_> = lines
        .iter()
        .skip(1)
        .map(|line| line.start_time_ms)
        .collect();
    Ok(Some(LyricsResponse {
        lines: Some(
            lines
                .iter()
                .enumerate()
                .filter(|(_, line)| sung(&line.words))
                .map(|(index, line)| LyricsLine {
                    start_time_ms: line.start_time_ms,
                    words: line.words.trim().into(),
                    end_time_ms: match line.end_time_ms {
                        0 => next.get(index).copied().unwrap_or_default(),
                        end => end,
                    },
                    ..LyricsLine::default()
                })
                .collect(),
        ),
        sync_type: "LINE_SYNCED".into(),
        provider: NAME.into(),
        source: NAME.into(),
        ..LyricsResponse::default()
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    fn read(sync_type: &str, lines: Value, word_timing: bool) -> Option<LyricsResponse> {
        let answer = json!({
            "lyrics": {"syncType": sync_type, "lines": lines, "language": "en"},
            "colors": {"background": -9013642},
        });
        spotify_lyrics(&answer.to_string(), word_timing).unwrap()
    }

    #[test]
    fn lines_have_the_time_they_begin_and_end() {
        let lyrics = read(
            "LINE_SYNCED",
            json!([
                {"startTimeMs": "960", "words": "One two ", "syllables": [], "endTimeMs": "0"},
                {"startTimeMs": "4020", "words": "♪", "syllables": [], "endTimeMs": "0"},
                {"startTimeMs": "8000", "words": "Three", "endTimeMs": "9000"},
                {"startTimeMs": "10000", "words": "", "endTimeMs": "0"}
            ]),
            true,
        )
        .unwrap();
        let lines: Vec<_> = lyrics
            .lines()
            .iter()
            .map(|line| (line.start_time_ms, line.words.as_str(), line.end_time_ms))
            .collect();
        assert_eq!(lines, [(960, "One two", 4020), (8000, "Three", 9000)]);
        assert_eq!(lyrics.sync_type, "LINE_SYNCED");
        assert_eq!(
            (lyrics.provider.as_str(), lyrics.source.as_str()),
            (NAME, NAME)
        );
    }

    #[test]
    fn words_keep_their_times_when_all_are_there() {
        let line = |syllables: Value| json!([{"startTimeMs": "1000", "words": "One two", "endTimeMs": "3000", "syllables": syllables}]);
        let whole = json!([
            {"startTimeMs": "1000", "words": "One "},
            {"startTimeMs": 2000, "words": "two", "endTimeMs": "2500"}
        ]);
        let timed = read("SYLLABLE_SYNCED", line(whole.clone()), true).unwrap();
        assert_eq!(
            timed.lines()[0].words,
            "<00:01.00>One <00:02.00><00:02.00>two<00:02.50>"
        );
        let plain = read("SYLLABLE_SYNCED", line(whole), false).unwrap();
        assert_eq!(plain.lines()[0].words, "One two");
        let part = json!([{"startTimeMs": "1000", "words": "One"}]);
        let lines = read("SYLLABLE_SYNCED", line(part), true).unwrap();
        assert_eq!(lines.lines()[0].words, "One two");
    }

    #[test]
    fn plain_empty_and_broken_answers() {
        let plain = read(
            "UNSYNCED",
            json!([{"startTimeMs": "0", "words": "One"}, {"startTimeMs": "0", "words": "Two"}]),
            true,
        )
        .unwrap();
        assert_eq!(plain.sync_type, "UNSYNCED");
        assert_eq!(plain.plain_lyrics, "One\nTwo");
        assert!(
            read(
                "LINE_SYNCED",
                json!([{"startTimeMs": "0", "words": "♪"}]),
                true
            )
            .is_none()
        );
        assert!(read("LINE_SYNCED", json!([]), true).is_none());
        assert!(spotify_lyrics("<html>", true).is_err());
    }
}
