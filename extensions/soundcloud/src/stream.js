// Finds the audio address of a song and downloads it.

const PRESETS = [
  {pattern: /^aac_160k/, bitrate: 160000, codec: "aac"},
  {pattern: /^(mp3|abr)/, bitrate: 128000, codec: "mp3"},
  {pattern: /^aac/, bitrate: 96000, codec: "aac"}
];
const QUALITY_ORDER = {high: ["aac160", "mp3", "aac96"], low: ["aac96", "mp3", "aac160"]};

function qualityOf(value) { return clean(value).toLowerCase() === "low" ? "low" : "high"; }

// The open renditions, best first for the wanted quality. Opus is left out:
// its segments cannot be joined into a file every player reads.
function renditionsOf(track, quality) {
  const list = [];
  for (const item of openTranscodings(track)) {
    const mime = clean(at(item, "format", "mime_type")), preset = clean(item.preset);
    if (/opus|ogg/i.test(mime + preset)) continue;
    const kind = PRESETS.find(entry => entry.pattern.test(preset))
      || (/mp4a|aac/i.test(mime) ? PRESETS[2] : /mpeg/.test(mime) ? PRESETS[1] : null);
    if (!kind) continue;
    const protocol = item.format.protocol;
    list.push({
      url: item.url, protocol, codec: kind.codec, bitrate: kind.bitrate, mime: mime.split(";")[0],
      rank: QUALITY_ORDER[quality].indexOf(kind.codec === "mp3" ? "mp3" : kind.bitrate === 160000 ? "aac160" : "aac96")
        + (kind.codec === "mp3" && protocol === "hls" ? 0.5 : 0)
    });
  }
  return list.sort((first, second) => first.rank - second.rank);
}

// The signed address behind a rendition; empty when it is gone.
function signedAddress(track, rendition) {
  let answer;
  try { answer = getJson(rendition.url, {track_authorization: track.track_authorization}); }
  catch (error) {
    if (error.kind === "not_found" || error.kind === "unknown") return "";
    throw error;
  }
  const url = clean(answer.url);
  return /^https:\/\//.test(url) ? url : "";
}

function expiryOf(url) {
  const seconds = Number((/[?&]expires=(\d{10})(?!\d)/i.exec(url) || [])[1]);
  return seconds ? seconds * 1000 : 0;
}

// The first rendition that has an address, as {rendition, url}.
function openAudio(track, quality, accepts) {
  for (const rendition of renditionsOf(track, quality)) {
    if (!accepts(rendition)) continue;
    stopIfCancelled();
    const url = signedAddress(track, rendition);
    if (url) return {rendition, url};
  }
  return null;
}

function resolveStream(trackId, quality, options) {
  const containers = at(options, "containers") || ["m4a", "mp3", "hls"];
  const track = rawTrack(trackId);
  const audio = openAudio(track, qualityOf(quality), rendition =>
    containers.indexOf(rendition.protocol === "hls" ? "hls" : rendition.codec === "aac" ? "m4a" : "mp3") >= 0);
  if (!audio) return null;
  const song = songEntry(track), rendition = audio.rendition;
  return compact({
    url: audio.url, protocol: rendition.protocol,
    mime_type: rendition.protocol === "hls" ? "application/x-mpegURL" : rendition.mime,
    container: rendition.codec === "aac" ? "m4a" : "mp3", codec: rendition.codec, bitrate: rendition.bitrate,
    duration_ms: song.duration_ms, expires_at: expiryOf(audio.url),
    title: song.name, artist: song.artists, album: song.album_name, isrc: song.isrc,
    quality: rendition.codec.toUpperCase() + " " + rendition.bitrate / 1000 + " kbps"
  });
}

function saveAudio(track, quality, outputPath) {
  const audio = openAudio(track, quality, () => true);
  if (!audio) throw failure("not_found", "not found: " + SOURCE + " has no full recording of this song to save");
  const mp3 = audio.rendition.codec === "mp3";
  const target = withExtension(outputPath, mp3 ? "mp3" : "m4a");
  const raw = mp3 ? target : withExtension(outputPath, "part");
  let result, media = null;
  if (audio.rendition.protocol === "hls") {
    const response = send(audio.url, {headers: {"User-Agent": WEB_AGENT}});
    if (!response.ok) {
      throw transferFailure({error_type: "network", error: "the playlist was refused", http_status: response.status}, SOURCE);
    }
    media = requireWholePlaylist(readMediaPlaylist(response.text(), audio.url), SOURCE);
    result = file.downloadSegments((media.init ? [media.init] : []).concat(media.segments), raw, {maxParallel: 4});
  } else result = file.download(audio.url, raw, {});
  if (!result.success) throw transferFailure(result, SOURCE);
  // The playlist states the length of an MP3, the finished file that of AAC.
  const done = mp3 ? {durationMs: media ? media.durationMs : 0} : finishAudioFile(raw, target);
  try { if (done.durationMs) requireWholeSong(done.durationMs, positive(track.full_duration)); }
  catch (error) { file.delete(target); throw error; }
  return {target, rendition: audio.rendition, durationMs: done.durationMs, sampleRate: done.sampleRate};
}

function download(trackId, quality, outputPath, progress, options) {
  try {
    let track = rawTrack(trackId), saved;
    try { saved = saveAudio(track, qualityOf(quality), outputPath); }
    catch (error) {
      if (!error.refused) throw error;
      // The signature ran out on the way; a new one is good for hours.
      track = rawTrack(trackId);
      saved = saveAudio(track, qualityOf(quality), outputPath);
    }
    if (typeof progress === "function") progress(100);
    const song = songEntry(track), extension = saved.rendition.codec === "mp3" ? "mp3" : "m4a";
    return compact({
      success: true, file_path: saved.target, audio_codec: saved.rendition.codec, sample_rate: saved.sampleRate,
      duration_ms: saved.durationMs || song.duration_ms, title: song.name, artist: song.artists, album: song.album_name,
      release_date: song.release_date, cover_url: song.cover_url, isrc: song.isrc, upc: song.upc, genre: song.genre,
      label: song.label, copyright: song.copyright, explicit: song.explicit,
      actual_extension: extension, output_extension: extension, actual_container: extension
    });
  } catch (error) { return downloadFailure(error); }
}
