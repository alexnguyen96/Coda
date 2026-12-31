use super::*;

/// Six seconds at 120 beats a minute with a low first beat in every bar, over
/// a tone that changes with the bar.
fn music() -> Vec<f32> {
    let tau = 2.0 * std::f64::consts::PI;
    (0..BEAT_SAMPLE_RATE * 6)
        .map(|index| {
            let time = index as f64 / BEAT_SAMPLE_RATE as f64;
            let beat = (time / 0.5).floor();
            let into = time - beat * 0.5;
            let pitch = match beat as usize % 4 {
                0 => 110.0,
                2 => 220.0,
                _ => 1800.0,
            };
            let tone = 262.0 + 66.0 * (time / 2.0).floor();
            let strike = 0.6 * (-30.0 * into).exp() * (tau * pitch * into).sin();
            (strike + 0.1 * (tau * tone * time).sin()) as f32
        })
        .collect()
}

/// The numbers are what the published code and weights give for [`music`].
#[test]
fn it_hears_what_the_published_network_hears() {
    let samples = music();
    let bands = spectrogram(&samples, &|| Ok(())).unwrap();
    assert_eq!(bands.dim(), (301 + 2 * EDGE, MELS));
    for (frame, band, expected) in [
        (0, 0, 7.6951),
        (0, 40, 3.1525),
        (25, 5, 3.7612),
        (26, 90, 1.1892),
        (150, 20, 4.1368),
        (300, 127, 1.1914),
    ] {
        let value: f32 = bands[[frame + EDGE, band]];
        assert!((value - expected).abs() < 0.001, "{frame} {band}: {value}");
    }

    let heard = hear_beats(&samples, &|| Ok(())).unwrap();
    assert_eq!((heard.beat.len(), heard.downbeat.len()), (301, 301));
    // The weights are rounded, which moves what it hears a little.
    for (frame, beat, downbeat) in [
        (0, 3.622, 5.015),
        (10, -9.833, -10.944),
        (25, 0.469, -11.355),
        (26, 1.698, -11.008),
        (50, 0.766, -9.797),
        (75, 0.894, -11.445),
        (100, 1.745, 2.853),
        (110, -11.287, -9.873),
        (150, 2.011, -9.34),
        (200, 0.929, 1.584),
        (225, -0.127, -11.925),
        (300, 1.924, 3.282),
    ] {
        let (near, far): (f32, f32) = (heard.beat[frame], heard.downbeat[frame]);
        assert!((near - beat).abs() < 0.25, "beat at {frame}: {near}");
        assert!((far - downbeat).abs() < 0.25, "downbeat at {frame}: {far}");
    }
}

#[test]
fn it_stops_when_asked_and_takes_nothing_too_short() {
    let calls = std::cell::Cell::new(0);
    let check = || {
        calls.set(calls.get() + 1);
        if calls.get() < 8 {
            Ok(())
        } else {
            Err("cancelled".to_owned())
        }
    };
    let short = &music()[..BEAT_SAMPLE_RATE];
    assert_eq!(hear_beats(short, &check).unwrap_err(), "cancelled");
    assert!(
        hear_beats(&short[..1000], &|| Ok(()))
            .unwrap()
            .beat
            .is_empty()
    );
}

#[test]
fn a_model_of_another_size_is_refused() {
    assert!(Network::read(b"nope").is_err());
    assert!(Network::read(&WEIGHTS[..WEIGHTS.len() - 1]).is_err());
    assert!(Network::read(&[WEIGHTS, &[0]].concat()).is_err());
}

#[test]
fn the_short_forms_are_close() {
    for step in -160..=160 {
        let x = step as f32 / 20.0;
        assert!((exp(x) / x.exp() - 1.0).abs() < 1e-5, "{x}");
    }
    for (x, expected) in [
        (-3.0, -0.004_049_7),
        (-0.5, -0.154_268_8),
        (0.0, 0.0),
        (1.0, 0.841_344_7),
    ] {
        assert!((gelu(x) - expected).abs() < 1e-5, "{x}");
    }
}
