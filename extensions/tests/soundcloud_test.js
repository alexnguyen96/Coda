"use strict";
const assert = require("assert");
const fs = require("fs");
const path = require("path");
const {load, plain, test} = require("./harness");

const ID = "soundcloud", API = "https://api-v2.soundcloud.com";
const KEY = "a".repeat(32), OTHER_KEY = "b".repeat(32);
const SAVED = {client_id: {id: KEY, at: Date.now()}};
const tone = fs.readFileSync(path.join(__dirname, "fixtures", "tone-fragmented.m4a"));

const coding = (preset, protocol, mime, more) => Object.assign({
  url: API + "/media/" + preset + "/" + protocol, preset, snipped: false, format: {protocol, mime_type: mime || "audio/mp4; codecs=\"mp4a.40.2\""}
}, more);
const OPEN = [coding("abr_sq", "hls", "audio/mpegurl"), coding("aac_96k", "hls"), coding("aac_160k", "hls"),
  coding("opus_0_0", "hls", "audio/ogg; codecs=\"opus\"")];
const NOVA = {id: 11, kind: "user", username: "Nova Lane", verified: true, followers_count: 900, track_count: 3, likes_count: 0,
  avatar_url: "https://i1.sndcdn.com/avatars-nova-large.jpg", permalink_url: "https://soundcloud.com/novalane"};
const FAN = {id: 12, username: "some fan", verified: false, avatar_url: "https://a1.sndcdn.com/images/default_avatar_large.png"};
const track = (id, title, more) => Object.assign({
  id, kind: "track", title, user: NOVA, duration: 3046, full_duration: 3046, policy: "ALLOW", streamable: true,
  artwork_url: "https://i1.sndcdn.com/artworks-x-large.jpg", permalink_url: "https://soundcloud.com/novalane/" + id,
  display_date: "2024-05-06T00:00:00Z", playback_count: 1000, track_authorization: "auth-" + id, media: {transcodings: OPEN}
}, more);

// Answers by path; each handler gets the query's fields.
function open(handlers, saved) {
  const app = load(ID, url => {
    const [address, query] = url.split("?");
    const fields = {};
    for (const pair of (query || "").split("&").filter(Boolean)) {
      const [name, value] = pair.split("=");
      fields[name] = decodeURIComponent(value || "");
    }
    const handler = handlers[address.replace(API, "")];
    const answer = handler && handler(fields, url);
    return answer && (answer.status ? answer : {status: 200, json: answer});
  }, saved || SAVED);
  app.paths = () => app.requests.map(request => request.url.split("?")[0].replace(API, ""));
  return app;
}
const list = (entries, next) => ({collection: entries, next_href: next || null});

test("the access id is read from the web player and kept", () => {
  const page = "<script crossorigin src=\"https://a-v2.sndcdn.com/assets/0-first.js\"></script><script src=\"https://a-v2.sndcdn.com/assets/9-last.js\"></script>";
  const app = open({
    "https://soundcloud.com/": () => ({status: 200, text: page}),
    "https://a-v2.sndcdn.com/assets/9-last.js": () => ({status: 200, text: "x({client_id:\"" + KEY + "\"})"}),
    "/search/tracks": () => list([])
  }, {});
  app.extension.searchTracks("nova", 5);
  assert.strictEqual(app.stored.get("client_id").id, KEY);
  assert.strictEqual(app.paths().length, 3);
  app.extension.searchTracks("nova", 5);
  assert.strictEqual(app.paths().length, 4);
  // A saved id is used without the web player for half a day.
  const saved = open({"/search/tracks": () => list([])});
  saved.extension.searchTracks("nova", 5);
  assert.deepStrictEqual(saved.paths(), ["/search/tracks"]);
  const old = open({"/search/tracks": () => list([])}, {client_id: {id: KEY, at: Date.now() - 13 * 3600 * 1000}});
  assert.throws(() => old.extension.searchTracks("nova", 5), /no access id/);
});

test("a refused access id is replaced once", () => {
  const app = open({
    "https://soundcloud.com/": () => ({status: 200, text: "{\"hydratable\":\"apiClient\",\"data\":{\"id\":\"" + OTHER_KEY + "\"}}"}),
    "/search/tracks": fields => fields.client_id === OTHER_KEY ? list([track(1, "Glass Harbor")]) : {status: 401}
  });
  assert.strictEqual(app.extension.searchTracks("nova", 5).tracks.length, 1);
  assert.strictEqual(app.stored.get("client_id").id, OTHER_KEY);
  const refused = open({"https://soundcloud.com/": () => ({status: 200, text: ""}), "/search/tracks": () => ({status: 401})});
  assert.throws(() => refused.extension.searchTracks("nova", 5), /no access id/);
});

test("songs take their credits from the publisher and the title", () => {
  const app = open({"/search/tracks": fields => list([
    track(1, "Nova Lane - Glass Harbor", {publisher_metadata: {
      artist: "Nova Lane, Ida Crest", album_title: "Tides", isrc: "QZABC2400001", explicit: true, upc_or_ean: "123", p_line_for_display: "\u2117 2024 Pier"
    }, genre: "Pop", label_name: "Pier", release_date: "2024-01-02T00:00:00Z"}),
    track(2, "Other - Song", {user: FAN, artwork_url: null}),
    {id: 3, kind: "track"}
  ])});
  const [first, second, ...rest] = plain(app.extension.customSearch("nova", {filter: "track"}));
  assert.deepStrictEqual(first, {
    id: "1", name: "Glass Harbor", artists: "Nova Lane, Ida Crest", artist_id: "11", artist_url: "https://soundcloud.com/novalane",
    album_name: "Tides", duration_ms: 3046, cover_url: "https://i1.sndcdn.com/artworks-x-t500x500.jpg", release_date: "2024-01-02",
    isrc: "QZABC2400001", upc: "123", explicit: true, genre: "Pop", label: "Pier", copyright: "\u2117 2024 Pier",
    external_urls: "https://soundcloud.com/novalane/1", item_type: "track", provider_id: ID
  });
  assert.deepStrictEqual([second.name, second.artists, second.cover_url, rest.length], ["Other - Song", "some fan", undefined, 0]);
});

const SET = {id: 21, kind: "playlist", title: "Tides", set_type: "album", is_album: true, user: NOVA, track_count: 3,
  release_date: "2024-01-02T00:00:00Z", artwork_url: null};

test("people, albums and playlists are found by their filters", () => {
  const app = open({
    "/search/users": () => list([NOVA]), "/search/albums": () => list([SET]),
    "/search/playlists_without_albums": () => list([Object.assign({}, SET, {id: 22, title: "Mix", is_album: false, set_type: ""})])
  });
  const by = filter => plain(app.extension.customSearch("nova", {filter}))[0];
  assert.deepStrictEqual([by("artist").id, by("artist").name, by("artist").item_type], ["11", "Nova Lane", "artist"]);
  assert.deepStrictEqual([by("album").id, by("album").album_type, by("album").total_tracks, by("album").release_date], ["21", "album", 3, "2024-01-02"]);
  assert.strictEqual(by("album").cover_url, "https://i1.sndcdn.com/avatars-nova-t500x500.jpg");
  assert.deepStrictEqual([by("playlist").id, by("playlist").item_type, by("playlist").album_type], ["22", "playlist", "playlist"]);
});

test("the songs a set only names are asked for and stay in order", () => {
  const app = open({
    "/playlists/21": () => Object.assign({}, SET, {tracks: [{id: 3, kind: "track"}, track(1, "First"), {id: 404, kind: "track"}, {id: 2, kind: "track"}]}),
    "/tracks": fields => { assert.strictEqual(fields.ids, "3,404,2"); return [track(2, "Second"), track(3, "Third")]; }
  });
  const album = plain(app.extension.getAlbum("21"));
  assert.deepStrictEqual(album.tracks.map(item => [item.name, item.track_number, item.album_name, item.album_id]),
    [["Third", 1, "Tides", "21"], ["First", 2, "Tides", "21"], ["Second", 3, "Tides", "21"]]);
  assert.deepStrictEqual([album.name, album.artists, album.album_type, album.total_tracks], ["Tides", "Nova Lane", "album", 3]);
  assert.throws(() => app.extension.getAlbum("99"), /not found/);
  assert.throws(() => app.extension.getAlbum("../users/1"), /not found/);
});

test("system lists have an id without colons", () => {
  const urn = "soundcloud:system-playlists:trending-by-genre:techno";
  const app = open({
    "/mixed-selections": () => list([{urn: "soundcloud:selections:genres", title: "By genre", items: {collection: [
      {id: urn, urn, kind: "system-playlist", title: "Techno", short_title: "Techno", calculated_artwork_url: "https://i1.sndcdn.com/artworks-t-large.jpg"}
    ]}}]),
    "/charts": () => list([{track: track(1, "Glass Harbor")}]),
    ["/system-playlists/" + urn]: () => ({id: urn, kind: "system-playlist", title: "Techno", tracks: [track(1, "Glass Harbor")]})
  });
  const feed = plain(app.extension.getHomeFeed({layouts: ["moods"]}));
  assert.deepStrictEqual(feed.sections.map(item => [item.title, item.layout, item.ranked || false]), [["Trending", "quick-picks", true], ["By genre", "shelf", false]]);
  const id = feed.sections[1].items[0].id;
  assert(!id.includes(":") && !feed.sections[1].items[0].uri.includes(":"));
  const found = plain(app.extension.getPlaylist(id));
  assert.deepStrictEqual([found.id, found.name, found.album_type, found.tracks.length], [id, "Techno", "playlist", 1]);
  assert.strictEqual(open({}).extension.getHomeFeed({}).success, false);
});

test("an artist has releases, sets, uploads and the best known songs", () => {
  const next = API + "/users/11/tracks?offset=2&limit=200";
  const app = open({
    "/users/11": () => NOVA, "/users/11/albums": () => list([SET]), "/users/11/toptracks": () => list([track(1, "Glass Harbor")]),
    "/users/11/playlists_without_albums": () => list([Object.assign({}, SET, {id: 22, title: "Mix", set_type: "", is_album: false})]),
    "/users/11/tracks": fields => fields.offset ? list([track(3, "Third")]) : list([track(1, "First"), track(2, "Second")], next)
  });
  const artist = plain(app.extension.getArtist("11"));
  assert.deepStrictEqual([artist.name, artist.listeners, artist.top_tracks.length], ["Nova Lane", 900, 1]);
  assert.deepStrictEqual(artist.albums.map(item => [item.id, item.album_type]), [["21", "album"], ["22", "compilation"], ["uploads~11", "compilation"]]);
  const uploads = plain(app.extension.getAlbum("uploads~11"));
  assert.deepStrictEqual(uploads.tracks.map(item => item.name), ["First", "Second", "Third"]);
  assert(app.requests[app.requests.length - 1].url.includes("offset=2&limit=200&client_id=" + KEY));
});

const signed = (url, more) => Object.assign({url}, more);
const PLAY = "https://playback.media-streaming.soundcloud.cloud/x/";
const EXPIRES = Math.floor(Date.now() / 1000) + 7200;
const playlist = "#EXTM3U\n#EXT-X-MAP:URI=\"" + PLAY + "init.mp4\"\n#EXTINF:3,\n" + PLAY + "data0.m4s\n#EXT-X-ENDLIST\n";
// The fixture's setup ends where its first fragment starts.
const cut = tone.indexOf("moof") - 4;
const PLAYER = {
  "/tracks/1": () => track(1, "Glass Harbor"),
  "/media/aac_160k/hls": fields => fields.track_authorization === "auth-1" && signed(PLAY + "160.m3u8?expires=" + EXPIRES + "&Signature=s"),
  "/media/aac_96k/hls": () => signed(PLAY + "96.m3u8?expires=" + EXPIRES),
  [PLAY + "160.m3u8"]: () => ({status: 200, text: playlist}),
  [PLAY + "init.mp4"]: () => ({status: 200, bytes: tone.slice(0, cut)}),
  [PLAY + "data0.m4s"]: () => ({status: 200, bytes: tone.slice(cut)})
};

test("a stream is the signed playlist of the best open rendition", () => {
  const app = open(PLAYER);
  const stream = plain(app.extension.resolveStream("1", "high", {containers: ["m4a", "hls"]}));
  assert.deepStrictEqual(stream, {
    url: PLAY + "160.m3u8?expires=" + EXPIRES + "&Signature=s", protocol: "hls", mime_type: "application/x-mpegURL", container: "m4a",
    codec: "aac", bitrate: 160000, duration_ms: 3046, expires_at: EXPIRES * 1000, title: "Glass Harbor", artist: "Nova Lane", quality: "AAC 160 kbps"
  });
  assert.strictEqual(app.extension.resolveStream("1", "low", {containers: ["hls"]}).bitrate, 96000);
  assert.strictEqual(app.extension.resolveStream("1", "high", {containers: ["m4a", "mp3"]}), null);
});

test("previews, protected streams and blocked songs are never played", () => {
  const cases = [
    {policy: "SNIP"}, {policy: "BLOCK"}, {streamable: false},
    {media: {transcodings: [coding("aac_160k", "ctr-encrypted-hls"), coding("aac_160k", "cbc-encrypted-hls")]}},
    {media: {transcodings: [coding("mp3_1_0", "hls", "audio/mpeg", {snipped: true})]}},
    {media: {transcodings: [coding("mp3_1_0", "hls", "audio/mpeg", {url: API + "/media/x/preview/hls"})]}}
  ];
  for (const more of cases) {
    const app = open({"/tracks/1": () => track(1, "Glass Harbor", more)});
    assert.strictEqual(app.extension.resolveStream("1", "high", {}), null, JSON.stringify(more));
    assert.strictEqual(app.extension.checkAvailability("", "Glass Harbor", "Nova Lane", {track: {id: "1", provider_id: ID}}).available, false);
    const result = app.extension.download("1", "high", "/s/Song.m4a", null, {});
    assert.deepStrictEqual([result.success, result.error_type], [false, "not_found"]);
  }
});

test("a rendition that is gone gives way to the next", () => {
  const app = open(Object.assign({}, PLAYER, {"/media/aac_160k/hls": () => ({status: 404}), "/media/abr_sq/hls": () => ({status: 404})}));
  assert.strictEqual(app.extension.resolveStream("1", "high", {containers: ["hls"]}).bitrate, 96000);
});

test("a download joins the parts into an ordinary M4A file", () => {
  const app = open(PLAYER);
  const result = plain(app.extension.download("1", "high", "/s/Song.flac", () => {}, {}));
  assert.deepStrictEqual([result.success, result.file_path, result.audio_codec, result.sample_rate, result.duration_ms, result.title, result.artist],
    [true, "/s/Song.m4a", "aac", 22050, 3046, "Glass Harbor", "Nova Lane"]);
  assert.deepStrictEqual(Array.from(app.files.keys()), ["/s/Song.m4a"]);
  const ftyp = app.files.get("/s/Song.m4a").toString("latin1", 4, 12);
  assert.strictEqual(ftyp, "ftypM4A ");
});

test("parts whose signature ran out are asked for once more", () => {
  let refusals = 1;
  const app = open(Object.assign({}, PLAYER, {
    [PLAY + "data0.m4s"]: () => refusals-- > 0 ? {status: 403} : {status: 200, bytes: tone.slice(cut)}
  }));
  assert.strictEqual(app.extension.download("1", "high", "/s/Song.m4a", null, {}).success, true);
  assert.strictEqual(app.paths().filter(name => name === "/media/aac_160k/hls").length, 2);
});

test("an MP3 is saved as it is", () => {
  const app = open({
    "/tracks/1": () => track(1, "Glass Harbor", {media: {transcodings: [coding("mp3_1_0", "progressive", "audio/mpeg")]}}),
    "/media/mp3_1_0/progressive": () => signed("https://cf-media.sndcdn.com/x.mp3"),
    "https://cf-media.sndcdn.com/x.mp3": () => ({status: 200, bytes: Buffer.from("mp3")})
  });
  const result = plain(app.extension.download("1", "high", "/s/Song.m4a", null, {}));
  assert.deepStrictEqual([result.success, result.file_path, result.audio_codec, result.actual_container], [true, "/s/Song.mp3", "mp3", "mp3"]);
  assert.strictEqual(app.extension.resolveStream("1", "high", {containers: ["mp3"]}).protocol, "progressive");
});

const ask = (app, isrc, title) => plain(app.extension.checkAvailability(isrc || "", title || "Glass Harbor", "Nova Lane", {
  duration_ms: 215000, track: {name: title || "Glass Harbor", artists: "Nova Lane", provider_id: "other", id: "9"}
}));
const long = (id, title, more) => track(id, title, Object.assign({duration: 215000, full_duration: 215000}, more));

test("the artist's own upload is preferred to any copy", () => {
  const app = open({"/search/tracks": () => list([
    long(1, "Nova Lane - Glass Harbor", {user: FAN, playback_count: 9e8}), long(2, "Glass Harbor (Remix)"), long(3, "Glass Harbor"),
    long(4, "Glass Harbor", {policy: "SNIP"})
  ])});
  const found = ask(app);
  assert.deepStrictEqual([found.available, found.track_id, found.title, found.duration_ms], [true, "3", "Glass Harbor", 215000]);
});

test("a copy is only taken when nothing speaks against it", () => {
  const only = more => ask(open({"/search/tracks": () => list([long(1, "Nova Lane - Glass Harbor", Object.assign({user: FAN}, more))])}), "QZABC2400001").available;
  assert.strictEqual(only({}), true);
  assert.strictEqual(only({full_duration: 220000}), false);
  assert.strictEqual(only({tag_list: "\"Cover\" guitar"}), false);
  assert.strictEqual(only({title: "Glass Harbor"}), false);
  assert.strictEqual(only({title: "Nova Lane - Glass Harbor (Some & Other)"}), false);
  // Sold by somebody else under the artist's name.
  assert.strictEqual(only({publisher_metadata: {artist: "Nova Lane", isrc: "QZXYZ2400009"}}), false);
  assert.strictEqual(only({publisher_metadata: {artist: "Nova Lane", isrc: "QZABC2400001"}}), true);
});

test("a page named after several artists is a fan's, not the artist's", () => {
  const upload = more => ({"/search/tracks": () => list([long(1, "Glass Harbor", Object.assign(
    {user: Object.assign({}, FAN, {username: "Tide/Nova Lane"})}, more))])});
  assert.strictEqual(ask(open(upload({full_duration: 206000}))).available, false);
  const band = Object.assign({}, FAN, {username: "Nova Lane Official"});
  assert.strictEqual(ask(open(upload({full_duration: 206000, user: band}))).available, true);
});

test("a song that is only there closed says so", () => {
  const reason = entries => ask(open({"/search/tracks": () => list(entries)})).reason;
  assert.match(reason([long(1, "Glass Harbor", {policy: "SNIP"}), long(2, "Glass Harbor", {user: FAN, full_duration: 400000})]),
    /only has a preview or a protected copy/);
  assert.strictEqual(reason([long(1, "Glass Garden", {policy: "SNIP"})]), "no results");
});

test("related songs can be played", () => {
  const app = open({"/tracks/1/related": () => list([track(5, "Five"), track(6, "Six", {policy: "SNIP"}), track(7, "Seven")])});
  const found = plain(app.extension.getRelatedTracks([{id: "1", provider_id: ID}], {limit: 10}));
  assert.deepStrictEqual(found.map(item => item.id), ["5", "7"]);
});

test("links open songs, people, sets and short links", () => {
  const app = open({
    "/resolve": fields => ({
      "https://soundcloud.com/novalane/glass-harbor": track(1, "Glass Harbor"), "https://soundcloud.com/novalane": NOVA,
      "https://soundcloud.com/novalane/sets/tides": Object.assign({}, SET, {tracks: [track(1, "Glass Harbor")]})
    })[fields.url],
    "https://on.soundcloud.com/abc": () => ({status: 200, url: "https://soundcloud.com/novalane/glass-harbor?si=1", text: ""}),
    "/users/11": () => NOVA, "/users/11/tracks": () => list([track(1, "Glass Harbor")])
  });
  const of = link => { const found = app.extension.handleUrl(link); return found && found.type + " " + found.id; };
  assert.strictEqual(of("https://soundcloud.com/novalane/glass-harbor?si=1"), "track 1");
  assert.strictEqual(of("https://m.soundcloud.com/novalane/"), "artist 11");
  assert.strictEqual(of("https://soundcloud.com/novalane/tracks"), "playlist uploads~11");
  assert.strictEqual(of("https://soundcloud.com/novalane/sets/tides"), "album 21");
  assert.strictEqual(of("https://on.soundcloud.com/abc"), "track 1");
  for (const link of ["https://soundcloud.com/", "https://soundcloud.com.example.invalid/a/b", "text"]) assert.strictEqual(of(link), null, link);
});
