// Search and the pages of albums, playlists and artists.

const SEARCH_PARAMS = {
  track: "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D",
  album: "EgWKAQIYAWoKEAkQBRAKEAMQBA%3D%3D",
  artist: "EgWKAQIgAWoKEAkQBRAKEAMQBA%3D%3D",
  playlist: "EgeKAQQoAEABagoQCRAFEAoQAxAE"
};
const TOP_SONGS = 50;
const PLAYLIST_LIMIT = 5000;
const PLAYLIST_TIME_MS = 22000;

// The songs of one album are looked up in it one after the other.
const albums = memo(8);

function searchShelf(query, kind, limit) {
  const first = postMusic("search", {query, params: SEARCH_PARAMS[kind]});
  const entries = [];
  let page = collect(first, "musicShelfRenderer")[0];
  while (page) {
    for (const row of collect(page, "musicResponsiveListItemRenderer")) {
      const entry = listEntry(row);
      if (entry && entry.item_type === kind) entries.push(entry);
    }
    const token = entries.length < limit && entries.length ? continuationOf(page.continuations) : "";
    page = token ? at(postMusic("search", {continuation: token}), "continuationContents", "musicShelfContinuation") : null;
  }
  return uniqueBy(entries, entry => entry.id).slice(0, limit);
}

// The unfiltered search also knows songs that exist as a video only.
function searchVideos(query, limit) {
  const answer = postMusic("search", {query});
  const entries = [];
  for (const card of collect(answer, "musicCardShelfRenderer")) {
    const watch = runsOf(card.title).map(run => videoOf(run.navigationEndpoint)).find(Boolean);
    if (!watch) continue;
    const groups = groupsOf(card.subtitle);
    entries.push(makeTrack({
      id: watch.id, name: runText(card.title), artist: artistsFrom(groups), album: albumFrom(groups),
      durationMs: groups.map(group => clockMs(group.map(run => run.text).join(""))).find(Boolean) || 0,
      cover: pictureOf(card.thumbnail)
    }));
  }
  return uniqueBy(entries.concat(songRows(answer)), entry => entry.id).slice(0, limit);
}

function findTracks(query, limit) {
  const songs = searchShelf(query, "track", limit);
  return songs.length ? songs : searchVideos(query, limit);
}

function boundedLimit(value, fallback) {
  const limit = positive(value);
  return limit ? Math.min(limit, 100) : fallback;
}

function searchTracks(query, limit) {
  const text = clean(query);
  const tracks = text ? findTracks(text, boundedLimit(limit, 20)).map(publicTrack) : [];
  return {tracks, total: tracks.length};
}

function customSearch(query, options) {
  const text = clean(query);
  if (!text) return [];
  const filter = clean(at(options, "filter")).toLowerCase().replace(/s$/, "") || "track";
  const limit = boundedLimit(at(options, "limit"), 20);
  if (filter === "track" || filter === "song" || !SEARCH_PARAMS[filter]) return findTracks(text, limit).map(publicTrack);
  return searchShelf(text, filter, limit);
}

function getTrack(id) {
  const videoId = requireSongId(id);
  const entries = collect(postMusic("next", {videoId, isAudioOnly: true}), "playlistPanelVideoRenderer");
  const track = entries.map(queueTrack).find(entry => entry && entry.id === videoId);
  if (!track) throw failure("not_found", "not found: " + SOURCE + " does not have this song");
  return track;
}

function pageHeader(page) {
  return collect(page, "musicResponsiveHeaderRenderer")[0] || collect(page, "musicDetailHeaderRenderer")[0] || {};
}

function descriptionOf(header) {
  return runsOf(at(header, "description", "musicDescriptionShelfRenderer", "description") || at(header, "description"))
    .map(run => run.text || "").join("").trim();
}

function songCount(header) {
  const match = /([\d,.]+) (?:songs?|tracks?)/i.exec(runText(at(header, "secondSubtitle")));
  return match ? positive(match[1].replace(/[,.]/g, "")) : 0;
}

// Album pages name the videos of songs that have one. The album's list holds
// the album recordings in the same order.
function albumRecordings(page, rows) {
  const link = clean(at(page, "microformat", "microformatDataRenderer", "urlCanonical"));
  const list = (/[?&]list=(OLAK5uy_[\w-]+)/.exec(link) || [])[1];
  if (!list || !rows.some(row => row.video)) return rows;
  let audio;
  try { audio = songRows(collect(browse("VL" + list), "musicPlaylistShelfRenderer")); }
  catch (error) {
    if (isCancelled()) throw error;
    logInfo("album recordings are not available: " + error.message);
    return rows;
  }
  return rows.map((row, index) => {
    const same = track => track && !track.video && similarity(track.name, row.name) > 0.9
      && Math.abs((track.duration_ms || 0) - (row.duration_ms || 0)) <= LENGTH_TOLERANCE_MS;
    const recording = same(audio[index]) ? audio[index] : audio.find(same);
    return recording ? Object.assign(row, {id: recording.id, external_urls: recording.external_urls, video: false}) : row;
  });
}

function getAlbum(id) {
  let albumId = clean(id);
  if (/^(VL)?OLAK5uy_/.test(albumId)) albumId = albumOfList(albumId.replace(/^VL/, ""));
  return albums.get(albumId) || albums.set(albumId, loadAlbum(albumId), 10 * 60 * 1000);
}

function loadAlbum(albumId) {
  const page = browse(albumId);
  const header = pageHeader(page);
  const shelf = collect(page, "musicShelfRenderer")[0];
  const name = runText(header.title);
  if (!shelf || !name) throw failure("not_found", "not found: " + SOURCE + " does not have this album");
  const artist = artistsFrom([runsOf(header.straplineTextOne)].concat(groupsOf(header.subtitle)));
  const texts = groupsOf(header.subtitle).map(group => clean(group.map(run => run.text).join("")));
  const year = texts.find(text => /^\d{4}$/.test(text)) || "";
  const cover = pictureOf(header.thumbnail, 1200);
  const rows = albumRecordings(page, songRows(shelf));
  const total = Math.max(songCount(header), rows.length);
  const tracks = uniqueBy(rows, row => row.id).map((row, index) => publicTrack(Object.assign(row, {
    artists: row.artists || artist.names,
    artist_id: row.artist_id || artist.id,
    artist_url: row.artist_url || artistUrl(artist.id),
    album_name: name,
    album_id: albumId,
    album_url: albumUrl(albumId),
    album_artist: artist.names,
    cover_url: cover,
    release_date: year,
    track_number: row.position || index + 1,
    total_tracks: total
  })));
  return {
    id: albumId, name, artists: artist.names, artist_id: artist.id, cover_url: cover, release_date: year,
    total_tracks: total, album_type: texts.map(text => RELEASE_KIND[text.toLowerCase()]).find(Boolean) || "album",
    description: descriptionOf(header), provider_id: PROVIDER, tracks
  };
}

// The album page of an album's own list, found through one of its songs.
function albumOfList(list) {
  for (const row of songRows(browse("VL" + list)).slice(0, 3)) {
    const album = row.album_id || getTrack(row.id).album_id;
    if (album) return album;
  }
  throw failure("not_found", "not found: " + SOURCE + " does not have this album");
}

function queuePlaylist(list) {
  const answer = postMusic("next", {playlistId: list, isAudioOnly: true});
  return {
    name: clean(at(collect(answer, "playlistPanelRenderer")[0], "title")),
    tracks: collect(answer, "playlistPanelVideoRenderer").map(queueTrack).filter(Boolean)
  };
}

function getPlaylist(id) {
  const list = clean(id).replace(/^VL/, "");
  // Mixes made for one song or artist have no page, only a queue.
  const mix = /^RD(?!CLAK|TMAK)/.test(list);
  const page = mix ? null : browse("VL" + list);
  const header = pageHeader(page);
  let tracks = [];
  if (page) {
    const until = Date.now() + PLAYLIST_TIME_MS;
    let part = collect(page, "musicPlaylistShelfRenderer")[0] || collect(page, "musicShelfRenderer")[0];
    while (part) {
      tracks = tracks.concat(songRows(part));
      const token = tracks.length < PLAYLIST_LIMIT && Date.now() < until ? continuationOf(part) : "";
      if (!token) break;
      stopIfCancelled();
      const next = browseMore(token);
      part = next.onResponseReceivedActions || at(next, "continuationContents");
    }
  }
  let name = runText(header.title);
  if (!tracks.length) {
    // Some lists come back without rows although their queue is complete.
    const queue = queuePlaylist(list);
    tracks = queue.tracks;
    name = name || queue.name;
  }
  if (!tracks.length) throw failure("not_found", "not found: " + SOURCE + " does not have this playlist or it is private");
  tracks = tracks.map(publicTrack);
  const owner = clean(at(header, "facepile", "avatarStackViewModel", "text", "content")) || runText(header.straplineTextOne);
  const cover = pictureOf(header.thumbnail) || tracks[0].cover_url || "";
  return {
    id: "VL" + list, name: name || "Playlist", artists: owner || SOURCE, cover_url: cover,
    total_tracks: tracks.length, album_type: "playlist", description: descriptionOf(header),
    provider_id: PROVIDER, tracks
  };
}

function countOf(text) {
  const match = /([\d.,]+)\s*([KMB])?/.exec(text || "");
  if (!match) return 0;
  const factor = {K: 1e3, M: 1e6, B: 1e9}[match[2]] || 1;
  return Math.round(parseFloat(match[1].replace(/,/g, "")) * factor) || 0;
}

function shelfHeader(shelf) {
  return at(shelf, "header", "musicCarouselShelfBasicHeaderRenderer") || at(shelf, "header", "gridHeaderRenderer") || {};
}

function moreOf(shelf) {
  return pageOf(at(shelfHeader(shelf), "moreContentButton", "buttonRenderer", "navigationEndpoint"));
}

function tilesOf(node) { return collect(node, "musicTwoRowItemRenderer").map(tileEntry).filter(Boolean); }

// The page only shows five songs, without their length. The list behind them
// has both.
function topSongs(page) {
  const shelf = collect(page, "musicShelfRenderer")[0];
  if (!shelf) return [];
  const list = pageOf(shelf.bottomEndpoint) || pageOf(runsOf(shelf.title).map(run => run.navigationEndpoint).find(Boolean));
  if (list) {
    try {
      const songs = songRows(collect(browse(list.id, list.params), "musicPlaylistShelfRenderer"));
      if (songs.length) return songs.slice(0, TOP_SONGS);
    } catch (error) {
      if (isCancelled()) throw error;
      logInfo("the list of top songs is not available: " + error.message);
    }
  }
  return songRows(shelf);
}

function getArtist(id) {
  const artistId = clean(id);
  const page = browse(artistId);
  const header = at(page, "header", "musicImmersiveHeaderRenderer") || at(page, "header", "musicVisualHeaderRenderer")
    || at(page, "header", "musicHeaderRenderer") || pageHeader(page);
  const name = runText(header.title);
  if (!name) throw failure("not_found", "not found: " + SOURCE + " does not have this artist");
  const releaseList = [];
  for (const shelf of collect(page, "musicCarouselShelfRenderer")) {
    const more = moreOf(shelf);
    const releases = tilesOf(shelf).filter(entry => entry.item_type === "album");
    if (!releases.length || /^(featured on|fans)/i.test(runText(shelfHeader(shelf).title))) continue;
    const singles = /single|ep/i.test(runText(shelfHeader(shelf).title));
    let list = releases;
    if (more && /DISCOGRAPHY/.test(more.kind) && releases.length >= 10) {
      stopIfCancelled();
      try {
        const all = tilesOf(browse(more.id, more.params)).filter(entry => entry.item_type === "album");
        if (all.length >= releases.length) list = all;
      } catch (error) {
        if (isCancelled()) throw error;
        logInfo("the full list of releases is not available: " + error.message);
      }
    }
    // The short list names a release "2024", the full one "Single • 2024".
    for (const entry of list) {
      if (singles && entry.album_type === "album") entry.album_type = "single";
      releaseList.push(Object.assign(entry, {artists: entry.artists || name, artist_id: artistId}));
    }
  }
  const image = pictureOf(at(header, "foregroundThumbnail") || at(header, "thumbnail"), 1200);
  return {
    id: artistId, name, image_url: image, header_image: image,
    listeners: countOf(runText(header.monthlyListenerCount)),
    provider_id: PROVIDER,
    albums: uniqueBy(releaseList, entry => entry.id),
    top_tracks: topSongs(page).map(track => publicTrack(Object.assign(track, {artists: track.artists || name})))
  };
}

function getRelatedTracks(seeds, options) {
  const limit = Math.min(positive(at(options, "limit")) || 25, 50);
  const lists = [];
  for (const seed of (Array.isArray(seeds) ? seeds : [seeds]).slice(0, 3)) {
    const id = seed && seed.provider_id === PROVIDER && isSongId(seed.id) ? seed.id : matchedId(seed);
    if (!id) continue;
    const answer = postMusic("next", {videoId: id, playlistId: "RDAMVM" + id, isAudioOnly: true});
    lists.push(collect(answer, "playlistPanelVideoRenderer").map(queueTrack).filter(track => track && track.id !== id));
  }
  // One song of every seed's list in turn, so that no seed fills the answer.
  const mixed = [];
  for (let index = 0; lists.some(list => index < list.length); index++) {
    for (const list of lists) if (index < list.length) mixed.push(list[index]);
  }
  return uniqueBy(mixed, track => track.id).slice(0, limit);
}

// Album, position and year of a song that was found on its own.
function enrichTrack(track) {
  const input = track || {};
  const id = clean(input.id);
  if (!isSongId(id)) return input;
  const result = Object.assign({}, input);
  const fill = source => {
    for (const key of Object.keys(source)) if (!result[key]) result[key] = source[key];
  };
  if (!result.album_id || !result.duration_ms || !result.artists) fill(getTrack(id));
  if (result.album_id && (!result.track_number || !result.release_date)) {
    try {
      const album = getAlbum(result.album_id);
      const entry = album.tracks.find(item => item.id === id)
        || album.tracks.find(item => similarity(item.name, result.name) > 0.95
          && Math.abs((item.duration_ms || 0) - (result.duration_ms || 0)) <= LENGTH_TOLERANCE_MS);
      if (entry) fill(entry);
      fill({release_date: album.release_date, album_artist: album.artists, album_type: album.album_type});
    } catch (error) {
      if (isCancelled()) throw error;
      logInfo("album details are not available: " + error.message);
    }
  }
  return result;
}
