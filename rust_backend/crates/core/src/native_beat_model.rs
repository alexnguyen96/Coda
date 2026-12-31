//! Hears the beats of music, and which of them begin a bar, with the small
//! network of "Beat This!" (Foscarin, Schlüter and Widmer, ISMIR 2024,
//! <https://github.com/CPJKU/beat_this>, MIT). `scripts/build_beat_model.py`
//! packs its published weights; the notice is in
//! `assets/licenses/beat_this.txt`.
//!
//! The network looks at a mel spectrogram. Three blocks look across the bands
//! and across time and halve the bands each time; six more look across time.

use crate::media::hires::fft::Radix2Fft;
use ndarray::linalg::general_mat_mul;
use ndarray::{Array1, Array2, ArrayView2, ArrayViewMut2, Axis, Zip, s};
use std::f32::consts::{FRAC_1_SQRT_2, LN_2, LOG2_E};

/// The rate of the mono samples it listens to.
pub const BEAT_SAMPLE_RATE: usize = 22_050;
/// How many times a second it tells whether there is a beat.
pub const BEAT_FRAMES_PER_SECOND: f64 = 50.0;

const HOP: usize = 441;
const FRAME: usize = 1024;
const BINS: usize = FRAME / 2 + 1;
const MELS: usize = 128;
/// It learned nothing about the outermost frames, so these are empty.
const EDGE: usize = 6;
/// Values each head of an attention compares.
const HEAD: usize = 32;
/// Channels of the last block, and of the layers after it.
const WIDE: usize = 256;
const DEEP: usize = 128;
/// Frames whose bands are looked at in one go.
const TOGETHER: usize = 32;

static WEIGHTS: &[u8] = include_bytes!("../models/beat_this_small0.bin");

type Check<'a> = &'a dyn Fn() -> Result<(), String>;

/// How sure the network is of a beat and of the first beat of a bar in each
/// frame: above 0 is more likely than not.
#[derive(Debug, Default)]
pub struct BeatActivity {
    pub beat: Vec<f32>,
    pub downbeat: Vec<f32>,
}

/// Listens to mono samples between -1 and 1 at [`BEAT_SAMPLE_RATE`].
pub fn hear_beats(samples: &[f32], check: Check) -> Result<BeatActivity, String> {
    if samples.len() < FRAME {
        return Ok(BeatActivity::default());
    }
    let spectrogram = spectrogram(samples, check)?;
    let network = Network::read(WEIGHTS)?;
    let heard = network.run(&spectrogram, check)?;
    let inner = EDGE..heard.nrows() - EDGE;
    let column = |index: usize| heard.slice(s![inner.clone(), index]).to_vec();
    let downbeat = column(1);
    // A first beat is a beat as well.
    let beat = column(0).into_iter().zip(&downbeat).map(|(a, b)| a + b);
    Ok(BeatActivity {
        beat: beat.collect(),
        downbeat,
    })
}

fn mel(hz: f64) -> f64 {
    if hz < 1000.0 {
        hz * 3.0 / 200.0
    } else {
        15.0 + (hz / 1000.0).ln() * 27.0 / 6.4_f64.ln()
    }
}

fn hz(mel: f64) -> f64 {
    if mel < 15.0 {
        mel * 200.0 / 3.0
    } else {
        1000.0 * ((mel - 15.0) * 6.4_f64.ln() / 27.0).exp()
    }
}

/// Triangles from 30 Hz to 11 kHz, each as its first bin and the weights from
/// there.
fn mel_filters() -> Vec<(usize, Vec<f64>)> {
    let (low, high) = (mel(30.0), mel(11_000.0));
    let edge = |index: usize| hz(low + (high - low) * index as f64 / (MELS + 1) as f64);
    (0..MELS)
        .map(|band| {
            let (left, center, right) = (edge(band), edge(band + 1), edge(band + 2));
            let weight = |bin: usize| {
                let hz = bin as f64 * BEAT_SAMPLE_RATE as f64 / FRAME as f64;
                ((hz - left) / (center - left)).min((right - hz) / (right - center))
            };
            let first = (0..BINS).find(|bin| weight(*bin) > 0.0).unwrap_or(BINS);
            let weights = (first..BINS).map(weight).take_while(|w| *w > 0.0);
            (first, weights.collect())
        })
        .collect()
}

/// The loudness of each band, a row for each frame, with empty edges.
fn spectrogram(samples: &[f32], check: Check) -> Result<Array2<f32>, String> {
    let fft = Radix2Fft::new(FRAME);
    let filters = mel_filters();
    let hann: Vec<f64> = (0..FRAME)
        .map(|index| {
            (std::f64::consts::PI * index as f64 / FRAME as f64)
                .sin()
                .powi(2)
        })
        .collect();
    let last = samples.len() as isize - 1;
    let at = |index: isize| {
        // The sound is mirrored where a frame reaches over its ends.
        let inside = if index < 0 { -index } else { index };
        let inside = if inside > last {
            2 * last - inside
        } else {
            inside
        };
        f64::from(samples[inside as usize])
    };
    let frames = 1 + samples.len() / HOP;
    let mut result = Array2::zeros((frames + 2 * EDGE, MELS));
    let (mut re, mut im) = (vec![0.0; FRAME], vec![0.0; FRAME]);
    let mut magnitudes = [0.0; BINS];
    for frame in 0..frames {
        if frame % 64 == 0 {
            check()?;
        }
        let start = (frame * HOP) as isize - (FRAME / 2) as isize;
        for (index, (value, weight)) in re.iter_mut().zip(&hann).enumerate() {
            *value = at(start + index as isize) * weight;
        }
        fft.transform_real(&mut re, &mut im);
        for (magnitude, (real, imaginary)) in magnitudes.iter_mut().zip(re.iter().zip(&im)) {
            *magnitude = real.hypot(*imaginary) / (FRAME as f64).sqrt();
        }
        for ((first, weights), value) in filters.iter().zip(result.row_mut(frame + EDGE)) {
            let energy: f64 = (weights.iter().zip(&magnitudes[(*first).min(BINS)..]))
                .map(|(weight, magnitude)| weight * magnitude)
                .sum();
            *value = (1000.0 * energy).ln_1p() as f32;
        }
    }
    Ok(result)
}

struct Reader<'a>(&'a [u8]);

impl Reader<'_> {
    fn bytes(&mut self, count: usize) -> Result<&[u8], String> {
        let (taken, rest) = self
            .0
            .split_at_checked(count)
            .ok_or("The beat model ends early")?;
        self.0 = rest;
        Ok(taken)
    }

    fn vector(&mut self, length: usize) -> Result<Array1<f32>, String> {
        let bytes = self.bytes(length * 4)?;
        Ok(bytes
            .as_chunks::<4>()
            .0
            .iter()
            .map(|it| f32::from_le_bytes(*it))
            .collect())
    }

    /// Rows are stored as signed bytes with a scale of their own.
    fn matrix(&mut self, rows: usize, columns: usize) -> Result<Array2<f32>, String> {
        let scales = self.vector(rows)?;
        let bytes = self.bytes(rows * columns)?;
        Ok(Array2::from_shape_fn((rows, columns), |(row, column)| {
            f32::from(bytes[row * columns + column].cast_signed()) * scales[row]
        }))
    }
}

/// Weights with a row for each value they give.
struct Dense {
    weights: Array2<f32>,
    bias: Option<Array1<f32>>,
}

impl Dense {
    fn read(from: &mut Reader, outputs: usize, inputs: usize, bias: bool) -> Result<Self, String> {
        Ok(Self {
            weights: from.matrix(outputs, inputs)?,
            bias: if bias {
                Some(from.vector(outputs)?)
            } else {
                None
            },
        })
    }

    fn apply(&self, input: ArrayView2<f32>) -> Array2<f32> {
        let mut output = Array2::zeros((input.nrows(), self.weights.nrows()));
        general_mat_mul(1.0, &input, &self.weights.t(), 0.0, &mut output);
        if let Some(bias) = &self.bias {
            output += bias;
        }
        output
    }
}

/// Brings each row of `input` to the same length, then weighs its values.
fn norm(input: ArrayView2<f32>, gamma: &Array1<f32>) -> Array2<f32> {
    let mut output = input.to_owned();
    for mut row in output.rows_mut() {
        let length = row.iter().map(|value| value * value).sum::<f32>().sqrt();
        let scale = (gamma.len() as f32).sqrt() / length.max(1e-12);
        row.zip_mut_with(gamma, |value, gamma| *value *= scale * gamma);
    }
    output
}

/// e to the power of `x`, to about six digits, in a form that compilers turn
/// into vector instructions.
#[inline(always)]
fn exp(x: f32) -> f32 {
    // Added to a small number, the whole part of it ends up in the low bits.
    const WHOLE: f32 = 12_582_912.0;
    let x = x.clamp(-87.0, 87.0);
    let shifted = x * LOG2_E + WHOLE;
    let rest = x - (shifted - WHOLE) * LN_2;
    let power = f32::from_bits((shifted.to_bits() << 23).wrapping_add(0x3f80_0000));
    let series = 1.0 / 24.0 + rest * (1.0 / 120.0 + rest * (1.0 / 720.0));
    power * (1.0 + rest * (1.0 + rest * (0.5 + rest * (1.0 / 6.0 + rest * series))))
}

fn sigmoid(x: f32) -> f32 {
    1.0 / (1.0 + exp(-x))
}

/// x times the share of a normal distribution below it. The error function
/// is formula 7.1.26 of Abramowitz and Stegun.
#[inline(always)]
fn gelu(x: f32) -> f32 {
    let z = x.abs() * FRAC_1_SQRT_2;
    let t = 1.0 / (1.0 + 0.327_591_1 * z);
    let series =
        0.254_829_6 + t * (-0.284_496_74 + t * (1.421_413_7 + t * (-1.453_152 + t * 1.061_405_4)));
    let above = 0.5 * t * series * exp(-z * z);
    if x < 0.0 {
        x * above
    } else {
        x * (1.0 - above)
    }
}

fn activate(values: &mut Array2<f32>) {
    values.mapv_inplace(gelu);
}

fn softmax(row: &mut [f32]) {
    let highest = row.iter().copied().fold(f32::NEG_INFINITY, f32::max);
    let mut sum = 0.0;
    for value in row.iter_mut() {
        *value = exp(*value - highest);
    }
    for value in row.iter() {
        sum += value;
    }
    for value in row {
        *value /= sum;
    }
}

/// Turns pairs of values by an angle that grows with their place, which lets
/// an attention tell how far apart two rows are.
struct Turns(Array2<(f32, f32)>);

impl Turns {
    fn new(length: usize) -> Self {
        Self(Array2::from_shape_fn(
            (length, HEAD / 2),
            |(place, pair)| {
                let speed = 10_000_f64.powf(-2.0 * pair as f64 / HEAD as f64);
                let (sin, cos) = (place as f64 * speed).sin_cos();
                (cos as f32, sin as f32)
            },
        ))
    }

    fn apply(&self, rows: ArrayView2<f32>, into: &mut Array2<f32>) {
        for ((from, mut to), turns) in rows
            .rows()
            .into_iter()
            .zip(into.rows_mut())
            .zip(self.0.rows())
        {
            for (pair, (cos, sin)) in turns.iter().enumerate() {
                let (x, y) = (from[2 * pair], from[2 * pair + 1]);
                to[2 * pair] = x * cos - y * sin;
                to[2 * pair + 1] = y * cos + x * sin;
            }
        }
    }
}

/// Lets the rows of a sequence look at each other.
struct Attention {
    gamma: Array1<f32>,
    asks: Dense,
    gates: Dense,
    out: Dense,
}

impl Attention {
    fn read(from: &mut Reader, width: usize) -> Result<Self, String> {
        Ok(Self {
            gamma: from.vector(width)?,
            asks: Dense::read(from, 3 * width, width, false)?,
            gates: Dense::read(from, width / HEAD, width, true)?,
            out: Dense::read(from, width, width, false)?,
        })
    }

    /// Adds to `rows`, which has one sequence of `length` after the other.
    fn add(&self, mut rows: ArrayViewMut2<f32>, length: usize, turns: &Turns) {
        let width = self.gamma.len();
        let input = norm(rows.view(), &self.gamma);
        let asks = self.asks.apply(input.view());
        let gates = self.gates.apply(input.view());
        let mut heard = Array2::zeros((rows.nrows(), width));
        let mut query = Array2::zeros((length, HEAD));
        let mut key = Array2::zeros((length, HEAD));
        let mut shares = Array2::zeros((length, length));
        for start in (0..rows.nrows()).step_by(length) {
            for head in 0..width / HEAD {
                let part = |kind: usize| {
                    let first = kind * width + head * HEAD;
                    asks.slice(s![start..start + length, first..first + HEAD])
                };
                turns.apply(part(0), &mut query);
                turns.apply(part(1), &mut key);
                let scale = 1.0 / (HEAD as f32).sqrt();
                general_mat_mul(scale, &query, &key.t(), 0.0, &mut shares);
                for mut row in shares.rows_mut() {
                    softmax(row.as_slice_mut().expect("rows of an own array"));
                }
                let first = head * HEAD;
                let mut to = heard.slice_mut(s![start..start + length, first..first + HEAD]);
                general_mat_mul(1.0, &shares, &part(2), 0.0, &mut to);
                for (index, mut row) in to.rows_mut().into_iter().enumerate() {
                    row *= sigmoid(gates[[start + index, head]]);
                }
            }
        }
        rows += &self.out.apply(heard.view());
    }
}

/// Lets each row think about itself.
struct FeedForward {
    gamma: Array1<f32>,
    wide: Dense,
    narrow: Dense,
}

impl FeedForward {
    fn read(from: &mut Reader, width: usize) -> Result<Self, String> {
        Ok(Self {
            gamma: from.vector(width)?,
            wide: Dense::read(from, 4 * width, width, true)?,
            narrow: Dense::read(from, width, 4 * width, true)?,
        })
    }

    fn add(&self, mut rows: ArrayViewMut2<f32>) {
        let mut inner = self.wide.apply(norm(rows.view(), &self.gamma).view());
        activate(&mut inner);
        rows += &self.narrow.apply(inner.view());
    }
}

struct Layer {
    attention: Attention,
    feed_forward: FeedForward,
}

impl Layer {
    fn read(from: &mut Reader, width: usize) -> Result<Self, String> {
        Ok(Self {
            attention: Attention::read(from, width)?,
            feed_forward: FeedForward::read(from, width)?,
        })
    }

    fn add(&self, mut rows: ArrayViewMut2<f32>, length: usize, turns: &Turns) {
        self.attention.add(rows.view_mut(), length, turns);
        self.feed_forward.add(rows);
    }
}

/// Joins `bands` neighboring bands and three frames to one row.
struct Convolution {
    bands: usize,
    dense: Dense,
}

impl Convolution {
    fn read(
        from: &mut Reader,
        outputs: usize,
        inputs: usize,
        bands: usize,
    ) -> Result<Self, String> {
        Ok(Self {
            bands,
            dense: Dense::read(from, outputs, bands * 3 * inputs, true)?,
        })
    }

    /// `rows` has the frames of one band after those of the other.
    fn apply(&self, rows: &Array2<f32>, frames: usize) -> Array2<f32> {
        let width = rows.ncols();
        let bands = rows.nrows() / frames / self.bands;
        let mut result = Array2::zeros((bands * frames, self.dense.weights.nrows()));
        let mut patches = Array2::zeros((frames, self.bands * 3 * width));
        for (band, mut output) in result.axis_chunks_iter_mut(Axis(0), frames).enumerate() {
            for near in 0..self.bands {
                let start = (band * self.bands + near) * frames;
                let from = rows.slice(s![start..start + frames, ..]);
                for (shift, first) in (0..3).map(|shift| (shift, (near * 3 + shift) * width)) {
                    let mut to = patches.slice_mut(s![.., first..first + width]);
                    // The frame before, the frame itself and the one after.
                    match shift {
                        0 => to.slice_mut(s![1.., ..]).assign(&from.slice(s![..-1, ..])),
                        1 => to.assign(&from),
                        _ => to.slice_mut(s![..-1, ..]).assign(&from.slice(s![1.., ..])),
                    }
                }
            }
            output.assign(&self.dense.apply(patches.view()));
        }
        activate(&mut result);
        result
    }
}

struct Block {
    across_bands: Layer,
    across_time: Layer,
    joined: Convolution,
}

struct Network {
    scale: Array1<f32>,
    shift: Array1<f32>,
    stem: Convolution,
    blocks: Vec<Block>,
    linear: Dense,
    layers: Vec<Layer>,
    gamma: Array1<f32>,
    head: Dense,
}

impl Network {
    /// Reads what `scripts/build_beat_model.py` wrote.
    fn read(bytes: &[u8]) -> Result<Self, String> {
        let from = &mut Reader(bytes);
        if from.bytes(4)? != b"BT01" {
            return Err("This is not a beat model".into());
        }
        let network = Self {
            scale: from.vector(MELS)?,
            shift: from.vector(MELS)?,
            stem: Convolution::read(from, HEAD, 1, 4)?,
            blocks: [HEAD, 2 * HEAD, 4 * HEAD]
                .into_iter()
                .map(|width| {
                    Ok(Block {
                        across_bands: Layer::read(from, width)?,
                        across_time: Layer::read(from, width)?,
                        joined: Convolution::read(from, 2 * width, width, 2)?,
                    })
                })
                .collect::<Result<_, String>>()?,
            linear: Dense::read(from, DEEP, 4 * WIDE, true)?,
            layers: (0..6)
                .map(|_| Layer::read(from, DEEP))
                .collect::<Result<_, _>>()?,
            gamma: from.vector(DEEP)?,
            head: Dense::read(from, 2, DEEP, true)?,
        };
        if from.0.is_empty() {
            Ok(network)
        } else {
            Err("The beat model has too much in it".into())
        }
    }

    /// Gives a row for each frame of `spectrogram`: how sure it is of a beat
    /// that begins no bar, and of one that does.
    fn run(&self, spectrogram: &Array2<f32>, check: Check) -> Result<Array2<f32>, String> {
        let frames = spectrogram.nrows();
        let turns = Turns::new(frames.max(MELS));
        let mut input = Array2::zeros((MELS * frames, 1));
        for (band, mut rows) in input.axis_chunks_iter_mut(Axis(0), frames).enumerate() {
            Zip::from(&mut rows.column_mut(0))
                .and(&spectrogram.column(band))
                .for_each(|to, from| *to = from * self.scale[band] + self.shift[band]);
        }
        let mut rows = self.stem.apply(&input, frames);
        for block in &self.blocks {
            check()?;
            let bands = rows.nrows() / frames;
            for start in (0..frames).step_by(TOGETHER) {
                let many = TOGETHER.min(frames - start);
                let place = |row: usize| (row % bands) * frames + start + row / bands;
                let mut turned =
                    Array2::from_shape_fn((many * bands, rows.ncols()), |(row, column)| {
                        rows[[place(row), column]]
                    });
                block.across_bands.add(turned.view_mut(), bands, &turns);
                for (row, values) in turned.rows().into_iter().enumerate() {
                    rows.row_mut(place(row)).assign(&values);
                }
            }
            for band in rows.axis_chunks_iter_mut(Axis(0), frames) {
                check()?;
                block.across_time.add(band, frames, &turns);
            }
            rows = block.joined.apply(&rows, frames);
        }
        let bands = rows.nrows() / frames;
        let flat = Array2::from_shape_fn((frames, bands * WIDE), |(frame, column)| {
            rows[[column / WIDE * frames + frame, column % WIDE]]
        });
        let mut rows = self.linear.apply(flat.view());
        for layer in &self.layers {
            check()?;
            layer.add(rows.view_mut(), frames, &turns);
        }
        Ok(self.head.apply(norm(rows.view(), &self.gamma).view()))
    }
}

#[cfg(test)]
#[path = "native_beat_model_tests.rs"]
mod tests;
