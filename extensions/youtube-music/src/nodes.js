// Reads the page parts the service answers with.

const SONG_VIDEO = "MUSIC_VIDEO_TYPE_ATV";

// Every object stored under `name`, in page order.
function collect(value, name, found) {
  found = found || [];
  if (Array.isArray(value)) {
    for (const item of value) if (item && typeof item === "object") collect(item, name, found);
  } else if (value && typeof value === "object") {
    for (const key of Object.keys(value)) {
      if (key === name) found.push(value[key]);
      else if (value[key] && typeof value[key] === "object") collect(value[key], name, found);
    }
  }
  return found;
}

function runsOf(node) { return at(node, "runs") || []; }

function runText(node) { return clean(runsOf(node).map(run => run.text || "").join("")); }

function pageOf(endpoint) {
  const browse = at(endpoint, "browseEndpoint");
  if (!browse || !browse.browseId) return null;
  return {
    id: browse.browseId,
    params: browse.params || "",
    kind: at(browse, "browseEndpointContextSupportedConfigs", "browseEndpointContextMusicConfig", "pageType") || ""
  };
}

function videoOf(endpoint) {
  const watch = at(endpoint, "watchEndpoint");
  if (!watch || !watch.videoId) return null;
  return {id: watch.videoId, kind: at(watch, "watchEndpointMusicSupportedConfigs", "watchEndpointMusicConfig", "musicVideoType") || ""};
}

// The largest picture; square covers are asked for in a usable size.
function pictureOf(node, size) {
  const list = at(node, "musicThumbnailRenderer", "thumbnail", "thumbnails")
    || at(node, "croppedSquareThumbnailRenderer", "thumbnail", "thumbnails") || at(node, "thumbnails") || [];
  const largest = list.reduce((best, item) => !best || (item.width || 0) > (best.width || 0) ? item : best, null);
  if (!largest || !largest.url) return "";
  const url = largest.url.startsWith("//") ? "https:" + largest.url : largest.url;
  if (!/^https:\/\/[^/]*(googleusercontent|ggpht)\.com\//.test(url)) return url.split("?sqp=")[0];
  const wanted = size || 544;
  return url.replace(/=w(\d+)-h(\d+)/, (whole, width, height) =>
    width === height ? "=w" + wanted + "-h" + wanted : whole).replace(/=s\d+(?=-|$)/, "=s" + wanted);
}

function isExplicit(node) {
  return (at(node, "badges") || at(node, "subtitleBadges") || at(node, "subtitleBadge") || [])
    .some(badge => /EXPLICIT/.test(at(badge, "musicInlineBadgeRenderer", "icon", "iconType") || ""));
}

// Splits "A, B & C • Album • 3:05" at the dots into groups of runs.
function groupsOf(node) {
  const groups = [[]];
  for (const run of runsOf(node)) {
    if (clean(run.text) === "\u2022") groups.push([]);
    else groups[groups.length - 1].push(run);
  }
  return groups.filter(group => group.length);
}

const NOT_AN_ARTIST = /^([\d.,]+[KMB]?|No) (plays?|views?|subscribers?|monthly (audience|listeners)|likes?|songs?|tracks?)$|^\d+ (hours?|min(ute)?s?|days?|weeks?|months?|years?)\b/i;

function artistsFrom(groups) {
  const linked = [], ids = [];
  for (const group of groups) {
    const page = group.map(run => pageOf(run.navigationEndpoint));
    if (!page.some(item => item && /ARTIST|USER_CHANNEL/.test(item.kind))) continue;
    group.forEach((run, index) => {
      const name = clean(run.text);
      // Guests without a page of their own stand between linked names.
      if (!name || /^(,|&|and|x|\+|\/)$/i.test(name)) return;
      name.split(/^(?:,|&)\s+|\s+(?:,|&)$/).map(clean).filter(Boolean).forEach(part => linked.push(part));
      if (page[index]) ids.push(page[index].id);
    });
    return {names: linked.join(", "), id: ids[0] || ""};
  }
  const skip = /^(song|video|album|single|ep|artist|playlist|podcast|episode|profile|audiobook|chart)$/i;
  for (const group of groups) {
    const text = clean(group.map(run => run.text).join(""));
    if (!text || skip.test(text) || clockMs(text) || /^\d{4}$/.test(text) || NOT_AN_ARTIST.test(text)) continue;
    if (group.some(run => /ALBUM|AUDIOBOOK/.test(at(pageOf(run.navigationEndpoint), "kind") || ""))) continue;
    return {names: text.replace(/\s+&\s+/g, ", "), id: ""};
  }
  return {names: "", id: ""};
}

function albumFrom(groups) {
  for (const group of groups) {
    for (const run of group) {
      const page = pageOf(run.navigationEndpoint);
      if (page && /ALBUM/.test(page.kind)) return {name: clean(run.text), id: page.id};
    }
  }
  return null;
}

function isSongId(value) { return /^[\w-]{11}$/.test(value || ""); }

function requireSongId(value) {
  const id = clean(value);
  if (!isSongId(id)) throw failure("not_found", "not found: this is no " + SOURCE + " song");
  return id;
}

function watchUrl(id) { return SITE + "/watch?v=" + id; }
function artistUrl(id) { return id ? SITE + "/channel/" + id : ""; }
function albumUrl(id) { return id ? SITE + "/browse/" + id : ""; }

function makeTrack(fields) {
  const artist = fields.artist || {names: "", id: ""}, album = fields.album || {};
  return Object.assign(compact({
    id: fields.id,
    name: fields.name,
    artists: artist.names,
    artist_id: artist.id,
    artist_url: artistUrl(artist.id),
    album_name: album.name,
    album_id: album.id,
    album_url: albumUrl(album.id),
    duration_ms: fields.durationMs,
    cover_url: fields.cover,
    release_date: fields.date,
    explicit: fields.explicit,
    external_urls: watchUrl(fields.id)
  }), {item_type: "track", provider_id: PROVIDER});
}

// A song in a list; null for rows that are something else or not playable.
function songRow(row) {
  const columns = (row.flexColumns || []).map(column => at(column, "musicResponsiveListItemFlexColumnRenderer", "text"));
  const fixed = (row.fixedColumns || []).map(column => at(column, "musicResponsiveListItemFixedColumnRenderer", "text"));
  const title = columns[0];
  const watch = runsOf(title).map(run => videoOf(run.navigationEndpoint)).find(Boolean) || videoOf(row.navigationEndpoint);
  const id = clean(at(row, "playlistItemData", "videoId")) || at(watch, "id") || "";
  const name = runText(title);
  if (!id || !name || pageOf(row.navigationEndpoint)) return null;
  const groups = [].concat.apply([], columns.slice(1).map(groupsOf));
  if (groups.length && /^(episode|podcast)$/i.test(clean(groups[0].map(run => run.text).join("")))) return null;
  const texts = groups.map(group => clean(group.map(run => run.text).join(""))).concat(fixed.map(runText));
  const album = albumFrom(groups) || albumFromMenu(row);
  const track = makeTrack({
    id, name,
    artist: artistsFrom(groups),
    album: album,
    durationMs: texts.map(clockMs).find(Boolean) || 0,
    cover: pictureOf(row.thumbnail),
    explicit: isExplicit(row)
  });
  // Only for choosing between a song and its video and for numbering albums;
  // publicTrack drops them.
  track.kind = watch && watch.kind || "";
  track.video = Boolean(track.kind && track.kind !== SONG_VIDEO);
  track.position = positive(runText(row.index));
  return track;
}

function albumFromMenu(row) {
  for (const item of at(row, "menu", "menuRenderer", "items") || []) {
    const page = pageOf(at(item, "menuNavigationItemRenderer", "navigationEndpoint"));
    if (page && /ALBUM/.test(page.kind)) return {name: "", id: page.id};
  }
  return null;
}

function songRows(node) {
  return collect(node, "musicResponsiveListItemRenderer").map(songRow).filter(Boolean);
}

const RELEASE_KIND = {album: "album", single: "single", ep: "ep"};

// An album, artist or playlist as a list entry.
function pageEntry(kind, id, title, subtitle, picture, explicit) {
  const groups = groupsOf(subtitle);
  const texts = groups.map(group => clean(group.map(run => run.text).join("")));
  const base = {id, name: runText(title), cover_url: picture, images: picture, item_type: kind, provider_id: PROVIDER};
  if (kind === "artist") return Object.assign(base, {artists: "", description: texts.filter(text => !/^artist$/i.test(text)).join(" \u2022 ")});
  const year = texts.find(text => /^\d{4}$/.test(text)) || "";
  if (kind === "album") {
    const release = texts.map(text => RELEASE_KIND[text.toLowerCase()]).find(Boolean) || "album";
    const artist = artistsFrom(groups);
    return Object.assign(base, compact({
      artists: artist.names, artist_id: artist.id, release_date: year, album_type: release,
      explicit, external_urls: albumUrl(id)
    }), {artists: artist.names});
  }
  const author = texts.filter(text => !/^(playlist|chart)$/i.test(text) && !NOT_AN_ARTIST.test(text));
  return Object.assign(base, {
    artists: author[0] || "",
    description: texts.filter(text => !/^(playlist|chart)$/i.test(text)).join(" \u2022 "),
    external_urls: SITE + "/playlist?list=" + id.replace(/^VL/, "")
  });
}

function kindOfPage(page) {
  if (!page) return "";
  if (/^MPREb/.test(page.id) || /_ALBUM$/.test(page.kind)) return "album";
  if (/^VL/.test(page.id) || /_PLAYLIST$/.test(page.kind)) return "playlist";
  if (/_ARTIST$/.test(page.kind)) return "artist";
  return "";
}

// Any row of a search or a shelf.
function listEntry(row) {
  const page = pageOf(row.navigationEndpoint), kind = kindOfPage(page);
  if (!kind) return songRow(row);
  const columns = (row.flexColumns || []).map(column => at(column, "musicResponsiveListItemFlexColumnRenderer", "text"));
  const entry = pageEntry(kind, page.id, columns[0], columns[1], pictureOf(row.thumbnail), isExplicit(row));
  return entry.name ? entry : null;
}

// A tile of a carousel or a grid.
function tileEntry(tile) {
  const picture = pictureOf(tile.thumbnailRenderer);
  const page = pageOf(tile.navigationEndpoint), kind = kindOfPage(page);
  if (kind) {
    const entry = pageEntry(kind, page.id, tile.title, tile.subtitle, picture, isExplicit(tile));
    return entry.name ? entry : null;
  }
  const watch = videoOf(tile.navigationEndpoint);
  if (!watch) return null;
  const groups = groupsOf(tile.subtitle);
  const track = makeTrack({
    id: watch.id, name: runText(tile.title), artist: artistsFrom(groups), album: albumFrom(groups),
    cover: picture, explicit: isExplicit(tile)
  });
  track.video = Boolean(watch.kind && watch.kind !== SONG_VIDEO);
  return track.name ? track : null;
}

// A song of the radio list and of a single song's page.
function queueTrack(entry) {
  const id = clean(entry.videoId) || at(videoOf(entry.navigationEndpoint), "id") || "";
  const name = runText(entry.title);
  if (!id || !name) return null;
  const groups = groupsOf(entry.longBylineText);
  const texts = groups.map(group => clean(group.map(run => run.text).join("")));
  return makeTrack({
    id, name,
    artist: artistsFrom(groups),
    album: albumFrom(groups),
    durationMs: clockMs(runText(entry.lengthText)),
    cover: pictureOf(entry.thumbnail),
    date: texts.find(text => /^\d{4}$/.test(text)) || "",
    explicit: isExplicit(entry)
  });
}

function continuationOf(node) {
  const next = collect(node, "nextContinuationData")[0];
  if (next && next.continuation) return next.continuation;
  for (const item of collect(node, "continuationItemRenderer")) {
    const token = clean(at(collect(item, "continuationCommand")[0], "token"));
    if (token) return token;
  }
  return "";
}

function publicTrack(track) {
  delete track.kind;
  delete track.video;
  delete track.position;
  return track;
}
