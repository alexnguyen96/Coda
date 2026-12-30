"use strict";
const assert = require("assert");
const fs = require("fs");
const path = require("path");
const {load, plain, test} = require("./harness");

const app = load("soundcloud");
const finish = app.part("finishAudioFile");
const readMedia = app.part("readMediaPlaylist"), whole = app.part("requireWholePlaylist");
const fixture = name => fs.readFileSync(path.join(__dirname, "fixtures", name));

// The boxes of a file as {path: [body, ...]}.
function boxes(bytes) {
  const found = {};
  (function walk(start, end, parent) {
    while (start + 8 <= end) {
      const size = bytes.readUInt32BE(start), type = bytes.toString("latin1", start + 4, start + 8);
      assert(size >= 8 && start + size <= end, type + " leaves its parent");
      const name = parent + type;
      (found[name] = found[name] || []).push(bytes.slice(start + 8, start + size));
      if (/^(moov|trak|mdia|minf|stbl|moof|traf|edts)$/.test(type)) walk(start + 8, start + size, name + "/");
      start += size;
    }
    assert.strictEqual(start, end);
  })(0, bytes.length, "");
  return found;
}

// The audio frames an ordinary file's index points at.
function indexed(bytes) {
  const found = boxes(bytes), table = "moov/trak/mdia/minf/stbl/";
  const sizes = found[table + "stsz"][0], places = found[table + "stco"][0], groups = found[table + "stsc"][0];
  const perChunk = chunk => {
    let samples = 0;
    for (let index = 0; index < groups.readUInt32BE(4); index++) {
      if (groups.readUInt32BE(8 + index * 12) <= chunk + 1) samples = groups.readUInt32BE(12 + index * 12);
    }
    return samples;
  };
  const frames = [];
  for (let chunk = 0; chunk < places.readUInt32BE(4); chunk++) {
    let offset = places.readUInt32BE(8 + chunk * 4);
    for (let left = perChunk(chunk); left > 0; left--) {
      const size = sizes.readUInt32BE(12 + frames.length * 4);
      frames.push(bytes.slice(offset, offset + size));
      offset += size;
    }
  }
  assert.strictEqual(frames.length, sizes.readUInt32BE(8));
  return {found, frames};
}

function converted(bytes) {
  app.files.clear();
  app.files.set("/s/raw.part", bytes);
  const audio = plain(finish("/s/raw.part", "/s/song.m4a"));
  assert.deepStrictEqual(Array.from(app.files.keys()), ["/s/song.m4a"]);
  return Object.assign({audio}, indexed(app.files.get("/s/song.m4a")));
}

test("a fragmented file becomes an ordinary one with the same audio", () => {
  const source = fixture("tone-fragmented.m4a");
  const {audio, found, frames} = converted(source);
  assert.deepStrictEqual(Object.keys(found).filter(name => !name.includes("/")), ["ftyp", "moov", "mdat"]);
  assert(Buffer.concat(frames).equals(Buffer.concat(boxes(source).mdat)));
  assert(Buffer.concat(frames).equals(found.mdat[0]));
  const samples = found["moov/trak/mdia/mdhd"][0].readUInt32BE(16);
  // Three seconds and the encoder's first frame; the last frame is short.
  assert.strictEqual(samples, 3 * 22050 + 1024);
  assert.strictEqual(audio.sampleRate, 22050);
  assert.strictEqual(audio.durationMs, Math.round(samples / 22050 * 1000));
  assert(found["moov/trak/mdia/minf/stbl/stsd"][0].equals(boxes(source)["moov/trak/mdia/minf/stbl/stsd"][0]));
});

test("raw frames with segment tags become an ordinary file", () => {
  const source = fixture("tone.aac");
  // Segments start with a tag of their own, whose length has seven bits a byte.
  const tag = Buffer.concat([Buffer.from("ID3\x04\0\0\0\0\x01\x02", "latin1"), Buffer.alloc(130)]);
  const {audio, found, frames} = converted(Buffer.concat([tag, source, tag, source]));
  const expected = [];
  for (let offset = 0; offset < source.length;) {
    const size = (source[offset + 3] & 3) << 11 | source[offset + 4] << 3 | source[offset + 5] >> 5;
    expected.push(source.slice(offset + 7, offset + size));
    offset += size;
  }
  assert.strictEqual(frames.length, expected.length * 2);
  assert(Buffer.concat(frames).equals(Buffer.concat(expected.concat(expected))));
  assert.strictEqual(audio.durationMs, Math.round(frames.length * 1024 / 22050 * 1000));
  assert(found["moov/trak/mdia/minf/stbl/stsd"][0].includes(Buffer.from("esds")));
});

test("incomplete and foreign files are refused and leave nothing behind", () => {
  const source = fixture("tone-fragmented.m4a"), raw = fixture("tone.aac");
  for (const bytes of [
    source.slice(0, source.length - 1000), source.slice(0, 5000), raw.slice(0, raw.length - 5), Buffer.alloc(4000), Buffer.alloc(10)
  ]) {
    app.files.clear();
    app.files.set("/s/raw.part", bytes);
    assert.throws(() => finish("/s/raw.part", "/s/song.m4a"));
    assert.strictEqual(app.files.size, 0);
  }
});

const PLAYLIST = [
  "#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:10", "#EXT-X-MAP:URI=\"init.mp4?a=1\"", "#EXTINF:9.984,", "data000.m4s?a=1",
  "#EXTINF:4.5,", "https://media.example.invalid/data001.m4s", "#EXT-X-ENDLIST", ""
].join("\n");

test("a media playlist lists its parts with whole addresses", () => {
  const found = plain(readMedia(PLAYLIST, "https://play.example.invalid/x/list.m3u8?sig=/q/"));
  assert.strictEqual(found.init, "https://play.example.invalid/x/init.mp4?a=1");
  assert.deepStrictEqual(found.segments, ["https://play.example.invalid/x/data000.m4s?a=1", "https://media.example.invalid/data001.m4s"]);
  assert.strictEqual(found.durationMs, 14484);
  assert(whole(readMedia(PLAYLIST, "https://play.example.invalid/")));
});

test("protected and unfinished playlists are refused", () => {
  const base = "https://play.example.invalid/";
  const key = PLAYLIST.replace("#EXTINF", "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://x\"\n#EXTINF");
  assert.throws(() => whole(readMedia(key, base), "Source"), /protected/);
  assert.throws(() => whole(readMedia(PLAYLIST.replace("#EXT-X-ENDLIST", ""), base), "Source"), /incomplete/);
  assert.throws(() => readMedia("<html>", base), /not readable/);
});
