//! NetEase Cloud Music's lyrics: a line-timed text, for many songs a second
//! one with the time of each word, and romanized lines beside them.
use super::{ApplePayload, PaxDetail, PaxLine, format_apple_payload, ttml::push};
use crate::lyrics::{LyricsResponse, lrc};
use regex::Regex;
use serde::Deserialize;
use std::collections::HashMap;
use std::sync::LazyLock;

const NAME: &str = "NetEase";

#[derive(Default, Deserialize)]
#[serde(default)]
struct Part {
    lyric: Option<String>,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Lyrics {
    code: i64,
    pure_music: bool,
    lrc: Option<Part>,
    yrc: Option<Part>,
    romalrc: Option<Part>,
    yromalrc: Option<Part>,
}

fn text(part: &Option<Part>) -> &str {
    part.as_ref()
        .and_then(|part| part.lyric.as_deref())
        .unwrap_or_default()
}

/// `[start,length](start,length,0)word (start,length,0)word`, in milliseconds.
static WORD_LINE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^\[([0-9]{1,9}),([0-9]{1,9})\](.*)$").unwrap());
static WORD: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\(([0-9]{1,9}),([0-9]{1,9}),[0-9]+\)").unwrap());

/// Who wrote, played or published the song, which the service puts among the
/// lines: "作曲 : Name", "Produced by: Name".
static CREDIT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?ix)^\s*[^:：]{0,24}
        (?:[作填][词詞]|作曲|[编編]曲|[词詞]曲|制作|製作|[监監][制製]|混音|母[带帶]|[录錄]音|和[声聲]|吉他|[贝貝]斯|鼓|[键鍵][盘盤]|[钢鋼]琴|弦[乐樂]|出品|[发發]行|企[划劃]|[统統][筹籌]|原唱|翻唱|策[划劃]
        |^\s*[词詞曲]|^\s*(?:op|sp|isrc)|(?:written|composed|lyrics|produced|arranged|mixed|mastered)\ by|producer|composer|lyricist)
        [^:：]{0,24}[:：]",
    )
    .unwrap()
});
static TIME_TAG: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^(?:\[[0-9:.]+\])+").unwrap());

fn is_credit(words: &str) -> bool {
    CREDIT.is_match(words)
}

/// Leaves out the credits before the first and after the last sung line.
fn without_credits<T>(lines: Vec<T>, words: impl Fn(&T) -> String) -> Vec<T> {
    let sung = |line: &T| !is_credit(&words(line));
    let Some(first) = lines.iter().position(sung) else {
        return Vec::new();
    };
    let last = lines.iter().rposition(sung).unwrap_or(first);
    lines.into_iter().take(last + 1).skip(first).collect()
}

fn line_words(line: &PaxLine) -> String {
    line.text
        .iter()
        .flatten()
        .map(|detail| detail.text.as_str())
        .collect()
}

fn word_lines(raw: &str) -> Vec<PaxLine> {
    let mut lines: Vec<PaxLine> = Vec::new();
    // Lines of JSON between them hold credits with links.
    for captures in raw
        .lines()
        .filter_map(|line| WORD_LINE.captures(line.trim()))
    {
        let Ok(start) = captures[1].parse::<isize>() else {
            continue;
        };
        let length = captures[2].parse::<isize>().unwrap_or_default();
        let body = captures.get(3).map_or("", |body| body.as_str());
        let mut words: Vec<PaxDetail> = Vec::new();
        let marks: Vec<_> = WORD.captures_iter(body).collect();
        for (index, mark) in marks.iter().enumerate() {
            let from = mark.get(0).unwrap().end();
            let to = marks
                .get(index + 1)
                .map_or(body.len(), |next| next.get(0).unwrap().start());
            let begin = mark[1].parse::<i64>().ok();
            let end = begin
                .zip(mark[2].parse::<i64>().ok())
                .map(|(begin, length)| begin + length);
            push(&mut words, &body[from..to], begin, end);
        }
        if !words.is_empty() {
            lines.push(PaxLine {
                text: Some(words),
                timestamp: start,
                endtime: start + length,
                ..PaxLine::default()
            });
        }
    }
    lines.sort_by_key(|line| line.timestamp);
    without_credits(lines, line_words)
}

/// The timed lines of `lrc`, or its plain text for a song without times.
fn line_text(raw: &str) -> String {
    let lines: Vec<&str> = raw
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty() && !line.starts_with('{'))
        .collect();
    without_credits(lines, |line| TIME_TAG.replace(line, "").into_owned()).join("\n")
}

/// What the service answered for one song. `Ok(None)` means it has no lyrics.
pub fn netease_lyrics(raw: &str, word_timing: bool) -> Result<Option<LyricsResponse>, String> {
    let answer: Lyrics =
        serde_json::from_str(raw).map_err(|_| "invalid NetEase lyrics response".to_owned())?;
    if answer.code != 200 {
        return Err(format!("NetEase lyrics returned code {}", answer.code));
    }
    if answer.pure_music {
        return Ok(Some(LyricsResponse {
            instrumental: true,
            provider: NAME.into(),
            source: NAME.into(),
            ..LyricsResponse::default()
        }));
    }
    let words = word_lines(text(&answer.yrc));
    let (body, romanized) = if words.is_empty() {
        (line_text(text(&answer.lrc)), text(&answer.romalrc))
    } else {
        let payload = ApplePayload {
            kind: "Syllable".into(),
            content: Some(words),
            ..ApplePayload::default()
        };
        // It names no singers, so the lines carry no vocal sides.
        (
            format_apple_payload(&payload, NAME, false, word_timing)?,
            text(&answer.yromalrc),
        )
    };
    let mut lyrics = LyricsResponse::from_text(&body, NAME, NAME);
    if !lyrics.has_usable_text() {
        return Ok(None);
    }
    let romanized: HashMap<i64, String> = lrc::parse_synced(romanized)
        .unwrap_or_default()
        .into_iter()
        .map(|line| (line.start_time_ms / 10, line.words))
        .collect();
    if lyrics.sync_type == "LINE_SYNCED" {
        for line in lyrics.lines.iter_mut().flatten() {
            line.romanization = romanized.get(&(line.start_time_ms / 10)).cloned();
        }
    }
    Ok(Some(lyrics))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn read(value: serde_json::Value, word_timing: bool) -> Option<LyricsResponse> {
        netease_lyrics(&value.to_string(), word_timing).unwrap()
    }

    #[test]
    fn words_keep_their_times_and_credits_go() {
        let answer = json!({
            "code": 200,
            "lrc": {"lyric": "[00:02.73]unused"},
            "yrc": {"lyric": "{\"t\":0,\"c\":[{\"tx\":\"作词: \"},{\"tx\":\"Name\"}]}\n[0,900](0,400,0)作曲 (400,500,0): Name\n[2730,1100](2730,330,0)I (3060,450,0)fou(3510,60,0)nd (3570,260,0)(yeah)\n[9000,500](9000,0,0) (9000,500,0)me\n[12000,900](12000,900,0)Produced by: Name"},
            "yromalrc": {"lyric": "[00:02.730]ai\n[00:03.000]nothing here"}
        });
        let plain = read(answer.clone(), false).unwrap();
        assert_eq!(plain.sync_type, "LINE_SYNCED");
        assert_eq!(plain.provider, "NetEase");
        let words: Vec<_> = plain
            .lines()
            .iter()
            .map(|line| line.words.as_str())
            .collect();
        assert_eq!(words, ["I found (yeah)", "me"]);
        assert_eq!(plain.lines()[0].start_time_ms, 2730);
        assert_eq!(plain.lines()[0].romanization.as_deref(), Some("ai"));
        assert_eq!(plain.lines()[1].romanization, None);

        let timed = read(answer, true).unwrap();
        assert_eq!(
            timed.lines()[0].words,
            "<00:02.73>I <00:03.06><00:03.06>fou<00:03.51><00:03.51>nd <00:03.57><00:03.57>(yeah)<00:03.83>"
        );
    }

    #[test]
    fn lines_serve_a_song_without_word_times() {
        let lyrics = read(
            json!({
                "code": 200,
                "lrc": {"lyric": "[00:00.000] 作词 : Name\n[00:01.000] 编曲 : Name\n[00:12.500]First: line\n[00:15.000]\n[00:16.000]Second\n[00:20.000]混音：Name\n"},
                "romalrc": {"lyric": "[00:12.500]romanized"}
            }),
            true,
        )
        .unwrap();
        let words: Vec<_> = lyrics
            .lines()
            .iter()
            .map(|line| line.words.as_str())
            .collect();
        assert_eq!(words, ["First: line", "Second"]);
        assert_eq!(lyrics.lines()[0].romanization.as_deref(), Some("romanized"));
    }

    #[test]
    fn plain_instrumental_missing_and_broken_answers() {
        let plain = read(json!({"code": 200, "lrc": {"lyric": "One\nTwo"}}), true).unwrap();
        assert_eq!(plain.sync_type, "UNSYNCED");
        assert_eq!(plain.plain_lyrics, "One\nTwo");
        assert!(
            read(json!({"code": 200, "pureMusic": true}), true)
                .unwrap()
                .instrumental
        );
        assert!(read(json!({"code": 200, "uncollected": true}), true).is_none());
        assert!(read(json!({"code": 200, "lrc": {"lyric": null}}), true).is_none());
        assert!(
            read(
                json!({"code": 200, "lrc": {"lyric": "[00:00.00]作词 : Name"}}),
                true
            )
            .is_none()
        );
        assert!(netease_lyrics(r#"{"code": -447}"#, true).is_err());
        assert!(netease_lyrics("<html>", true).is_err());
    }

    #[test]
    fn a_sung_colon_is_no_credit() {
        for sung in [
            "He said: go",
            "Note to self: breathe",
            "君：いる",
            "Drums and bass",
        ] {
            assert!(!is_credit(sung), "{sung}");
        }
        for credit in [
            "作词 : A",
            "制作人：A",
            "Written by: A",
            "词：A",
            "OP: A",
            "吉他 Guitar: A",
        ] {
            assert!(is_credit(credit), "{credit}");
        }
    }
}
