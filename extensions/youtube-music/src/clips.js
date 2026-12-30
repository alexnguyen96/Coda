// Finds the official music video of a song. Its picture and its sound have
// addresses of their own: the app only shows the picture, and lines it up
// with the song by the sound.

const VIDEO_PARAMS = "EgWKAQIQAWoKEAkQChAFEAMQBA%3D%3D";
const OFFICIAL_VIDEO = "MUSIC_VIDEO_TYPE_OMV";
const DEFAULT_HEIGHT = 720;
const MAX_CLIPS = 3;

const clips = memo(100);

// Videos with only the words or a moving cover come after filmed ones.
function isPlainClip(title) { return /\b(lyrics?|visuali[sz]er|audio)\b/.test(plain(title)); }

// Videos about the song or its video.
function isAboutClip(title) { return /\b(behind the scenes|making of|teaser|trailer|interview|commentary)\b/.test(plain(title)); }

function clipScore(wanted, track) {
  const length = track.duration_ms || 0;
  if (isAboutClip(track.name) && !isAboutClip(wanted.title)) return 0;
  // A video may have scenes of its own, but it is no short cut and no film.
  if (wanted.duration_ms && length && (length < wanted.duration_ms * 0.5 || length > wanted.duration_ms * 2 + 240000)) return 0;
  const scores = titleReadings(track.name, track.artists).map(reading => {
    const result = compareSongs(wanted, {
      title: reading.title, artists: reading.artist, remarks: reading.fromTitle ? [] : undefined
    });
    return result.accepted ? result.score : 0;
  });
  const best = Math.max.apply(null, scores);
  return best && isPlainClip(track.name) ? best - 20 : best;
}

function findClips(track) {
  const wanted = {
    title: clean(at(track, "name")), artists: clean(at(track, "artists")), album: clean(at(track, "album_name")),
    duration_ms: positive(at(track, "duration_ms"))
  };
  if (!wanted.title || !wanted.artists) return [];
  const key = [plain(wanted.title), plain(wanted.artists), wanted.duration_ms].join("|");
  const known = clips.get(key);
  if (known) return known;
  let found = [];
  for (const query of searchTexts(wanted)) {
    stopIfCancelled();
    found = songRows(postMusic("search", {query, params: VIDEO_PARAMS})).filter(row => row.kind === OFFICIAL_VIDEO)
      .map(row => ({id: row.id, title: row.name, artist: row.artists, score: clipScore(wanted, row)}))
      .filter(clip => clip.score > 0);
    if (found.length) break;
  }
  found = uniqueBy(found, clip => clip.id).sort((first, second) => second.score - first.score);
  return clips.set(key, found, 60 * 60 * 1000);
}

// The sharpest picture up to `height` lines, or the smallest there is.
function choosePicture(pictures, height) {
  const sorted = pictures.slice().sort((first, second) => second.height - first.height || second.bitrate - first.bitrate);
  return sorted.find(picture => picture.height <= height) || sorted[sorted.length - 1];
}

function clipAddress(clip, height, renew) {
  const player = playerFor(clip.id, renew);
  let picture = choosePicture(player.pictures, height), protocol = "progressive";
  if (!picture && player.playlist) {
    picture = choosePicture(readVideoPlaylists(loadPlaylist(player, player.playlist), player.playlist), height);
    protocol = "hls";
  }
  if (!picture) return null;
  const sound = resolveStream(clip.id, "low", {containers: ["m4a", "webm", "hls"]});
  if (!sound) return null;
  return compact({
    id: clip.id, title: clip.title || player.title, artist: clip.artist || player.artist,
    url: picture.url, protocol, headers: {"User-Agent": player.agent},
    mime_type: protocol === "hls" ? "application/x-mpegURL" : picture.mime,
    width: picture.width, height: picture.height, duration_ms: picture.durationMs || player.durationMs,
    range_bytes: protocol === "hls" ? 0 : RANGE_BYTES, expires_at: player.expiresAt, sound
  });
}

function getMusicVideo(track, options) {
  const id = clean(at(options, "id")), skip = at(options, "skip") || [];
  const height = positive(at(options, "max_height")) || DEFAULT_HEIGHT;
  const list = id ? [{id: requireSongId(id)}] : findClips(track).filter(clip => skip.indexOf(clip.id) < 0).slice(0, MAX_CLIPS);
  let problem = null;
  for (const clip of list) {
    stopIfCancelled();
    try {
      const found = clipAddress(clip, height, at(options, "force_refresh") === true);
      if (found) return found;
    } catch (error) {
      if (isCancelled() || error.kind === "rate_limited") throw error;
      if (error.kind !== "not_found") problem = error;
    }
  }
  if (problem) throw problem;
  return null;
}
