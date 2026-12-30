use super::*;

const RATE: usize = SOUNDTRACK_SAMPLE_RATE;

/// A small generator, so every run hears the same songs.
struct Dice(u64);

impl Dice {
    fn next(&mut self) -> f64 {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        (self.0 >> 33) as f64 / (1_u64 << 31) as f64
    }
}

/// Notes at irregular times that die away, over a little noise.
fn music(seed: u64, seconds: usize) -> Vec<f64> {
    let mut dice = Dice(seed);
    let mut samples: Vec<f64> = (0..seconds * RATE)
        .map(|_| (dice.next() - 0.5) * 0.01)
        .collect();
    let mut at = 0.0;
    while at < seconds as f64 {
        let hz = 110.0 * 2.0_f64.powf(dice.next() * 5.0);
        let loud = 0.1 + 0.25 * dice.next();
        let start = (at * RATE as f64) as usize;
        for (index, sample) in samples[start..].iter_mut().take(RATE / 2).enumerate() {
            let time = index as f64 / RATE as f64;
            *sample += loud * (-time * 9.0).exp() * (time * hz * std::f64::consts::TAU).sin();
        }
        at += 0.08 + 0.3 * dice.next();
    }
    samples
}

fn listen(samples: &[f64]) -> Onsets {
    let bytes: Vec<u8> = samples
        .iter()
        .flat_map(|sample| ((sample.clamp(-1.0, 1.0) * 32_767.0) as i16).to_le_bytes())
        .collect();
    onsets(bytes.as_slice(), &|| Ok(())).unwrap()
}

fn map(song: &[f64], clip: &[f64]) -> SoundtrackMap {
    map_soundtrack(&listen(song), &listen(clip), &|| Ok(())).unwrap()
}

/// Another master: quieter, duller, with noise of its own.
fn remastered(samples: &[f64]) -> Vec<f64> {
    let mut dice = Dice(99);
    let mut dull = 0.0;
    samples
        .iter()
        .map(|sample| {
            dull += 0.6 * (sample - dull);
            dull * 0.5 + (dice.next() - 0.5) * 0.004
        })
        .collect()
}

fn near(actual: i64, expected: i64) -> bool {
    actual.abs_diff(expected) <= 25
}

#[test]
fn a_clip_with_a_scene_before_and_within_the_song() {
    let song = music(1, 90);
    let clip = [
        music(2, 11),
        remastered(&song[..RATE * 40]),
        music(3, 7),
        remastered(&song[RATE * 40..]),
        music(4, 9),
    ]
    .concat();
    let found = map(&song, &clip);
    assert_eq!(found.parts.len(), 2, "{found:?}");
    assert!(found.matched > 0.9, "{found:?}");
    let [first, second] = [&found.parts[0], &found.parts[1]];
    assert_eq!(first.song_ms, 0);
    assert!(near(first.clip_ms, 11_000), "{found:?}");
    assert!(first.length_ms.abs_diff(40_000) < 400, "{found:?}");
    assert_eq!(second.song_ms, first.length_ms);
    assert!(near(second.clip_ms - second.song_ms, 18_000), "{found:?}");
    assert!((second.song_ms + second.length_ms).abs_diff(90_000) < 100);
}

#[test]
fn a_clip_that_leaves_a_verse_out() {
    let song = music(5, 100);
    let clip = [&song[..RATE * 30], &song[RATE * 52..]].concat();
    let found = map(&song, &clip);
    assert_eq!(found.parts.len(), 2, "{found:?}");
    assert_eq!((found.parts[0].song_ms, found.parts[0].clip_ms), (0, 0));
    let second = &found.parts[1];
    assert!(near(second.clip_ms - second.song_ms, -22_000), "{found:?}");
    assert!(second.song_ms.abs_diff(52_000) < 8_100, "{found:?}");
    assert!(found.matched > 0.65 && found.matched < 0.9, "{found:?}");
}

#[test]
fn a_clip_of_only_the_middle() {
    let song = music(6, 90);
    let found = map(&song, &song[RATE * 25..RATE * 61]);
    assert_eq!(found.parts.len(), 1, "{found:?}");
    let part = &found.parts[0];
    assert!(
        near(part.song_ms, 25_000) && part.clip_ms.abs() <= 25,
        "{found:?}"
    );
    assert!(part.length_ms.abs_diff(36_000) < 200, "{found:?}");
}

#[test]
fn the_same_sound_runs_along_through_silence() {
    let mut song = music(7, 80);
    song[RATE * 30..RATE * 48].fill(0.0);
    let clip = [vec![0.0; RATE * 3], song.clone()].concat();
    let found = map(&song, &clip);
    assert_eq!(found.parts.len(), 1, "{found:?}");
    assert!(near(found.parts[0].clip_ms, 3_000), "{found:?}");
    assert!(found.parts[0].length_ms.abs_diff(80_000) < 100, "{found:?}");
}

#[test]
fn another_song_is_not_found() {
    let found = map(&music(8, 90), &music(9, 120));
    assert!(found.matched < 0.1, "{found:?}");
    assert!(found.parts.is_empty(), "{found:?}");
}

#[test]
fn short_and_silent_audio_has_no_parts() {
    let song = music(10, 60);
    for clip in [vec![], vec![0.0; RATE * 60], song[..RATE * 4].to_vec()] {
        assert_eq!(map(&song, &clip), SoundtrackMap::default());
        assert_eq!(map(&clip, &song), SoundtrackMap::default());
    }
}

#[test]
fn files_are_checked_and_the_work_can_be_stopped() {
    let work = tempfile::tempdir().unwrap();
    let path = |name: &str| work.path().join(name).to_str().unwrap().to_owned();
    let samples: Vec<u8> = music(11, 20)
        .iter()
        .flat_map(|sample| ((sample * 32_767.0) as i16).to_le_bytes())
        .collect();
    std::fs::write(path("song"), &samples).unwrap();
    let found = map_soundtrack_files(&path("song"), &path("song"), &|| Ok(())).unwrap();
    assert_eq!(found.parts.len(), 1);
    assert_eq!((found.parts[0].song_ms, found.parts[0].clip_ms), (0, 0));
    assert!(map_soundtrack_files(&path("song"), &path("none"), &|| Ok(())).is_err());
    let folder = work.path().to_str().unwrap();
    assert!(map_soundtrack_files(folder, &path("song"), &|| Ok(())).is_err());
    let stopped = map_soundtrack_files(&path("song"), &path("song"), &|| Err("cancelled".into()));
    assert_eq!(stopped, Err("cancelled".into()));
    let long = File::create(path("long")).unwrap();
    long.set_len((MAX_SOUNDTRACK_SECONDS * RATE * 2 + 2) as u64)
        .unwrap();
    assert!(map_soundtrack_files(&path("long"), &path("song"), &|| Ok(())).is_err());
}
