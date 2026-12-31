use super::*;

/// What the network would give for beats and first beats at these times over
/// `seconds`.
fn heard(seconds: f64, beats: &[f64], downbeats: &[f64]) -> BeatActivity {
    let activity = |times: &[f64]| {
        (0..=(seconds * BEAT_FRAMES_PER_SECOND) as usize)
            .map(|frame| {
                let time = frame as f64 / BEAT_FRAMES_PER_SECOND;
                let near = times.iter().map(|at| (at - time).abs()).fold(1.0, f64::min);
                (4.0 - (near / 0.02).powi(2)).max(-9.0) as f32
            })
            .collect()
    };
    BeatActivity {
        beat: activity(beats),
        downbeat: activity(downbeats),
    }
}

fn every(period: f64, from: f64, to: f64) -> Vec<f64> {
    (0..)
        .map(|index| from + index as f64 * period)
        .take_while(|time| *time < to)
        .collect()
}

fn close(value: f64, expected: f64, by: f64) {
    assert!((value - expected).abs() <= by, "{value} is not {expected}");
}

#[test]
fn a_steady_song_gives_its_tempo_and_its_bars() {
    let period = 60.0 / 128.0;
    let mut beats = every(period, 0.31, 24.0);
    let downbeats = every(4.0 * period, 0.31 + 2.0 * period, 24.0);
    // Played by people, with a beat missing and one too many.
    for (index, beat) in beats.iter_mut().enumerate() {
        *beat += if index % 2 == 0 { 0.008 } else { -0.008 };
    }
    beats.remove(9);
    beats.push(12.05);
    beats.sort_by(f64::total_cmp);
    let grid = grid_of(&heard(24.0, &beats, &downbeats), 0.0, 24.0, MixedEnd::End).unwrap();
    close(grid.bpm, 128.0, 0.05);
    close(grid.phase, 0.31, 0.01);
    assert_eq!(grid.bar, 4);
    close(grid.downbeat, 0.31 + 2.0 * period, 0.01);
    assert!(grid.confidence > 0.85, "{}", grid.confidence);
}

#[test]
fn a_tempo_nobody_counts_in_is_halved_or_doubled() {
    let fast = every(0.3, 0.3, 24.0);
    let bars = every(1.2, 0.3, 24.0);
    let grid = grid_of(&heard(24.0, &fast, &bars), 0.0, 24.0, MixedEnd::End).unwrap();
    close(grid.bpm, 100.0, 0.05);
    assert_eq!(grid.bar, 2);
    // Of the two ways to halve, the one that keeps the first beats.
    close(grid.phase, 0.3, 0.005);
    close(grid.downbeat, 0.3, 0.005);

    let slow = every(1.2, 0.3, 24.0);
    let bars = every(4.8, 0.3, 24.0);
    let grid = grid_of(&heard(24.0, &slow, &bars), 0.0, 24.0, MixedEnd::End).unwrap();
    close(grid.bpm, 100.0, 0.05);
    assert_eq!(grid.bar, 8);
}

#[test]
fn a_waltz_has_three_beats_and_unclear_bars_have_none() {
    let beats = every(0.5, 0.2, 24.0);
    let bars = every(1.5, 0.7, 24.0);
    let grid = grid_of(&heard(24.0, &beats, &bars), 0.0, 24.0, MixedEnd::Start).unwrap();
    assert_eq!(grid.bar, 3);
    close(grid.downbeat, 0.7, 0.005);

    let mixed = [0.2, 1.7, 3.7, 6.2, 9.2, 10.7, 12.7, 17.2];
    let grid = grid_of(&heard(24.0, &beats, &mixed), 0.0, 24.0, MixedEnd::Start).unwrap();
    assert_eq!((grid.bar, grid.downbeat), (0, 0.0));
    close(grid.bpm, 120.0, 0.05);
}

#[test]
fn where_the_tempo_changes_the_half_next_to_the_mix_counts() {
    let mut beats = every(0.6, 0.0, 12.0);
    beats.extend(every(0.47, 12.1, 24.0));
    let song = heard(24.0, &beats, &[]);
    let start = grid_of(&song, 0.0, 24.0, MixedEnd::Start).unwrap();
    let end = grid_of(&song, 0.0, 24.0, MixedEnd::End).unwrap();
    close(start.bpm, 100.0, 1.0);
    close(end.bpm, 60.0 / 0.47, 1.0);
    assert!(start.confidence > 0.8 && end.confidence > 0.8);
}

#[test]
fn beats_without_a_pulse_are_not_trusted() {
    let mut time = 0.0;
    let mut beats = Vec::new();
    for step in [0.31, 0.74, 0.52, 0.95, 0.41, 0.66, 1.1, 0.37]
        .iter()
        .cycle()
        .take(40)
    {
        time += step;
        beats.push(time);
    }
    let grid = grid_of(&heard(24.0, &beats, &[]), 0.0, 24.0, MixedEnd::End);
    assert!(grid.is_none_or(|grid| grid.confidence < 0.3));
    assert!(grid_of(&heard(24.0, &[1.0, 2.0], &[]), 0.0, 24.0, MixedEnd::End).is_none());
}

fn pcm(samples: impl Iterator<Item = f64>) -> Vec<u8> {
    samples
        .flat_map(|value| ((value * 32767.0) as i16).to_le_bytes())
        .collect()
}

#[test]
fn a_song_is_heard_from_its_samples() {
    // Silence, then six seconds at 120 beats a minute, then silence.
    let rate = BEAT_SAMPLE_RATE as f64;
    let song = pcm((0..BEAT_SAMPLE_RATE * 9).map(|index| {
        let time = index as f64 / rate - 1.5;
        if !(0.0..6.0).contains(&time) {
            return 0.0;
        }
        let into = time % 0.5;
        let pitch = if time % 2.0 < 0.5 { 110.0 } else { 1800.0 };
        0.6 * (-30.0 * into).exp() * (2.0 * std::f64::consts::PI * pitch * into).sin()
    }));
    let grid = analyze_song_grid(&song, MixedEnd::Start, &|| Ok(())).unwrap();
    close(grid.bpm, 120.0, 1.0);
    close(grid.first_sound, 1.5, 0.02);
    assert!((7.0..7.6).contains(&grid.last_sound), "{}", grid.last_sound);
    // On one of the strikes, within what an ear lets pass.
    let off = (grid.phase - 1.5).rem_euclid(0.5);
    assert!(off.min(0.5 - off) < 0.03, "{}", grid.phase);

    let silent = analyze_song_grid(&vec![0; song.len()], MixedEnd::End, &|| Ok(())).unwrap();
    assert_eq!(silent, SongGrid::default());
    assert!(analyze_song_grid(&song, MixedEnd::End, &|| Err("cancelled".into())).is_err());
    assert!(analyze_song_grid_file("/nowhere", MixedEnd::End, &|| Ok(())).is_err());
}
