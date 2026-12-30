// Writes ordinary M4A files. Streams arrive as fragmented MP4 or as raw AAC
// frames; players and tag editors expect one index in front of the audio.
//
// `source` is {size, read(offset, length)} and `sink` is a function that takes
// the next bytes of the new file.

const COPY_BLOCK = 1 << 20;

function be32(bytes, offset) {
  return ((bytes[offset] << 24) | (bytes[offset + 1] << 16) | (bytes[offset + 2] << 8) | bytes[offset + 3]) >>> 0;
}

function be64(bytes, offset) { return be32(bytes, offset) * 4294967296 + be32(bytes, offset + 4); }

function boxType(bytes, offset) {
  return String.fromCharCode(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]);
}

function joinBytes(parts) {
  let length = 0;
  for (const part of parts) length += part.length;
  const result = new Uint8Array(length);
  let offset = 0;
  for (const part of parts) { result.set(part, offset); offset += part.length; }
  return result;
}

function u32Bytes() {
  const result = new Uint8Array(arguments.length * 4);
  for (let index = 0; index < arguments.length; index++) putU32(result, index * 4, arguments[index]);
  return result;
}

function putU32(bytes, offset, value) {
  bytes[offset] = value >>> 24;
  bytes[offset + 1] = value >>> 16;
  bytes[offset + 2] = value >>> 8;
  bytes[offset + 3] = value;
}

function asciiBytes(text) {
  const result = new Uint8Array(text.length);
  for (let index = 0; index < text.length; index++) result[index] = text.charCodeAt(index);
  return result;
}

function makeBox(type) {
  const body = joinBytes(Array.prototype.slice.call(arguments, 1));
  return joinBytes([u32Bytes(body.length + 8), asciiBytes(type), body]);
}

// The boxes between two offsets as {type, start, body, end}.
function listBoxes(bytes, start, end) {
  const result = [];
  while (start + 8 <= end) {
    let size = be32(bytes, start), header = 8;
    if (size === 1 && start + 16 <= end) { size = be64(bytes, start + 8); header = 16; }
    else if (size === 0) size = end - start;
    if (size < header || start + size > end) throw failure("unknown", "the audio file is damaged");
    result.push({type: boxType(bytes, start + 4), start, body: start + header, end: start + size});
    start += size;
  }
  return result;
}

function childBox(bytes, parent, path) {
  let current = parent;
  for (const type of path.split("/")) {
    current = current && listBoxes(bytes, current.body, current.end).find(box => box.type === type);
  }
  return current;
}

function copyOf(bytes, box) { return bytes.slice(box.start, box.end); }

// Run lengths of equal values, as stts and stsc store them.
function pushRun(runs, count, value) {
  const last = runs[runs.length - 1];
  if (last && last.value === value) last.count += count;
  else runs.push({count, value});
}

// Reads the index of a fragmented file: the setup of its audio track and the
// place, size and length of every sample.
function readFragments(source) {
  let moov = null, setup = null, offset = 0, media = 0;
  const chunks = [], sizes = [], durations = [];
  while (offset + 8 <= source.size) {
    const head = source.read(offset, Math.min(16, source.size - offset));
    let size = be32(head, 0);
    const type = boxType(head, 4);
    if (size === 1) size = be64(head, 8);
    else if (size === 0) size = source.size - offset;
    if (size < 8 || offset + size > source.size) throw failure("network", "the download is incomplete");
    if (type === "moov") {
      moov = source.read(offset, size);
      setup = readTrackSetup(moov);
    } else if (type === "moof") {
      if (!setup) throw failure("unknown", "the audio file has no setup");
      readFragment(source.read(offset, size), offset, setup, chunks, sizes, durations);
    } else if (type === "mdat") media += size;
    offset += size;
  }
  if (offset !== source.size) throw failure("network", "the download is incomplete");
  if (!setup || !chunks.length || !media) throw failure("unknown", "the file is not fragmented audio");
  for (const chunk of chunks) {
    if (chunk.offset + chunk.size > source.size) throw failure("network", "the download is incomplete");
  }
  return Object.assign(setup, {chunks, sizes, durations});
}

function readTrackSetup(moov) {
  const root = listBoxes(moov, 0, moov.length)[0];
  const tracks = listBoxes(moov, root.body, root.end).filter(box => box.type === "trak");
  const trak = tracks.find(box => {
    const handler = childBox(moov, box, "mdia/hdlr");
    return handler && boxType(moov, handler.body + 8) === "soun";
  });
  if (!trak) throw failure("unknown", "the file has no audio track");
  const header = childBox(moov, trak, "tkhd"), media = childBox(moov, trak, "mdia/mdhd");
  const table = childBox(moov, trak, "mdia/minf/stbl/stsd");
  const data = childBox(moov, trak, "mdia/minf/dinf"), sound = childBox(moov, trak, "mdia/minf/smhd");
  const edits = childBox(moov, trak, "edts/elst");
  const id = be32(moov, header.body + (moov[header.body] === 1 ? 20 : 12));
  const defaults = {duration: 0, size: 0};
  const extend = childBox(moov, root, "mvex");
  if (extend) {
    for (const box of listBoxes(moov, extend.body, extend.end)) {
      if (box.type !== "trex" || be32(moov, box.body + 4) !== id) continue;
      defaults.duration = be32(moov, box.body + 12);
      defaults.size = be32(moov, box.body + 16);
    }
  }
  let skip = 0;
  if (edits && be32(moov, edits.body + 4) === 1) {
    const wide = moov[edits.body] === 1;
    const start = wide ? be64(moov, edits.body + 16) : be32(moov, edits.body + 12);
    if (start < (wide ? 4503599627370496 : 0x80000000)) skip = start;
  }
  return {
    id, defaults, skip,
    timescale: be32(moov, media.body + (moov[media.body] === 1 ? 20 : 12)),
    description: copyOf(moov, table),
    data: data && copyOf(moov, data),
    sound: sound && copyOf(moov, sound)
  };
}

function readFragment(moof, moofOffset, setup, chunks, sizes, durations) {
  const root = listBoxes(moof, 0, moof.length)[0];
  for (const traf of listBoxes(moof, root.body, root.end)) {
    if (traf.type !== "traf") continue;
    const boxes = listBoxes(moof, traf.body, traf.end);
    const header = boxes.find(box => box.type === "tfhd");
    if (!header || be32(moof, header.body + 4) !== setup.id) continue;
    const flags = be32(moof, header.body) & 0xffffff;
    let cursor = header.body + 8;
    let base = moofOffset;
    if (flags & 1) { base = be64(moof, cursor); cursor += 8; }
    if (flags & 2) cursor += 4;
    let duration = setup.defaults.duration, size = setup.defaults.size;
    if (flags & 8) { duration = be32(moof, cursor); cursor += 4; }
    if (flags & 16) size = be32(moof, cursor);
    let next = base;
    for (const run of boxes) {
      if (run.type !== "trun") continue;
      const runFlags = be32(moof, run.body) & 0xffffff;
      const count = be32(moof, run.body + 4);
      let at = run.body + 8;
      if (runFlags & 1) { next = base + (be32(moof, at) | 0); at += 4; }
      if (runFlags & 4) at += 4;
      const width = 4 * ((runFlags >> 8 & 1) + (runFlags >> 9 & 1) + (runFlags >> 10 & 1) + (runFlags >> 11 & 1));
      if (at + width * count > run.end) throw failure("unknown", "the audio file is damaged");
      const start = next;
      for (let index = 0; index < count; index++) {
        let field = at + index * width;
        let length = duration, bytes = size;
        if (runFlags & 256) { length = be32(moof, field); field += 4; }
        if (runFlags & 512) bytes = be32(moof, field);
        pushRun(durations, 1, length);
        sizes.push(bytes);
        next += bytes;
      }
      if (count) chunks.push({offset: start, size: next - start, samples: count});
    }
  }
}

// The complete moov for the samples, with the audio starting at `start`.
function buildIndex(track, start) {
  const total = track.durations.reduce((sum, run) => sum + run.count * run.value, 0);
  const played = Math.max(0, total - track.skip);
  const wide = start + track.chunks.reduce((sum, chunk) => sum + chunk.size, 0) > 4294967295;
  const matrix = u32Bytes(65536, 0, 0, 0, 65536, 0, 0, 0, 1073741824);

  const times = new Uint8Array(8 + track.durations.length * 8);
  putU32(times, 4, track.durations.length);
  track.durations.forEach((run, index) => {
    putU32(times, 8 + index * 8, run.count);
    putU32(times, 12 + index * 8, run.value);
  });
  const sizes = new Uint8Array(12 + track.sizes.length * 4);
  putU32(sizes, 8, track.sizes.length);
  for (let index = 0; index < track.sizes.length; index++) putU32(sizes, 12 + index * 4, track.sizes[index]);

  const groups = [];
  const places = new Uint8Array(8 + track.chunks.length * (wide ? 8 : 4));
  putU32(places, 4, track.chunks.length);
  let offset = start;
  track.chunks.forEach((chunk, index) => {
    if (!groups.length || groups[groups.length - 1][1] !== chunk.samples) groups.push([index + 1, chunk.samples, 1]);
    if (wide) {
      putU32(places, 8 + index * 8, Math.floor(offset / 4294967296));
      putU32(places, 12 + index * 8, offset % 4294967296);
    } else putU32(places, 8 + index * 4, offset);
    offset += chunk.size;
  });

  const table = makeBox("stbl", track.description,
    makeBox("stts", times),
    makeBox("stsc", u32Bytes(0, groups.length), joinBytes(groups.map(group => u32Bytes.apply(null, group)))),
    makeBox("stsz", sizes),
    makeBox(wide ? "co64" : "stco", places));
  const sound = track.sound || makeBox("smhd", u32Bytes(0, 0));
  const data = track.data || makeBox("dinf", makeBox("dref", u32Bytes(0, 1), makeBox("url ", u32Bytes(1))));
  const media = makeBox("mdia",
    makeBox("mdhd", u32Bytes(0, 0, 0, track.timescale, total, 0x55c40000)),
    makeBox("hdlr", u32Bytes(0, 0), asciiBytes("soun"), u32Bytes(0, 0, 0), asciiBytes("SoundHandler\0")),
    makeBox("minf", sound, data, table));
  const parts = [makeBox("tkhd", u32Bytes(7, 0, 0, 1, 0, played, 0, 0, 0, 0x01000000), matrix, u32Bytes(0, 0))];
  if (track.skip) parts.push(makeBox("edts", makeBox("elst", u32Bytes(0, 1, played, track.skip, 65536))));
  parts.push(media);
  return {
    durationMs: Math.round(played / track.timescale * 1000),
    bytes: makeBox("moov",
      makeBox("mvhd", u32Bytes(0, 0, 0, track.timescale, played, 65536, 0x01000000, 0, 0), matrix,
        u32Bytes(0, 0, 0, 0, 0, 0, 2)),
      makeBox.apply(null, ["trak"].concat(parts)))
  };
}

// Writes the head of the file: everything in front of the audio itself.
function writeHead(track, sink) {
  const type = makeBox("ftyp", asciiBytes("M4A "), u32Bytes(512), asciiBytes("M4A mp42isom"));
  const media = track.chunks.reduce((sum, chunk) => sum + chunk.size, 0);
  const wide = media + 8 > 4294967295;
  const front = type.length + buildIndex(track, 0).bytes.length + (wide ? 16 : 8);
  // A file near 4 GB would switch to wide offsets and grow; no song does.
  if (front + media > 4294967295) throw failure("unavailable", "the audio is too long");
  const index = buildIndex(track, front);
  sink(joinBytes([type, index.bytes, u32Bytes(media + 8), asciiBytes("mdat")]));
  return index.durationMs;
}

// Rewrites a fragmented file as an ordinary one; returns its length.
function flattenFragments(source, sink) {
  const track = readFragments(source);
  const durationMs = writeHead(track, sink);
  for (const chunk of track.chunks) {
    for (let done = 0; done < chunk.size; done += COPY_BLOCK) {
      stopIfCancelled();
      sink(source.read(chunk.offset + done, Math.min(COPY_BLOCK, chunk.size - done)));
    }
  }
  return {durationMs, sampleRate: track.timescale};
}
