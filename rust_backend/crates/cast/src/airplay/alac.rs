//! Apple Lossless frames without compression, which every AirPlay receiver
//! decodes and which cost this device next to nothing to make.

/// Samples of each channel in one packet, as the session announces them.
pub(crate) const FRAMES: usize = 352;
/// 16-bit stereo.
pub(crate) const PCM_BYTES: usize = FRAMES * 4;

/// The bits before the samples: a channel pair (1) in 3 bits, its instance
/// in 4, 12 unused, no length of its own as the frame is full, 2 for bytes
/// shifted out, and 1 to say that the samples are as they are.
const HEADER_BITS: usize = 23;
const HEADER: u32 = (1 << 20) | 1;
/// Ends the frame.
const END: u32 = 0b111;

/// Encodes little-endian 16-bit stereo `pcm`; what is missing of a last
/// frame is silence.
pub(crate) fn encode(pcm: &[u8]) -> Vec<u8> {
    debug_assert!(pcm.len() <= PCM_BYTES);
    let mut out = Vec::with_capacity((HEADER_BITS + PCM_BYTES * 8 + 3).div_ceil(8));
    let mut held = u64::from(HEADER);
    let mut bits = HEADER_BITS;
    let mut push = |value: u32, width: usize, out: &mut Vec<u8>| {
        held = (held << width) | u64::from(value);
        bits += width;
        while bits >= 8 {
            bits -= 8;
            out.push((held >> bits) as u8);
        }
        held &= (1 << bits) - 1;
    };
    for at in (0..PCM_BYTES).step_by(2) {
        let sample = match pcm.get(at..at + 2) {
            Some(pair) => u16::from_le_bytes([pair[0], pair[1]]),
            None => 0,
        };
        push(u32::from(sample), 16, &mut out);
    }
    push(END, 3, &mut out);
    // To the end of the byte.
    push(0, 7, &mut out);
    out.truncate((HEADER_BITS + PCM_BYTES * 8 + 3).div_ceil(8));
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use symphonia_codec_alac::AlacDecoder;
    use symphonia_core::audio::GenericAudioBufferRef;
    use symphonia_core::codecs::audio::well_known::CODEC_ID_ALAC;
    use symphonia_core::codecs::audio::{AudioCodecParameters, AudioDecoder, AudioDecoderOptions};
    use symphonia_core::packet::Packet;

    /// The decoder settings the session's `fmtp` line stands for.
    fn cookie() -> Vec<u8> {
        let mut cookie = Vec::new();
        cookie.extend(352_u32.to_be_bytes());
        cookie.extend([0, 16, 40, 10, 14, 2]);
        cookie.extend(255_u16.to_be_bytes());
        cookie.extend(0_u32.to_be_bytes());
        cookie.extend(0_u32.to_be_bytes());
        cookie.extend(44_100_u32.to_be_bytes());
        cookie
    }

    fn decode(frame: Vec<u8>) -> Vec<i16> {
        let mut parameters = AudioCodecParameters::new();
        parameters
            .for_codec(CODEC_ID_ALAC)
            .with_extra_data(cookie().into_boxed_slice());
        let mut decoder =
            AlacDecoder::try_new(&parameters, &AudioDecoderOptions::default()).unwrap();
        let packet = Packet::new(0, 0.into(), (FRAMES as u64).into(), frame);
        let mut samples = Vec::new();
        match decoder.decode(&packet).unwrap() {
            buffer @ GenericAudioBufferRef::S16(_) => {
                buffer.copy_to_vec_interleaved(&mut samples);
            }
            buffer => {
                let mut wide: Vec<i32> = Vec::new();
                buffer.copy_to_vec_interleaved(&mut wide);
                samples = wide.into_iter().map(|s| (s >> 16) as i16).collect();
            }
        }
        samples
    }

    #[test]
    fn a_decoder_gets_the_samples_back() {
        let samples: Vec<i16> = (0..FRAMES * 2)
            .map(|i| (i as i32 * 7919 - 30_000) as i16)
            .collect();
        let pcm: Vec<u8> = samples.iter().flat_map(|s| s.to_le_bytes()).collect();
        let frame = encode(&pcm);
        assert_eq!(frame.len(), 1412);
        assert_eq!(decode(frame), samples);
    }

    #[test]
    fn a_short_last_frame_ends_in_silence() {
        let decoded = decode(encode(&[1, 0, 2, 0, 3, 0, 4, 0]));
        assert_eq!(&decoded[..4], &[1, 2, 3, 4]);
        assert!(decoded[4..].iter().all(|s| *s == 0));
        assert_eq!(decoded.len(), FRAMES * 2);
    }
}
