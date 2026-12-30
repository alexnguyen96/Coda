// Reads the songs, sets and people the interface answers with.

function pictureUrl(url, size) {
  const text = clean(url);
  if (!text || /default_avatar/.test(text)) return "";
  return text.replace(/-(large|t\d+x\d+|small|badge|tiny|crop)\.(jpg|png|webp)/, "-" + (size || "t500x500") + ".$2");
}

function dayOf(value) { return (/^\d{4}-\d{2}-\d{2}/.exec(clean(value)) || [""])[0]; }

// System lists are named by addresses with colons, which the app reads as a
// prefix of its own.
function encodeId(value) { return String(value).replace(/:/g, "~"); }
function decodeId(value) { return clean(value).replace(/~/g, ":"); }

function isVerified(user) { return Boolean(user && (user.verified || at(user, "badges", "verified"))); }

// Titles often read "Artist - Song". The artist is cut off when it is the
// uploader or the credited artist.
function creditOf(track) {
  const uploader = clean(at(track, "user", "username"));
  const credited = clean(at(track, "publisher_metadata", "artist"));
  const title = clean(track.title);
  const match = /^(.+?)\s+[-\u2013\u2014]\s+(.+)$/.exec(title);
  if (match && [credited, uploader].some(name => name && artistSimilarity(name, match[1]) > 0.9)) {
    return {name: match[2], artists: credited || match[1]};
  }
  return {name: title, artists: credited || uploader};
}

function songEntry(track) {
  const credit = creditOf(track), user = track.user || {}, label = track.publisher_metadata || {};
  return Object.assign(compact({
    id: String(track.id),
    name: credit.name,
    artists: credit.artists,
    artist_id: user.id ? String(user.id) : "",
    artist_url: clean(user.permalink_url),
    album_name: clean(label.album_title),
    duration_ms: positive(track.full_duration) || positive(track.duration),
    cover_url: pictureUrl(track.artwork_url) || pictureUrl(user.avatar_url),
    release_date: dayOf(track.release_date) || dayOf(track.display_date) || dayOf(track.created_at),
    isrc: clean(label.isrc),
    upc: clean(label.upc_or_ean),
    explicit: label.explicit === true,
    genre: clean(track.genre),
    label: clean(track.label_name),
    copyright: clean(label.p_line_for_display) || clean(label.p_line),
    external_urls: clean(track.permalink_url)
  }), {item_type: "track", provider_id: PROVIDER});
}

const SET_KINDS = {album: "album", ep: "ep", single: "single", compilation: "compilation"};

function setEntry(set, kind) {
  const user = set.user || {}, first = (set.tracks || []).find(track => track.artwork_url);
  const cover = pictureUrl(set.artwork_url) || pictureUrl(set.calculated_artwork_url)
    || pictureUrl(at(first, "artwork_url")) || pictureUrl(user.avatar_url);
  const count = positive(set.track_count) || (set.tracks || []).length;
  return Object.assign(compact({
    artist_id: user.id ? String(user.id) : "",
    cover_url: cover,
    images: cover,
    release_date: dayOf(set.release_date) || dayOf(set.display_date) || dayOf(set.published_at) || dayOf(set.created_at),
    total_tracks: count,
    album_type: kind === "playlist" ? "playlist" : SET_KINDS[set.set_type] || "album",
    description: clean(set.description) || clean(set.short_description),
    external_urls: clean(set.permalink_url)
  }), {
    id: encodeId(set.id || set.urn), name: clean(set.title) || clean(set.short_title),
    artists: clean(user.username) || SOURCE, item_type: kind, provider_id: PROVIDER
  });
}

function userEntry(user) {
  const picture = pictureUrl(user.avatar_url);
  return Object.assign(compact({cover_url: picture, images: picture, external_urls: clean(user.permalink_url)}), {
    id: String(user.id), name: clean(user.username), artists: "", item_type: "artist", provider_id: PROVIDER
  });
}

const isSong = value => Boolean(value && value.id && value.title && value.kind !== "playlist");

// Only recordings that play in full; the rest are 30 second previews or
// protected streams.
function openTranscodings(track) {
  if (/^(SNIP|BLOCK)$/.test(track.policy || "") || track.streamable === false) return [];
  return (at(track, "media", "transcodings") || []).filter(item => item && item.snipped !== true
    && /^https:\/\/api-v2\.soundcloud\.com\//.test(item.url || "") && !/\/preview\//.test(item.url)
    && /^(hls|progressive)$/.test(at(item, "format", "protocol") || ""));
}
