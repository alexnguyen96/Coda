//! Where the beats and the bars of a stretch of a song are, for AutoMix: a
//! tempo and a first beat that say when every other one comes.

use crate::native_audio_analysis::{AutoMixBeatGrid, analyze_automix_pcm, read_bounded};
use crate::native_beat_model::{
    BEAT_FRAMES_PER_SECOND, BEAT_SAMPLE_RATE, BeatActivity, hear_beats,
};
use serde::Serialize;

const MAX_PCM_BYTES: usize = BEAT_SAMPLE_RATE * 2 * 31;
/// Fewer beats than this tell no tempo.
const FEWEST_BEATS: usize = 8;
/// How far a beat may be from its place, in seconds.
const NEAR: f64 = 0.05;
/// Tempos in which people count. A faster or slower one is halved or doubled.
const SLOWEST: f64 = 60.0;
const FASTEST: f64 = 180.0;

/// Which end of a stretch is mixed. Where the tempo of a song wanders, only
/// the half next to it counts.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MixedEnd {
    Start,
    End,
}

/// Times are in seconds from the start of the stretch.
#[derive(Debug, Default, PartialEq, Serialize)]
pub struct SongGrid {
    pub bpm: f64,
    /// The first beat.
    pub phase: f64,
    pub confidence: f64,
    pub first_sound: f64,
    pub last_sound: f64,
    /// The beats of a bar; 0 when that is not clear.
    pub bar: usize,
    /// The first beat that begins a bar, where [`Self::bar`] is known.
    pub downbeat: f64,
}

pub fn analyze_song_grid_file(
    path: &str,
    end: MixedEnd,
    check: &dyn Fn() -> Result<(), String>,
) -> Result<SongGrid, String> {
    analyze_song_grid(&read_bounded(path, MAX_PCM_BYTES, check)?, end, check)
}

/// Takes mono s16le samples at [`BEAT_SAMPLE_RATE`]. Where the network hears
/// no steady beat, the plain measure of [`analyze_automix_pcm`] counts.
pub fn analyze_song_grid(
    pcm: &[u8],
    end: MixedEnd,
    check: &dyn Fn() -> Result<(), String>,
) -> Result<SongGrid, String> {
    check()?;
    let samples: Vec<f32> = (pcm.as_chunks::<2>().0.iter())
        .map(|bytes| f32::from(i16::from_le_bytes(*bytes)) / 32768.0)
        .collect();
    let (first_sound, last_sound) = audible(&samples);
    let heard = grid_of(&hear_beats(&samples, check)?, first_sound, last_sound, end);
    let grid = match heard {
        Some(grid) if grid.confidence >= 0.5 => grid,
        heard => {
            let plain = plain_grid(&samples, check)?;
            match heard {
                Some(grid) if grid.confidence >= plain.confidence => grid,
                _ => SongGrid {
                    bpm: plain.bpm,
                    phase: plain.phase,
                    confidence: plain.confidence,
                    ..SongGrid::default()
                },
            }
        }
    };
    Ok(SongGrid {
        first_sound,
        last_sound,
        ..grid
    })
}

fn plain_grid(
    samples: &[f32],
    check: &dyn Fn() -> Result<(), String>,
) -> Result<AutoMixBeatGrid, String> {
    // That one takes half the rate, and no more than 25 seconds.
    let half: Vec<u8> = (samples.as_chunks::<2>().0.iter())
        .take(11_025 * 25)
        .flat_map(|[a, b]| (((a + b) * 16384.0).round() as i16).to_le_bytes())
        .collect();
    analyze_automix_pcm(&half, check)
}

/// When the first and the last sound is heard that is not 40 dB below the
/// loudest.
fn audible(samples: &[f32]) -> (f64, f64) {
    const PART: usize = BEAT_SAMPLE_RATE / 100;
    let energy: Vec<f32> = samples
        .chunks(PART)
        .map(|part| part.iter().map(|value| value * value).sum::<f32>() / PART as f32)
        .collect();
    let floor = energy.iter().copied().fold(0.0, f32::max) * 1e-4;
    let heard = |value: &f32| *value > floor.max(1e-7);
    let seconds = |parts: usize| parts as f64 * PART as f64 / BEAT_SAMPLE_RATE as f64;
    match (
        energy.iter().position(heard),
        energy.iter().rposition(heard),
    ) {
        (Some(first), Some(last)) => (seconds(first), seconds(last + 1)),
        _ => (0.0, 0.0),
    }
}

/// A moment the network is sure of, and how sure.
#[derive(Clone, Copy, Debug)]
struct Hit {
    time: f64,
    weight: f64,
}

/// The highest points of `activity` that are more likely than not, one within
/// 70 ms at most.
fn hits(activity: &[f32]) -> Vec<Hit> {
    let value = |index: usize| f64::from(activity[index]);
    (0..activity.len())
        .filter(|&index| {
            let around = index.saturating_sub(3)..(index + 4).min(activity.len());
            activity[index] > 0.0
                && around.clone().all(|other| {
                    activity[other] < activity[index]
                        || (activity[other] == activity[index] && other >= index)
                })
        })
        .map(|index| {
            // Between frames, the top of the parabola through its neighbors.
            let (before, here) = (value(index.saturating_sub(1)), value(index));
            let after = value((index + 1).min(activity.len() - 1));
            let bend = before - 2.0 * here + after;
            let shift = if bend < 0.0 {
                (0.5 * (before - after) / bend).clamp(-0.5, 0.5)
            } else {
                0.0
            };
            Hit {
                time: (index as f64 + shift) / BEAT_FRAMES_PER_SECOND,
                weight: 1.0 / (1.0 + (-here).exp()),
            }
        })
        .collect()
}

/// Beats at `phase` and every `period` from there.
#[derive(Clone, Copy, Debug)]
struct Line {
    period: f64,
    phase: f64,
}

impl Line {
    fn place(&self, time: f64) -> f64 {
        ((time - self.phase) / self.period).round()
    }

    fn distance(&self, time: f64) -> f64 {
        (time - self.phase - self.place(time) * self.period).abs()
    }

    /// The line closest to `beats`, each with its place on it.
    fn through(beats: &[(f64, Hit)]) -> Option<Self> {
        let total: f64 = beats.iter().map(|(_, hit)| hit.weight).sum();
        let mean = |of: &dyn Fn(&(f64, Hit)) -> f64| {
            beats
                .iter()
                .map(|beat| of(beat) * beat.1.weight)
                .sum::<f64>()
                / total
        };
        let (place, time) = (mean(&|beat| beat.0), mean(&|beat| beat.1.time));
        let spread = mean(&|beat| (beat.0 - place).powi(2));
        let both = mean(&|beat| (beat.0 - place) * (beat.1.time - time));
        let period = both / spread;
        (spread > 0.0 && period > 0.1).then_some(Self {
            period,
            phase: time - place * period,
        })
    }

    fn of(beats: &[Hit]) -> Option<Self> {
        if beats.len() < FEWEST_BEATS {
            return None;
        }
        let mut steps: Vec<f64> = beats.windows(2).map(|it| it[1].time - it[0].time).collect();
        steps.sort_by(f64::total_cmp);
        let step = steps[steps.len() / 2];
        // Counted from one beat to the next, a wrong tempo cannot add up.
        let mut place = 0.0;
        let mut counted = vec![(0.0, beats[0])];
        for pair in beats.windows(2) {
            place += ((pair[1].time - pair[0].time) / step).round();
            counted.push((place, pair[1]));
        }
        let mut line = Self::through(&counted)?;
        for _ in 0..3 {
            let near: Vec<_> = (beats.iter())
                .filter(|hit| line.distance(hit.time) < 1.4 * NEAR)
                .map(|hit| (line.place(hit.time), *hit))
                .collect();
            if near.len() < FEWEST_BEATS {
                break;
            }
            line = Self::through(&near)?;
        }
        Some(line)
    }

    /// How well the line says when the beats come, 0 to 1: as few beats may
    /// be missing as there may be others between them, and close to it.
    fn confidence(&self, beats: &[Hit], from: f64, to: f64) -> f64 {
        let mut distances: Vec<f64> = beats.iter().map(|hit| self.distance(hit.time)).collect();
        distances.sort_by(f64::total_cmp);
        let near = distances
            .iter()
            .filter(|distance| **distance < NEAR)
            .count() as f64;
        let expected = ((to - from) / self.period).max(1.0);
        let share = (near / expected).min(near / beats.len() as f64).min(1.0);
        let off = distances[distances.len() / 2];
        let exact = 1.0 - ((off - 0.012) / 0.03).clamp(0.0, 1.0);
        let sure = beats.iter().map(|hit| hit.weight).sum::<f64>() / beats.len() as f64;
        share * exact * (0.5 + 0.5 * sure)
    }
}

fn grid_of(heard: &BeatActivity, first: f64, last: f64, end: MixedEnd) -> Option<SongGrid> {
    let (beats, downbeats) = (hits(&heard.beat), hits(&heard.downbeat));
    let within = |from: f64, to: f64| {
        let part: Vec<Hit> = (beats.iter().copied())
            .filter(|hit| (from - NEAR..=to + NEAR).contains(&hit.time))
            .collect();
        let line = Line::of(&part)?;
        // A song may begin or end without a beat; it is measured between.
        let (from, to) = (from.max(part[0].time), to.min(part[part.len() - 1].time));
        let confidence = line.confidence(&part, from, to);
        Some((line, confidence))
    };
    let whole = within(first, last);
    let half = (first + last) / 2.0;
    let near = match (whole, end) {
        (Some((_, confidence)), _) if confidence >= 0.55 => None,
        (_, MixedEnd::Start) => within(first, half),
        (_, MixedEnd::End) => within(half, last),
    };
    let (line, confidence) = match (whole, near) {
        (Some(whole), Some(near)) if near.1 > whole.1 => near,
        (None, Some(near)) => near,
        (whole, _) => whole?,
    };
    Some(with_bars(line, confidence, &downbeats))
}

/// Finds the bars on `line`, and halves or doubles a tempo nobody counts in.
fn with_bars(line: Line, confidence: f64, downbeats: &[Hit]) -> SongGrid {
    let on_line: Vec<(i64, f64)> = (downbeats.iter())
        .filter(|hit| line.distance(hit.time) < 1.4 * NEAR)
        .map(|hit| (line.place(hit.time) as i64, hit.weight))
        .collect();
    let total: f64 = on_line.iter().map(|(_, weight)| weight).sum();
    // The share of first beats that agree on one place in bars of `length`.
    let agree = |length: i64| {
        (0..length)
            .map(|place| {
                let votes = on_line
                    .iter()
                    .filter(|(at, _)| at.rem_euclid(length) == place);
                (place, votes.map(|(_, weight)| weight).sum::<f64>() / total)
            })
            .fold(
                (0, 0.0),
                |best, next| if next.1 > best.1 { next } else { best },
            )
    };
    let (mut bar, mut place) = (0, 0);
    if on_line.len() >= 3 {
        let (four, three) = (agree(4), agree(3));
        if four.1 >= 0.65 && four.1 + 0.1 >= three.1 {
            (bar, place) = (4, four.0);
        } else if three.1 >= 0.75 {
            (bar, place) = (3, three.0);
        }
    }
    let mut period = line.period;
    let mut phase = line.phase + place as f64 * period;
    if 60.0 / period > FASTEST && bar != 3 {
        period *= 2.0;
        bar /= 2;
    } else if 60.0 / period < SLOWEST {
        period /= 2.0;
        bar *= 2;
    }
    // Both begin with the first one inside the stretch.
    let downbeat = if bar > 0 {
        phase.rem_euclid(period * bar as f64)
    } else {
        0.0
    };
    phase = phase.rem_euclid(period);
    SongGrid {
        bpm: 60.0 / period,
        phase,
        confidence,
        bar,
        downbeat,
        ..SongGrid::default()
    }
}

#[cfg(test)]
#[path = "native_beat_grid_tests.rs"]
mod tests;
