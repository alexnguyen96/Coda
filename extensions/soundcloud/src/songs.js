// Finds the recording of a song that comes from another catalogue. Anybody
// can upload here, so who uploaded it counts as much as the title.

const CLOSED = SOURCE + " only has a preview or a protected copy of this song";
const matches = memo(100);

// Every way to read an upload, or nothing when it cannot be the song.
function candidatesOf(wanted, track) {
  if (!isSong(track)) return [];
  const uploader = clean(at(track, "user", "username")), sheet = track.publisher_metadata || {};
  const credited = clean(sheet.artist), code = clean(sheet.isrc), label = clean(track.label_name);
  const verified = isVerified(track.user);
  // "Nova Lane/Ida Crest" is a fan of both and neither of them.
  const own = artistSimilarity(wanted.artists, uploader) > 0.9 && (verified || artistNames(uploader).length === 1
    || artistNames(wanted.artists).some(name => plain(name) === plain(uploader)));
  // A verified page may be the artist's label. Other pages that registered a
  // song in the artist's name mostly sell their own version of it.
  const official = own || Boolean(verified && label && credited && artistSimilarity(wanted.artists, credited) > 0.9);
  if (!official && code && sameIsrc(wanted.isrc, code) !== true) return [];
  let bonus = own ? 8 : official ? 5 : 0;
  if (verified) bonus += 3;
  bonus += Math.min(2, Math.log(1 + positive(track.playback_count)) / Math.LN10 / 3);
  // Uploads of other people often only say in their tags what they are.
  const tags = official ? "" : plain(clean(track.tag_list) + " " + clean(track.genre));
  const remarks = tags.match(/\b(cover|remix|nightcore|slowed|sped up|speed up|karaoke|instrumental|bootleg|mashup|live|acoustic|edit)\b/g) || [];
  const base = {
    album: sheet.album_title, duration_ms: positive(track.full_duration) || positive(track.duration), isrc: code,
    explicit: sheet.explicit === true ? true : undefined, bonus, remarks, stranger: !official, track
  };
  const artists = [credited, uploader].filter(Boolean);
  const readings = titleReadings(track.title, artists);
  if (official && clean(sheet.release_title)) readings.push({title: clean(sheet.release_title), artist: artists});
  return readings.map(reading => Object.assign({}, base, {title: reading.title, artists: reading.artist}));
}

function findSong(wanted) {
  if (!wanted.title || !wanted.artists) return {candidate: null, reason: "title and artist are needed"};
  const key = [plain(wanted.title), plain(wanted.artists), wanted.duration_ms, plain(wanted.album)].join("|");
  const known = matches.get(key);
  if (known) return known;
  let best = {candidate: null, total: 0, reason: "no results"}, closed = false;
  for (const text of searchTexts(wanted)) {
    stopIfCancelled();
    const uploads = [].concat.apply([], findRaw("track", text, 40).map(track => candidatesOf(wanted, track)));
    const isOpen = upload => openTranscodings(upload.track).length > 0;
    const found = bestMatch(wanted, uploads.filter(isOpen));
    closed = closed || Boolean(bestMatch(wanted, uploads.filter(upload => !isOpen(upload))).candidate);
    if (found.candidate && found.total > best.total) best = found;
    else if (!best.candidate) best.reason = found.reason;
    // An upload of the artist ends the search; anything else is compared
    // with what the shorter text finds.
    if (best.candidate && !best.candidate.stranger && best.score >= 80) break;
  }
  if (!best.candidate && closed) best.reason = CLOSED;
  return matches.set(key, best, 30 * 60 * 1000);
}

function matchedId(seed) {
  const found = findSong({
    title: clean(at(seed, "name")), artists: clean(at(seed, "artists")), album: clean(at(seed, "album_name")),
    isrc: clean(at(seed, "isrc")), duration_ms: positive(at(seed, "duration_ms"))
  }).candidate;
  return found ? String(found.track.id) : "";
}

function availableAs(track) {
  const song = songEntry(track);
  return {
    available: true, track_id: song.id, title: song.name, artist: song.artists, album: song.album_name,
    isrc: song.isrc, duration_ms: song.duration_ms
  };
}

function checkAvailability(isrc, name, artist, options) {
  const source = at(options, "track") || {};
  if (source.provider_id === PROVIDER && /^\d+$/.test(source.id || "")) {
    const track = rawTrack(source.id);
    if (openTranscodings(track).length) return availableAs(track);
    return {available: false, reason: CLOSED};
  }
  const found = findSong(wantedSong(isrc, name, artist, options));
  return found.candidate ? availableAs(found.candidate.track) : {available: false, reason: found.reason};
}
