// Turns raw AAC frames (ADTS), the form audio-only HLS segments may have, into
// an M4A file.

const AAC_RATES = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350];

// Calls frame(offset, headerLength, length, header) for every AAC frame. Tags
// that segments carry in front of their first frame are skipped.
function walkFrames(source, visit) {
  let window = new Uint8Array(0), start = 0, offset = 0;
  const need = length => {
    if (offset >= start && offset + length <= start + window.length) return true;
    if (offset + length > source.size) return false;
    window = source.read(offset, Math.min(COPY_BLOCK, source.size - offset));
    start = offset;
    return true;
  };
  while (offset < source.size) {
    if (!need(10)) {
      if (source.size - offset >= 7) { if (!need(source.size - offset)) break; } else break;
    }
    const at = offset - start;
    if (window[at] === 0x49 && window[at + 1] === 0x44 && window[at + 2] === 0x33) {
      offset += 10 + ((window[at + 6] & 127) << 21 | (window[at + 7] & 127) << 14 | (window[at + 8] & 127) << 7 | window[at + 9] & 127);
      continue;
    }
    if (window[at] !== 0xff || (window[at + 1] & 0xf6) !== 0xf0) throw failure("unknown", "the audio stream is damaged");
    const header = window[at + 1] & 1 ? 7 : 9;
    const length = (window[at + 3] & 3) << 11 | window[at + 4] << 3 | window[at + 5] >> 5;
    if (length <= header || (window[at + 6] & 3) !== 0) throw failure("unknown", "the audio stream is damaged");
    if (!need(length)) throw failure("network", "the download is incomplete");
    const begin = offset - start;
    visit(window.subarray(begin + header, begin + length), window.subarray(begin, begin + 7));
    offset += length;
  }
  if (offset !== source.size) throw failure("network", "the download is incomplete");
}

function aacDescription(profile, rateIndex, channels, averageBitrate) {
  const config = (profile + 1) << 11 | rateIndex << 7 | channels << 3;
  const specific = new Uint8Array([5, 2, config >> 8, config & 255]);
  const decoder = joinBytes([new Uint8Array([4, 13 + specific.length, 0x40, 0x15, 0, 0, 0]),
    u32Bytes(averageBitrate, averageBitrate), specific]);
  const stream = joinBytes([new Uint8Array([3, 3 + decoder.length + 3, 0, 1, 0]), decoder, new Uint8Array([6, 1, 2])]);
  const rate = AAC_RATES[rateIndex];
  const entry = joinBytes([u32Bytes(0, 1, 0, 0), new Uint8Array([0, channels, 0, 16]), u32Bytes(0),
    u32Bytes(rate < 65536 ? rate * 65536 : 0)]);
  return makeBox("stsd", u32Bytes(0, 1), makeBox("mp4a", entry, makeBox("esds", u32Bytes(0), stream)));
}

function wrapAacFrames(source, sink) {
  const sizes = [];
  let format = "", first = null, total = 0;
  walkFrames(source, (payload, header) => {
    const key = [header[2] & 0xfd, header[3] & 0xc0].join();
    if (!first) { first = header.slice(); format = key; }
    if (key !== format) throw failure("unavailable", "the audio changes its format");
    sizes.push(payload.length);
    total += payload.length;
  });
  if (!first) throw failure("unknown", "the audio stream is empty");
  const rateIndex = first[2] >> 2 & 15, channels = (first[2] & 1) << 2 | first[3] >> 6;
  const rate = AAC_RATES[rateIndex];
  if (!rate || !channels) throw failure("unavailable", "the audio format is not supported");
  const seconds = sizes.length * 1024 / rate;
  const perChunk = 48;
  const chunks = chunksOf(sizes, perChunk)
    .map(group => ({size: group.reduce((sum, size) => sum + size, 0), samples: group.length}));
  const durationMs = writeHead({
    timescale: rate, skip: 0, sizes, chunks,
    durations: [{count: sizes.length, value: 1024}],
    description: aacDescription(first[2] >> 6, rateIndex, channels, Math.round(total * 8 / seconds))
  }, sink);
  let pending = [], waiting = 0;
  const flush = () => {
    stopIfCancelled();
    if (waiting) sink(joinBytes(pending));
    pending = [];
    waiting = 0;
  };
  walkFrames(source, payload => {
    pending.push(payload.slice());
    waiting += payload.length;
    if (waiting >= COPY_BLOCK / 2) flush();
  });
  flush();
  return {durationMs, sampleRate: rate};
}
