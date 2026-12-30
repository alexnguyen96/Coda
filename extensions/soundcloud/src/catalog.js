// Search and the pages of songs, sets and people.

const SEARCH_PATHS = {
  track: "/search/tracks",
  album: "/search/albums",
  artist: "/search/users",
  playlist: "/search/playlists_without_albums"
};
const SET_LIMIT = 2000;
// Lists of a person that are no sets of their own.
const USER_LISTS = {
  uploads: {path: "/tracks", title: "All tracks"},
  likes: {path: "/track_likes", title: "Liked tracks"}
};

function findRaw(kind, query, limit) {
  return (api(SEARCH_PATHS[kind], {q: query, limit}).collection || []).filter(item => item && item.id);
}

function boundedLimit(value, fallback) {
  const limit = positive(value);
  return limit ? Math.min(limit, 100) : fallback;
}

function searchTracks(query, limit) {
  const text = clean(query);
  const tracks = text ? findRaw("track", text, boundedLimit(limit, 20)).filter(isSong).map(songEntry) : [];
  return {tracks, total: tracks.length};
}

function customSearch(query, options) {
  const text = clean(query);
  if (!text) return [];
  const asked = clean(at(options, "filter")).toLowerCase().replace(/s$/, "");
  const kind = SEARCH_PATHS[asked] ? asked : "track";
  const found = findRaw(kind, text, boundedLimit(at(options, "limit"), 20));
  if (kind === "track") return found.filter(isSong).map(songEntry);
  return found.map(kind === "artist" ? userEntry : set => setEntry(set, kind)).filter(entry => entry.name);
}

function rawTrack(id) {
  const number = clean(String(id));
  if (!/^\d+$/.test(number)) throw failure("not_found", "not found: this is no " + SOURCE + " song");
  return api("/tracks/" + number, {});
}

function getTrack(id) { return songEntry(rawTrack(id)); }

// Long sets only name most of their songs, which are then asked for in groups.
function completeTracks(entries) {
  const known = new Map();
  const missing = [];
  for (const entry of entries) {
    if (isSong(entry) && entry.user) known.set(entry.id, entry);
    else if (entry && entry.id) missing.push(entry.id);
  }
  for (const group of chunksOf(missing.slice(0, SET_LIMIT), 50)) {
    stopIfCancelled();
    const found = api("/tracks", {ids: group.join(",")});
    for (const entry of Array.isArray(found) ? found : found.collection || []) known.set(entry.id, entry);
  }
  return entries.map(entry => entry && known.get(entry.id)).filter(isSong);
}

function userList(kind, userId) {
  const list = USER_LISTS[kind], user = api("/users/" + userId, {});
  const entries = pagedList("/users/" + userId + list.path, {}, SET_LIMIT).map(item => item && (item.track || item));
  const tracks = completeTracks(entries.filter(item => item && item.kind !== "playlist")).map(songEntry);
  const cover = pictureUrl(user.avatar_url);
  return compactList({
    id: kind + "~" + userId, name: list.title, artists: clean(user.username), artist_id: String(user.id),
    cover_url: cover || at(tracks[0], "cover_url"), total_tracks: tracks.length, album_type: "playlist",
    provider_id: PROVIDER, tracks
  });
}

function compactList(list) {
  if (!list.tracks.length) throw failure("not_found", "not found: this " + SOURCE + " list is empty or private");
  return list;
}

function openSet(id, kind) {
  const user = /^(uploads|likes)~(\d+)$/.exec(clean(id));
  if (user) return userList(user[1], user[2]);
  const setId = decodeId(id);
  if (!/^(\d+|soundcloud:system-playlists:[\w:-]+)$/.test(setId)) throw failure("not_found", "not found: this is no " + SOURCE + " list");
  const set = api((/^\d+$/.test(setId) ? "/playlists/" : "/system-playlists/") + setId, {});
  return setPage(set, kind);
}

function setPage(set, kind) {
  const actual = set.is_album || SET_KINDS[set.set_type] ? "album" : "playlist";
  const entry = setEntry(set, kind || actual);
  if (actual === "playlist") entry.album_type = "playlist";
  const songs = completeTracks(set.tracks || []);
  const tracks = songs.map((track, index) => {
    const song = songEntry(track);
    // A playlist collects songs of other albums; an album numbers its own.
    if (actual === "album") {
      Object.assign(song, {
        album_name: entry.name, album_id: entry.id, album_artist: entry.artists, album_type: entry.album_type,
        track_number: index + 1, total_tracks: entry.total_tracks || songs.length,
        release_date: song.release_date || entry.release_date
      });
    }
    return song;
  });
  return compactList(Object.assign(entry, {total_tracks: tracks.length, tracks}));
}

function getAlbum(id) { return openSet(id, "album"); }
function getPlaylist(id) { return openSet(id, "playlist"); }

// A part of a person's page; a missing part does not spoil the rest.
function optionalPart(load) {
  try { return load(); }
  catch (error) {
    if (isCancelled() || error.kind === "rate_limited") throw error;
    logInfo("a part of the page is not available: " + error.message);
    return [];
  }
}

function getArtist(id) {
  const userId = clean(id);
  if (!/^\d+$/.test(userId)) throw failure("not_found", "not found: this is no " + SOURCE + " artist");
  const user = api("/users/" + userId, {});
  const path = "/users/" + userId;
  const releases = optionalPart(() => pagedList(path + "/albums", {}, 200)).map(set => setEntry(set, "album"));
  const playlists = optionalPart(() => pagedList(path + "/playlists_without_albums", {}, 100))
    .map(set => Object.assign(setEntry(set, "playlist"), {album_type: "compilation"}));
  const top = optionalPart(() => api(path + "/toptracks", {limit: 20}).collection || []).filter(isSong).map(songEntry);
  const cover = pictureUrl(user.avatar_url);
  const lists = [["uploads", user.track_count], ["likes", user.likes_count]].filter(item => positive(item[1]) > 0)
    .map(item => ({
      id: item[0] + "~" + userId, name: USER_LISTS[item[0]].title, artists: clean(user.username), artist_id: userId,
      cover_url: cover, total_tracks: positive(item[1]), album_type: "compilation", provider_id: PROVIDER
    }));
  const banner = clean(at(user, "visuals", "visuals", 0, "visual_url"));
  return {
    id: userId, name: clean(user.username), image_url: cover, header_image: banner || cover,
    listeners: positive(user.followers_count), provider_id: PROVIDER,
    albums: uniqueBy(releases.concat(playlists, lists), entry => entry.id), top_tracks: top
  };
}

function getRelatedTracks(seeds, options) {
  const limit = Math.min(positive(at(options, "limit")) || 25, 50);
  const lists = [];
  for (const seed of (Array.isArray(seeds) ? seeds : [seeds]).slice(0, 3)) {
    const id = seed && seed.provider_id === PROVIDER && /^\d+$/.test(seed.id || "") ? seed.id : matchedId(seed);
    if (!id) continue;
    lists.push((api("/tracks/" + id + "/related", {limit: 50}).collection || [])
      .filter(track => isSong(track) && openTranscodings(track).length));
  }
  const mixed = [];
  for (let index = 0; lists.some(list => index < list.length); index++) {
    for (const list of lists) if (index < list.length) mixed.push(list[index]);
  }
  return uniqueBy(mixed, track => track.id).slice(0, limit).map(songEntry);
}

// Codes and credits that shortened lists leave out.
function enrichTrack(track) {
  const input = track || {};
  if (!/^\d+$/.test(input.id || "") || (input.isrc && input.release_date && input.duration_ms)) return input;
  const full = getTrack(input.id), result = Object.assign({}, input);
  for (const key of Object.keys(full)) if (!result[key]) result[key] = full[key];
  return result;
}
