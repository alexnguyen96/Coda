// Finds the recording of a song that comes from another catalogue.

const matches = memo(200);

function asCandidate(track) {
  return {
    title: track.name, artists: track.artists, album: track.album_name, duration_ms: track.duration_ms,
    explicit: track.explicit === true ? true : undefined,
    // The album recording is preferred over a music video of the same song.
    bonus: track.video ? -12 : 0,
    track
  };
}

function findSong(wanted) {
  if (!wanted.title || !wanted.artists) return {candidate: null, reason: "title and artist are needed"};
  const key = [plain(wanted.title), plain(wanted.artists), wanted.duration_ms, plain(wanted.album)].join("|");
  const known = matches.get(key);
  if (known) return known;
  let best = {candidate: null, score: 0, reason: "no results"};
  for (const text of searchTexts(wanted)) {
    stopIfCancelled();
    const found = bestMatch(wanted, searchShelf(text, "track", 20).map(asCandidate));
    if (found.candidate && found.score > best.score) best = found;
    else if (!best.candidate) best.reason = found.reason;
    if (best.score >= 85) break;
  }
  if (!best.candidate) {
    const found = bestMatch(wanted, searchVideos(searchTexts(wanted)[0], 20).map(asCandidate));
    if (found.candidate) best = found;
  }
  return matches.set(key, best, 30 * 60 * 1000);
}

function matchedId(seed) {
  const wanted = {
    title: clean(at(seed, "name")), artists: clean(at(seed, "artists")), album: clean(at(seed, "album_name")),
    duration_ms: positive(at(seed, "duration_ms"))
  };
  const found = findSong(wanted).candidate;
  return found ? found.track.id : "";
}

function checkAvailability(isrc, name, artist, options) {
  const source = at(options, "track") || {};
  const answer = track => ({
    available: true, track_id: track.id, title: track.name, artist: track.artists, album: track.album_name,
    duration_ms: track.duration_ms,
    prepared_context: {song: compact({
      id: track.id, name: track.name, artists: track.artists, album_name: track.album_name,
      duration_ms: track.duration_ms, cover_url: track.cover_url, release_date: track.release_date,
      track_number: track.track_number, explicit: track.explicit
    })}
  });
  if (source.provider_id === PROVIDER && isSongId(source.id)) return answer(source);
  const found = findSong(wantedSong(isrc, name, artist, options));
  return found.candidate ? answer(found.candidate.track) : {available: false, reason: found.reason};
}
