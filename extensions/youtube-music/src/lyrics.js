// Lyrics of the matching song, with line times when the service has them.

const LYRICS_CLIENT = {
  clientName: "ANDROID_MUSIC", clientVersion: "7.21.50", number: "21",
  agent: "com.google.android.apps.youtube.music/7.21.50 (Linux; U; Android 14) gzip"
};

function lyricsPage(videoId) {
  const answer = postMusic("next", {videoId, isAudioOnly: true});
  return collect(answer, "tabRenderer").map(tab => pageOf(tab.endpoint)).filter(page => page && /^MPLY/.test(page.id))
    .map(page => page.id)[0] || "";
}

function timedLines(answer) {
  return (at(collect(answer, "lyricsData")[0], "timedLyricsData") || []).map(line => ({
    words: clean(line.lyricLine),
    startTimeMs: Number(at(line, "cueRange", "startTimeMilliseconds")) || 0,
    endTimeMs: Number(at(line, "cueRange", "endTimeMilliseconds")) || 0
  })).filter(line => line.words);
}

function sourceName(text) { return clean(text).replace(/^source:\s*/i, ""); }

function fetchLyrics(track, artist, album, duration) {
  const found = findSong({
    title: clean(track), artists: clean(artist), album: clean(album), duration_ms: positive(Number(duration) * 1000)
  }).candidate;
  const page = found ? lyricsPage(found.track.id) : "";
  if (!page) throw failure("not_found", "no lyrics found on " + SOURCE);
  try {
    const timed = postMusic("browse", {browseId: page}, LYRICS_CLIENT);
    const lines = timedLines(timed);
    if (lines.length > 1 && lines.some(line => line.startTimeMs > 0)) {
      return {
        syncType: "LINE_SYNCED", lines, plainLyrics: lines.map(line => line.words).join("\n"),
        provider: sourceName(at(collect(timed, "lyricsData")[0], "sourceMessage")) || SOURCE
      };
    }
  } catch (error) {
    if (isCancelled()) throw error;
    logInfo("timed lyrics are not available: " + error.message);
  }
  const shelf = collect(browse(page), "musicDescriptionShelfRenderer")[0] || {};
  const words = runsOf(shelf.description).map(run => run.text || "").join("").replace(/\r/g, "").trim();
  if (!words) throw failure("not_found", "no lyrics found on " + SOURCE);
  return {syncType: "UNSYNCED", lines: [], plainLyrics: words, provider: sourceName(runText(shelf.footer)) || SOURCE};
}
