// Finds the audio addresses of a song and downloads them.

// Which of these gets addresses changes over time, so they are asked in turn.
const PLAYER_CLIENTS = [
  {
    number: "92", agent: "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
    client: {clientName: "IOS_PRODUCER", clientVersion: "0.147.945", deviceMake: "Apple", deviceModel: "iPhone16,2",
      osName: "iPhone", osVersion: "18.3.2.22D82"}
  },
  {
    number: "5", agent: "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
    client: {clientName: "IOS", clientVersion: "21.26.4", deviceMake: "Apple", deviceModel: "iPhone16,2",
      osName: "iPhone", osVersion: "18.3.2.22D82"}
  },
  {
    number: "101", agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
    client: {clientName: "VISIONOS", clientVersion: "1.02", deviceMake: "Apple", deviceModel: "RealityDevice17,1",
      osName: "visionOS", osVersion: "26.5.23O471"}
  },
  {
    number: "28", agent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
    client: {clientName: "ANDROID_VR", clientVersion: "1.65.10", deviceMake: "Oculus", deviceModel: "Quest 3",
      osName: "Android", osVersion: "12L", androidSdkVersion: 32}
  }
];
const RANGE_BYTES = 1 << 20;
const EXPIRY_MARGIN_MS = 10 * 60 * 1000;

const players = memo(60);

function askPlayer(videoId, profile) {
  const response = send("https://www.youtube.com/youtubei/v1/player?prettyPrint=false", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "User-Agent": profile.agent,
      "X-YouTube-Client-Name": profile.number,
      "X-YouTube-Client-Version": profile.client.clientVersion
    },
    body: JSON.stringify({
      context: {client: Object.assign({}, profile.client, {hl: "en", gl: "US"})},
      videoId, contentCheckOk: true, racyCheckOk: true
    })
  });
  return readJson(response, SOURCE);
}

function readFormat(format) {
  const mime = String(format.mimeType || "");
  const codec = (/codecs="([^"]+)"/.exec(mime) || [])[1] || "";
  return {
    url: format.url, itag: format.itag, mime: mime.split(";")[0], codec,
    container: mime.startsWith("audio/webm") ? "webm" : "m4a",
    bitrate: positive(format.averageBitrate) || positive(format.bitrate),
    sampleRate: positive(format.audioSampleRate), size: positive(format.contentLength),
    durationMs: positive(format.approxDurationMs)
  };
}

// The pictures of a video that every phone can decode.
function readPictures(formats) {
  return formats.filter(format => /^video\/mp4; ?codecs="avc1/.test(format.mimeType || "")
    && /^https:\/\//.test(format.url || "") && positive(format.height)).map(format => ({
    url: format.url, mime: "video/mp4", width: positive(format.width), height: positive(format.height),
    bitrate: positive(format.averageBitrate) || positive(format.bitrate), durationMs: positive(format.approxDurationMs)
  }));
}

// The audio an answer offers, without dubbed and loudness-processed copies.
function readPlayer(answer, profile) {
  const data = answer.streamingData || {}, details = answer.videoDetails || {};
  const formats = (data.adaptiveFormats || []).filter(format => /^audio\//.test(format.mimeType || "")
    && /^https:\/\//.test(format.url || "") && !format.isDrc
    && !(format.audioTrack && format.audioTrack.audioIsDefault === false)).map(readFormat);
  const seconds = positive(data.expiresInSeconds);
  const stated = formats.length ? Number((/[?&/]expire[=/](\d{10})/.exec(formats[0].url) || [])[1]) * 1000 : 0;
  return {
    formats, pictures: readPictures(data.adaptiveFormats || []), playlist: /^https:\/\//.test(data.hlsManifestUrl || "") ? data.hlsManifestUrl : "",
    expiresAt: stated || (seconds ? Date.now() + seconds * 1000 : 0),
    agent: profile.agent, client: profile.client.clientName,
    title: clean(details.title), artist: clean(details.author).replace(/\s+-\s+Topic$/, ""),
    durationMs: positive(details.lengthSeconds) * 1000, live: details.isLive === true
  };
}

function playerFor(videoId, renew) {
  const known = players.get(videoId);
  if (known && !renew) return known;
  // After a refused address the client that gave it is asked last.
  const failed = known && known.client;
  if (known) players.remove(videoId);
  const order = PLAYER_CLIENTS.slice().sort((first, second) =>
    Number(first.client.clientName === failed) - Number(second.client.clientName === failed));
  let reason = "", problem = null;
  for (const profile of order) {
    stopIfCancelled();
    let answer;
    try { answer = askPlayer(videoId, profile); }
    catch (error) {
      if (error.kind === "cancelled" || error.kind === "rate_limited") throw error;
      problem = error;
      continue;
    }
    const status = at(answer, "playabilityStatus", "status") || "";
    if (status !== "OK") {
      const words = clean(at(answer, "playabilityStatus", "reason")) || status;
      logInfo(profile.client.clientName + " was refused: " + words);
      reason = reason || words;
      continue;
    }
    const player = readPlayer(answer, profile);
    if (player.live) throw failure("unavailable", "live streams cannot be played as songs");
    if (!player.formats.length && !player.playlist) {
      logInfo(profile.client.clientName + " got no audio address");
      reason = reason || "no audio address";
      continue;
    }
    const lifetime = player.expiresAt ? player.expiresAt - Date.now() - EXPIRY_MARGIN_MS : 20 * 60 * 1000;
    return lifetime > 0 ? players.set(videoId, player, lifetime) : player;
  }
  if (problem && !reason) throw problem;
  if (/unavailable|not available|removed|private|deleted/i.test(reason)) {
    throw failure("not_found", "the song is not available on " + SOURCE + ": " + reason);
  }
  throw failure("unavailable", SOURCE + " does not play this song: " + (reason || "no audio address"));
}

// AAC first: every player and tag editor reads it. Opus is used when the
// player accepts it and there is nothing else.
function chooseFormat(formats, quality, containers) {
  const usable = formats.filter(format => containers.indexOf(format.container) >= 0);
  const files = usable.filter(format => format.container === "m4a");
  const list = (files.length ? files : usable).sort((first, second) => second.bitrate - first.bitrate);
  return quality === "low" ? list[list.length - 1] : list[0];
}

function loadPlaylist(player, url) {
  const response = send(url, {headers: {"User-Agent": player.agent}});
  if (!response.ok) throw failure("network", "network error: " + SOURCE + " did not send the playlist");
  return response.text();
}

function playlistOf(player, quality) {
  const audio = readMasterPlaylist(loadPlaylist(player, player.playlist), player.playlist);
  if (!audio.length) throw failure("unavailable", SOURCE + " has no audio playlist for this song");
  // Group 233 is the small rendition and 234 the usual one.
  const order = audio.filter(item => item.preferred).concat(audio);
  const wanted = quality === "low" ? "233" : "234";
  const chosen = order.find(item => item.group === wanted) || order[0];
  return {url: chosen.url, small: chosen.group === "233", load: () => loadPlaylist(player, chosen.url)};
}

function qualityOf(value) { return clean(value).toLowerCase() === "low" ? "low" : "high"; }

function describe(bitrate) { return "AAC " + Math.round(bitrate / 1000) + " kbps"; }

function resolveStream(trackId, quality, options) {
  const id = requireSongId(trackId);
  const containers = at(options, "containers") || ["m4a"];
  const player = playerFor(id, at(options, "forceRefresh") === true);
  const song = at(options, "preparedContext", "song") || {};
  const shared = {
    headers: {"User-Agent": player.agent},
    duration_ms: positive(song.duration_ms) || player.durationMs,
    title: song.name || player.title, artist: song.artists || player.artist, album: song.album_name
  };
  if (player.expiresAt) shared.expires_at = player.expiresAt;
  const format = chooseFormat(player.formats, qualityOf(quality), containers);
  if (format) {
    return compact(Object.assign(shared, {
      url: format.url, protocol: "progressive", mime_type: format.mime, container: format.container,
      codec: format.container === "webm" ? "opus" : "aac", bitrate: format.bitrate, sample_rate: format.sampleRate,
      duration_ms: format.durationMs || shared.duration_ms, range_bytes: RANGE_BYTES,
      quality: format.container === "webm" ? "Opus " + Math.round(format.bitrate / 1000) + " kbps" : describe(format.bitrate)
    }));
  }
  if (!player.playlist || containers.indexOf("hls") < 0) return null;
  const playlist = playlistOf(player, qualityOf(quality));
  return compact(Object.assign(shared, {
    url: playlist.url, protocol: "hls", mime_type: "application/x-mpegURL", container: "m4a", codec: "aac",
    bitrate: playlist.small ? 48000 : 128000, quality: playlist.small ? "AAC 48 kbps" : "AAC 128 kbps"
  }));
}

function fetchAudio(id, quality, raw, renew) {
  const player = playerFor(id, renew);
  const format = chooseFormat(player.formats, quality, ["m4a"]);
  const headers = {"User-Agent": player.agent};
  let result;
  if (format) result = file.download(format.url, raw, {headers, chunked: RANGE_BYTES});
  else if (player.playlist) {
    const playlist = playlistOf(player, quality);
    const media = requireWholePlaylist(readMediaPlaylist(playlist.load(), playlist.url), SOURCE);
    result = file.downloadSegments((media.init ? [media.init] : []).concat(media.segments), raw, {headers, maxParallel: 4});
  } else throw failure("unavailable", SOURCE + " only offers this song in a format that cannot be saved");
  if (!result.success) throw transferFailure(result, SOURCE);
  return {format, player};
}

function songDetails(id, options) {
  const song = at(options, "preparedContext", "song");
  if (song && song.id === id && song.name) return song;
  try { return getTrack(id); }
  catch (error) {
    if (isCancelled()) throw error;
    return {};
  }
}

function download(trackId, quality, outputPath, progress, options) {
  try {
    const id = requireSongId(trackId), wanted = qualityOf(quality);
    const target = withExtension(outputPath, "m4a"), raw = withExtension(outputPath, "part");
    const song = songDetails(id, options);
    let source;
    try { source = fetchAudio(id, wanted, raw, false); }
    catch (error) {
      if (!error.refused) throw error;
      source = fetchAudio(id, wanted, raw, true);
    }
    const audio = finishAudioFile(raw, target);
    try { requireWholeSong(audio.durationMs, source.player.durationMs); }
    catch (error) { file.delete(target); throw error; }
    if (typeof progress === "function") progress(100);
    return compact({
      success: true, file_path: target, audio_codec: "aac",
      sample_rate: source.format && source.format.sampleRate || audio.sampleRate, duration_ms: audio.durationMs,
      title: song.name || source.player.title, artist: song.artists || source.player.artist, album: song.album_name,
      album_artist: song.album_artist, release_date: song.release_date, track_number: song.track_number,
      cover_url: song.cover_url, explicit: song.explicit,
      actual_extension: "m4a", output_extension: "m4a", actual_container: "m4a"
    });
  } catch (error) { return downloadFailure(error); }
}
