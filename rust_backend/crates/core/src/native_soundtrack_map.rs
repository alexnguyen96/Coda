//! Finds where each part of a song sounds in the soundtrack of its music
//! video. A video may open with a scene, pause the song for one, or leave a
//! verse out, so the song is compared piece by piece. Flutter decodes both to
//! mono PCM; nothing here plays or fetches anything.

use crate::media::hires::fft::Radix2Fft;
use serde::Serialize;
use std::fs::File;
use std::io::{BufReader, Read};

/// The rate of the mono s16le audio Flutter decodes.
pub const SOUNDTRACK_SAMPLE_RATE: usize = 11_025;
/// Longer audio is no single song and its video.
pub const MAX_SOUNDTRACK_SECONDS: usize = 20 * 60;

const FRAME: usize = 512;
const HOP: usize = 256;
const FPS: f64 = SOUNDTRACK_SAMPLE_RATE as f64 / HOP as f64;
const BANDS: usize = 8;
const LOWEST_HZ: f64 = 100.0;
const HIGHEST_HZ: f64 = 5_000.0;
/// The pieces of the song that are looked for: eight seconds, every four.
const PIECE: usize = 344;
const STEP: usize = PIECE / 2;
/// How far two places may lie apart and still be the same one.
const SLACK: usize = 2;
const PLACES_PER_PIECE: usize = 6;
const MAX_PLACES: usize = 48;
/// Below this a piece only resembles the place it was compared with.
const WEAK: f64 = 0.3;
const STRONG: f64 = 0.45;
/// What moving to another place costs, in pieces that match perfectly.
const MOVE_COST: f64 = 0.6;

type Bands = [Vec<f32>; BANDS];

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct SoundtrackPart {
    pub song_ms: i64,
    pub clip_ms: i64,
    pub length_ms: i64,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct SoundtrackMap {
    /// The parts of the song that the clip has, in the song's order.
    pub parts: Vec<SoundtrackPart>,
    /// The share of the song's audible pieces that were found, 0 to 1.
    pub matched: f64,
}

pub fn map_soundtrack_files(
    song: &str,
    clip: &str,
    check: &dyn Fn() -> Result<(), String>,
) -> Result<SoundtrackMap, String> {
    map_soundtrack(
        &read_onsets(song, check)?,
        &read_onsets(clip, check)?,
        check,
    )
}

/// How much louder each band gets from frame to frame. That survives another
/// encoding, volume and equalizing, unlike the sound itself.
pub struct Onsets {
    bands: Bands,
    frames: usize,
    /// The running sum of the squared values of all bands.
    power: Vec<f64>,
}

fn read_onsets(path: &str, check: &dyn Fn() -> Result<(), String>) -> Result<Onsets, String> {
    check()?;
    let file = File::open(path).map_err(|error| error.to_string())?;
    let info = file.metadata().map_err(|error| error.to_string())?;
    if !info.is_file() {
        return Err("the soundtrack is not a regular file".into());
    }
    if info.len() > (MAX_SOUNDTRACK_SECONDS * SOUNDTRACK_SAMPLE_RATE * 2) as u64 {
        return Err("the soundtrack is too long".into());
    }
    onsets(BufReader::new(file), check)
}

/// Reads mono s16le audio at [`SOUNDTRACK_SAMPLE_RATE`].
pub fn onsets(
    mut pcm: impl Read,
    check: &dyn Fn() -> Result<(), String>,
) -> Result<Onsets, String> {
    let fft = Radix2Fft::new(FRAME);
    let hann: Vec<f64> = (0..FRAME)
        .map(|index| 0.5 - 0.5 * (std::f64::consts::TAU * index as f64 / FRAME as f64).cos())
        .collect();
    let bin_hz = SOUNDTRACK_SAMPLE_RATE as f64 / FRAME as f64;
    let edges: Vec<usize> = (0..=BANDS)
        .map(|band| {
            let hz = LOWEST_HZ * (HIGHEST_HZ / LOWEST_HZ).powf(band as f64 / BANDS as f64);
            (hz / bin_hz).round() as usize
        })
        .collect();
    let mut energy: Bands = Default::default();
    let mut recent = [0.0_f64; FRAME];
    let (mut re, mut im) = (vec![0.0; FRAME], vec![0.0; FRAME]);
    let mut bytes = [0_u8; HOP * 2];
    let most = MAX_SOUNDTRACK_SECONDS * SOUNDTRACK_SAMPLE_RATE / HOP;
    while read_whole(&mut pcm, &mut bytes)? {
        if energy[0].len().is_multiple_of(256) {
            check()?;
        }
        if energy[0].len() >= most {
            return Err("the soundtrack is too long".into());
        }
        recent.copy_within(HOP.., 0);
        for (sample, pair) in recent[FRAME - HOP..]
            .iter_mut()
            .zip(bytes.as_chunks::<2>().0)
        {
            *sample = f64::from(i16::from_le_bytes(*pair)) / 32768.0;
        }
        for ((value, sample), weight) in re.iter_mut().zip(&recent).zip(&hann) {
            *value = sample * weight;
        }
        fft.transform_real(&mut re, &mut im);
        for (band, values) in energy.iter_mut().enumerate() {
            let sum: f64 = (edges[band]..edges[band + 1].max(edges[band] + 1))
                .map(|bin| re[bin] * re[bin] + im[bin] * im[bin])
                .sum();
            values.push(sum as f32);
        }
    }
    let frames = energy[0].len();
    let mut bands: Bands = Default::default();
    for (values, onsets) in energy.iter().zip(&mut bands) {
        check()?;
        *onsets = band_onsets(values);
    }
    let mut power = Vec::with_capacity(frames + 1);
    power.push(0.0);
    for frame in 0..frames {
        let here: f64 = bands
            .iter()
            .map(|band| f64::from(band[frame]).powi(2))
            .sum();
        power.push(power[frame] + here);
    }
    Ok(Onsets {
        bands,
        frames,
        power,
    })
}

/// Fills `bytes`, or reports that the audio has ended.
fn read_whole(pcm: &mut impl Read, bytes: &mut [u8]) -> Result<bool, String> {
    let mut filled = 0;
    while filled < bytes.len() {
        match pcm.read(&mut bytes[filled..]) {
            Ok(0) => return Ok(false),
            Ok(count) => filled += count,
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => {}
            Err(error) => return Err(error.to_string()),
        }
    }
    Ok(true)
}

/// The rises of one band's loudness, around their local mean and with the
/// same spread in every band.
fn band_onsets(energy: &[f32]) -> Vec<f32> {
    let frames = energy.len();
    let mean = energy.iter().map(|value| f64::from(*value)).sum::<f64>() / frames.max(1) as f64;
    if mean <= 1e-9 {
        return vec![0.0; frames];
    }
    // Quiet noise under the music must not count as much as the music.
    let floor = mean * 1e-3;
    let mut before = floor.ln();
    let mut sums = Vec::with_capacity(frames + 1);
    sums.push(0.0);
    let rises: Vec<f64> = energy
        .iter()
        .map(|value| {
            let now = (f64::from(*value) + floor).ln();
            let rise = (now - before).max(0.0);
            before = now;
            sums.push(sums[sums.len() - 1] + rise);
            rise
        })
        .collect();
    let around = FPS as usize / 2;
    let centred: Vec<f64> = rises
        .iter()
        .enumerate()
        .map(|(frame, rise)| {
            let (start, end) = (frame.saturating_sub(around), frames.min(frame + around + 1));
            rise - (sums[end] - sums[start]) / (end - start) as f64
        })
        .collect();
    let spread = (centred.iter().map(|value| value * value).sum::<f64>() / frames as f64).sqrt();
    if spread <= 1e-9 {
        return vec![0.0; frames];
    }
    centred
        .iter()
        .map(|value| (value / spread) as f32)
        .collect()
}

pub fn map_soundtrack(
    song: &Onsets,
    clip: &Onsets,
    check: &dyn Fn() -> Result<(), String>,
) -> Result<SoundtrackMap, String> {
    if song.frames < PIECE || clip.frames < PIECE {
        return Ok(SoundtrackMap::default());
    }
    let pieces = compare(song, clip, check)?;
    let places = likely_places(&pieces);
    let audible = pieces.iter().filter(|piece| piece.audible).count();
    if places.is_empty() || audible == 0 {
        return Ok(SoundtrackMap::default());
    }
    let path = best_path(&pieces, &places);
    let score = |index: usize| pieces[index].near(path[index]);
    let found = (0..pieces.len())
        .filter(|index| pieces[*index].audible && score(*index) >= STRONG)
        .count();

    let mut parts = Vec::new();
    let mut first = 0;
    let mut starts_at = 0;
    while first < pieces.len() {
        check()?;
        let mut end = first + 1;
        while end < pieces.len() && path[end] == path[first] {
            end += 1;
        }
        let ends_at = if end < pieces.len() {
            turning_point(song, clip, pieces[end - 1].start, path[first], path[end])
        } else {
            song.frames
        };
        let heard = |index: &usize| !pieces[*index].audible || score(*index) >= WEAK;
        let from = (first..end).find(heard);
        let to = (first..end).rev().find(heard);
        if let (Some(from), Some(to)) = (from, to)
            && (first..end).any(|index| pieces[index].audible && score(index) >= STRONG)
        {
            let place = exact_place(&pieces[first..end], path[first]);
            let to_ms = |frames: f64| (frames * 1000.0 / FPS).round() as i64;
            // The clip may begin or end within the song. A part reaches as
            // far as it can, except over pieces that were not found in it.
            let mut start = (starts_at as f64).max(-place);
            let found = pieces[from].start as f64;
            if found - start > PIECE as f64 {
                start = found;
            }
            let mut stop = (ends_at as f64).min(clip.frames as f64 - place);
            let found = (pieces[to].start + PIECE) as f64;
            if stop - found > PIECE as f64 {
                stop = found;
            }
            if stop > start {
                parts.push(SoundtrackPart {
                    song_ms: to_ms(start),
                    clip_ms: to_ms(start + place),
                    length_ms: to_ms(stop - start),
                });
            }
        }
        starts_at = ends_at;
        first = end;
    }
    Ok(SoundtrackMap {
        parts,
        matched: found as f64 / audible as f64,
    })
}

/// How well one piece of the song agrees with the clip at every place. A
/// place is the clip's time less the song's, so it stays the same while both
/// run along.
struct Piece {
    start: usize,
    audible: bool,
    scores: Vec<f32>,
}

impl Piece {
    fn at(&self, place: i64) -> f64 {
        usize::try_from(place + self.start as i64)
            .ok()
            .and_then(|index| self.scores.get(index))
            .map_or(0.0, |score| f64::from(*score))
    }

    fn near(&self, place: i64) -> f64 {
        let slack = SLACK as i64;
        (-slack..=slack)
            .map(|shift| self.at(place + shift))
            .fold(0.0, f64::max)
    }
}

fn compare(
    song: &Onsets,
    clip: &Onsets,
    check: &dyn Fn() -> Result<(), String>,
) -> Result<Vec<Piece>, String> {
    let size = clip.frames.next_power_of_two();
    let fft = Radix2Fft::new(size);
    let bins = size / 2 + 1;
    let mut spectra = Vec::with_capacity(BANDS);
    for band in &clip.bands {
        check()?;
        spectra.push(spectrum(&fft, size, band));
    }
    let usual = song.power[song.frames] / song.frames as f64 * PIECE as f64;
    let mut pieces = Vec::new();
    let last = song.frames - PIECE;
    for start in (0..=last).step_by(STEP) {
        check()?;
        let own = song.power[start + PIECE] - song.power[start];
        if own < usual * 0.02 {
            pieces.push(Piece {
                start,
                audible: false,
                scores: Vec::new(),
            });
            continue;
        }
        let (mut re, mut im) = (vec![0.0; size], vec![0.0; size]);
        for (band, (clip_re, clip_im)) in song.bands.iter().zip(&spectra) {
            let (own_re, own_im) = spectrum(&fft, size, &band[start..start + PIECE]);
            for bin in 0..bins {
                // The clip times the conjugate of the piece, summed over the
                // bands, is the spectrum of their correlation.
                re[bin] += clip_re[bin] * own_re[bin] + clip_im[bin] * own_im[bin];
                im[bin] += clip_im[bin] * own_re[bin] - clip_re[bin] * own_im[bin];
            }
        }
        // A forward transform of the conjugate gives the real result back.
        for value in &mut im[..bins] {
            *value = -*value;
        }
        for bin in bins..size {
            re[bin] = re[size - bin];
            im[bin] = -im[size - bin];
        }
        fft.transform(&mut re, &mut im);
        let scores = (0..=clip.frames - PIECE)
            .map(|index| {
                let other = clip.power[index + PIECE] - clip.power[index];
                // A quiet stretch of the clip resembles nothing.
                let scale = (own * other.max(own * 0.02)).sqrt() * size as f64;
                (re[index] / scale) as f32
            })
            .collect();
        pieces.push(Piece {
            start,
            audible: true,
            scores,
        });
    }
    Ok(pieces)
}

fn spectrum(fft: &Radix2Fft, size: usize, values: &[f32]) -> (Vec<f64>, Vec<f64>) {
    let (mut re, mut im) = (vec![0.0; size], vec![0.0; size]);
    for (target, value) in re.iter_mut().zip(values) {
        *target = f64::from(*value);
    }
    if size >= 4 {
        fft.transform_real(&mut re, &mut im);
    }
    (re, im)
}

/// The places where any piece agrees best, those of the most pieces first.
fn likely_places(pieces: &[Piece]) -> Vec<i64> {
    let mut places: Vec<(i64, f64)> = Vec::new();
    for piece in pieces.iter().filter(|piece| piece.audible) {
        let mut taken: Vec<usize> = Vec::new();
        let mut peaks: Vec<usize> = (0..piece.scores.len())
            .filter(|index| {
                let score = piece.scores[*index];
                f64::from(score) >= WEAK
                    && (*index == 0 || piece.scores[index - 1] <= score)
                    && piece.scores.get(index + 1).is_none_or(|next| *next < score)
            })
            .collect();
        peaks.sort_by(|first, second| piece.scores[*second].total_cmp(&piece.scores[*first]));
        for peak in peaks {
            if taken.len() == PLACES_PER_PIECE {
                break;
            }
            if taken.iter().any(|other| other.abs_diff(peak) <= SLACK) {
                continue;
            }
            taken.push(peak);
            let place = peak as i64 - piece.start as i64;
            let score = f64::from(piece.scores[peak]);
            match places
                .iter_mut()
                .find(|(other, _)| other.abs_diff(place) <= SLACK as u64)
            {
                Some((_, total)) => *total += score,
                None => places.push((place, score)),
            }
        }
    }
    places.sort_by(|first, second| second.1.total_cmp(&first.1).then(first.0.cmp(&second.0)));
    places.truncate(MAX_PLACES);
    places.into_iter().map(|(place, _)| place).collect()
}

/// The place of every piece: where it agrees best, without leaving the place
/// of the piece before for a small gain.
fn best_path(pieces: &[Piece], places: &[i64]) -> Vec<i64> {
    let mut totals = vec![0.0_f64; places.len()];
    let mut came_from: Vec<Vec<usize>> = Vec::with_capacity(pieces.len());
    for (index, piece) in pieces.iter().enumerate() {
        let best = highest(&totals);
        let mut next = Vec::with_capacity(places.len());
        let mut origins = Vec::with_capacity(places.len());
        for (state, place) in places.iter().enumerate() {
            let moved = totals[best] - MOVE_COST;
            let (origin, total) = if index > 0 && moved > totals[state] {
                (best, moved)
            } else {
                (state, totals[state])
            };
            origins.push(origin);
            next.push(total + piece.near(*place));
        }
        totals = next;
        came_from.push(origins);
    }
    let mut state = highest(&totals);
    let mut path = vec![places[state]; pieces.len()];
    for index in (0..pieces.len()).rev() {
        path[index] = places[state];
        state = came_from[index][state];
    }
    path
}

fn highest(values: &[f64]) -> usize {
    let mut best = 0;
    for (index, value) in values.iter().enumerate() {
        if *value > values[best] {
            best = index;
        }
    }
    best
}

/// The frame of the song from which it agrees better with the clip at
/// `after` than at `before`, within the two pieces around the change.
fn turning_point(song: &Onsets, clip: &Onsets, start: usize, before: i64, after: i64) -> usize {
    let end = song.frames.min(start + STEP + PIECE);
    let agreement = |frame: usize, place: i64| {
        usize::try_from(frame as i64 + place)
            .ok()
            .filter(|other| *other < clip.frames)
            .map_or(0.0, |other| {
                song.bands
                    .iter()
                    .zip(&clip.bands)
                    .map(|(own, its)| f64::from(own[frame]) * f64::from(its[other]))
                    .sum::<f64>()
            })
    };
    let (mut lead, mut best, mut turn) = (0.0, 0.0, start);
    for frame in start..end {
        lead += agreement(frame, before) - agreement(frame, after);
        if lead > best {
            best = lead;
            turn = frame + 1;
        }
    }
    turn
}

/// The place of a run of pieces to a part of a frame, from how their scores
/// fall off on both sides of it.
fn exact_place(pieces: &[Piece], place: i64) -> f64 {
    let total = |shift: i64| -> f64 {
        pieces
            .iter()
            .filter(|piece| piece.audible)
            .map(|piece| piece.at(place + shift).max(0.0))
            .sum()
    };
    let slack = SLACK as i64;
    let mut peak = 0;
    for shift in -slack..=slack {
        if total(shift) > total(peak) {
            peak = shift;
        }
    }
    let (left, middle, right) = (total(peak - 1), total(peak), total(peak + 1));
    let bend = left - 2.0 * middle + right;
    let part = if bend < 0.0 {
        (0.5 * (left - right) / bend).clamp(-0.5, 0.5)
    } else {
        0.0
    };
    (place + peak) as f64 + part
}

#[cfg(test)]
mod tests;
