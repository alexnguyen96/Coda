//! A song as a WAV file, made as it is read: iPhones play no Ogg Vorbis.

use std::io::{self, Read};
use std::sync::Arc;

use symphonia_codec_vorbis::VorbisDecoder;
use symphonia_core::audio::GenericAudioBufferRef;
use symphonia_core::codecs::CodecParameters;
use symphonia_core::codecs::audio::{AudioDecoder, AudioDecoderOptions};
use symphonia_core::errors::Error;
use symphonia_core::formats::{FormatOptions, FormatReader, SeekMode, SeekTo};
use symphonia_core::io::MediaSourceStream;
use symphonia_core::units::Timestamp;
use symphonia_format_ogg::OggReader;

use crate::Failure;
use crate::song::{Reader, Song};

const HEAD: u64 = 44;
/// Decoding starts this many frames early, as each block of Vorbis needs the
/// one before it; the longest has half as many.
const RUN_UP: u64 = 1 << 13;

fn unreadable(error: Error) -> io::Error {
    match error {
        Error::IoError(error) => error,
        error => io::Error::new(io::ErrorKind::InvalidData, error.to_string()),
    }
}

pub(crate) struct Wave {
    song: Arc<Song>,
    rate: u32,
    channels: u16,
    frames: u64,
}

struct Source {
    format: OggReader<'static>,
    decoder: VorbisDecoder,
    track: u32,
    start: i64,
    rate: u32,
    channels: u16,
    frames: Option<u64>,
}

impl Source {
    fn open(song: &Arc<Song>) -> io::Result<Self> {
        let reader = Box::new(Reader::new(Arc::clone(song), 0));
        let stream = MediaSourceStream::new(reader, Default::default());
        let format = OggReader::try_new(stream, FormatOptions::default()).map_err(unreadable)?;
        let unknown = || io::Error::new(io::ErrorKind::InvalidData, "no audio in the file");
        let track = format.tracks().first().ok_or_else(unknown)?;
        let Some(CodecParameters::Audio(params)) = &track.codec_params else {
            return Err(unknown());
        };
        let rate = params.sample_rate.ok_or_else(unknown)?;
        let channels = params.channels.as_ref().ok_or_else(unknown)?.count() as u16;
        let decoder =
            VorbisDecoder::try_new(params, &AudioDecoderOptions::default()).map_err(unreadable)?;
        // The first block only starts the next one off: the sound begins
        // after it. The length counts from zero, wherever that is.
        let start = track.start_ts.get() + i64::from(track.delay.unwrap_or(0));
        let end = track.num_frames.and_then(|end| i64::try_from(end).ok());
        Ok(Self {
            track: track.id,
            start,
            frames: end.and_then(|end| u64::try_from(end - start).ok()),
            rate,
            channels,
            decoder,
            format,
        })
    }

    /// Goes to a little before `frame`.
    fn seek(&mut self, frame: u64) -> io::Result<()> {
        let early = frame.saturating_sub(RUN_UP);
        if early == 0 {
            return Ok(());
        }
        self.format
            .seek(
                SeekMode::Accurate,
                SeekTo::Timestamp {
                    ts: Timestamp::new(self.start + early as i64),
                    track_id: self.track,
                },
            )
            .map_err(unreadable)?;
        self.decoder.reset();
        Ok(())
    }

    /// The next samples, with the frame the first belongs to; None at the
    /// end.
    fn next(&mut self) -> io::Result<Option<(i64, Vec<i16>)>> {
        loop {
            let packet = match self.format.next_packet() {
                Ok(Some(packet)) => packet,
                Ok(None) => return Ok(None),
                Err(Error::IoError(error)) if error.kind() == io::ErrorKind::UnexpectedEof => {
                    return Ok(None);
                }
                Err(error) => return Err(unreadable(error)),
            };
            if packet.track_id != self.track {
                continue;
            }
            let at = packet.pts.get() - self.start;
            match self.decoder.decode(&packet) {
                Ok(decoded) => {
                    let samples = interleaved(&decoded);
                    if !samples.is_empty() {
                        return Ok(Some((at, samples)));
                    }
                }
                // A damaged block is passed over.
                Err(Error::DecodeError(_)) => {}
                Err(error) => return Err(unreadable(error)),
            }
        }
    }
}

fn interleaved(decoded: &GenericAudioBufferRef<'_>) -> Vec<i16> {
    let mut samples = Vec::new();
    decoded.copy_to_vec_interleaved(&mut samples);
    samples
}

impl Wave {
    pub(crate) fn open(song: Arc<Song>) -> Result<Self, Failure> {
        let source = Source::open(&song)?;
        let frames = source
            .frames
            .ok_or_else(|| Failure::Unavailable("a song of unknown length".into()))?;
        Ok(Self {
            rate: source.rate,
            channels: source.channels,
            frames,
            song,
        })
    }

    pub(crate) fn song(&self) -> &Song {
        &self.song
    }

    fn frame_bytes(&self) -> u64 {
        u64::from(self.channels) * 2
    }

    pub(crate) fn len(&self) -> u64 {
        HEAD + self.frames * self.frame_bytes()
    }

    fn head(&self) -> [u8; HEAD as usize] {
        let data = u32::try_from(self.len() - HEAD).unwrap_or(u32::MAX - 36);
        let frame = self.frame_bytes() as u16;
        let mut head = [0; HEAD as usize];
        head[0..4].copy_from_slice(b"RIFF");
        head[4..8].copy_from_slice(&(data + 36).to_le_bytes());
        head[8..16].copy_from_slice(b"WAVEfmt ");
        head[16..20].copy_from_slice(&16u32.to_le_bytes());
        head[20..22].copy_from_slice(&1u16.to_le_bytes());
        head[22..24].copy_from_slice(&self.channels.to_le_bytes());
        head[24..28].copy_from_slice(&self.rate.to_le_bytes());
        head[28..32].copy_from_slice(&(self.rate * u32::from(frame)).to_le_bytes());
        head[32..34].copy_from_slice(&frame.to_le_bytes());
        head[34..36].copy_from_slice(&16u16.to_le_bytes());
        head[36..40].copy_from_slice(b"data");
        head[40..44].copy_from_slice(&data.to_le_bytes());
        head
    }

    /// Reads the file from `at` on.
    pub(crate) fn reader(self: &Arc<Self>, at: u64) -> WaveReader {
        let mut ready = Vec::new();
        if at < HEAD {
            ready.extend_from_slice(&self.head()[at as usize..]);
        }
        let from = at.saturating_sub(HEAD);
        WaveReader {
            wave: Arc::clone(self),
            source: None,
            frame: from / self.frame_bytes(),
            skip: (from % self.frame_bytes()) as usize,
            ready,
            sent: 0,
        }
    }
}

pub(crate) struct WaveReader {
    wave: Arc<Wave>,
    source: Option<Source>,
    /// The first frame not in `ready` yet.
    frame: u64,
    /// The bytes of that frame not wanted.
    skip: usize,
    ready: Vec<u8>,
    sent: usize,
}

impl WaveReader {
    fn push(&mut self, frames: &[i16]) {
        self.ready
            .extend(frames.iter().flat_map(|sample| sample.to_le_bytes()));
        if self.skip > 0 {
            self.ready.drain(..self.skip.min(self.ready.len()));
            self.skip = 0;
        }
        self.frame += (frames.len() / usize::from(self.wave.channels)) as u64;
    }

    /// Decodes on. Where the song has less than its length says, silence
    /// stands in, so that every byte stays in its place.
    fn fill(&mut self) -> io::Result<()> {
        let channels = usize::from(self.wave.channels);
        let left = self.wave.frames - self.frame;
        if self.source.is_none() {
            let mut source = Source::open(&self.wave.song)?;
            source.seek(self.frame)?;
            self.source = Some(source);
        }
        let source = self.source.as_mut().expect("opened above");
        loop {
            let Some((at, samples)) = source.next()? else {
                let silence = left.min(1 << 14) as usize;
                self.push(&vec![0; silence * channels]);
                return Ok(());
            };
            let behind = self.frame as i64 - at;
            if behind < 0 {
                let gap = behind.unsigned_abs().min(left).min(1 << 14) as usize;
                self.push(&vec![0; gap * channels]);
                if self.frame as i64 != at {
                    // Far behind: the rest of the gap comes with the next.
                    self.source = None;
                    return Ok(());
                }
                let take = (samples.len() / channels).min((self.wave.frames - self.frame) as usize);
                self.push(&samples[..take * channels]);
                return Ok(());
            }
            let Some(rest) = samples.get(behind as usize * channels..) else {
                continue;
            };
            if rest.is_empty() {
                continue;
            }
            let take = (rest.len() / channels).min(left as usize);
            self.push(&rest[..take * channels]);
            return Ok(());
        }
    }
}

impl Read for WaveReader {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        while self.sent == self.ready.len() {
            self.ready.clear();
            self.sent = 0;
            if self.frame >= self.wave.frames {
                return Ok(0);
            }
            self.fill()?;
        }
        let rest = &self.ready[self.sent..];
        let count = rest.len().min(buffer.len());
        buffer[..count].copy_from_slice(&rest[..count]);
        self.sent += count;
        Ok(count)
    }
}
