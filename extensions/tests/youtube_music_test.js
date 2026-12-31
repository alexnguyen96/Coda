"use strict";
const assert = require("assert");
const fs = require("fs");
const path = require("path");
const {load, plain, test} = require("./harness");

const ID = "youtube-music";
const AUDIO = "MUSIC_VIDEO_TYPE_ATV", VIDEO = "MUSIC_VIDEO_TYPE_OMV";
const PICTURE = "https://yt3.googleusercontent.com/abc=w60-h60-l90-rj";

// Builders for the page parts, in the shape the service sends them.
const run = (text, endpoint) => endpoint ? {text, navigationEndpoint: endpoint} : {text};
const words = text => ({runs: [run(text)]});
const page = (browseId, kind, params) => ({browseEndpoint: {
  browseId, params, browseEndpointContextSupportedConfigs: {browseEndpointContextMusicConfig: {pageType: "MUSIC_PAGE_TYPE_" + kind}}
}});
const watch = (videoId, kind) => ({watchEndpoint: {
  videoId, watchEndpointMusicSupportedConfigs: {watchEndpointMusicConfig: {musicVideoType: kind}}
}});
const picture = url => ({musicThumbnailRenderer: {thumbnail: {thumbnails: [{url: url || PICTURE, width: 60, height: 60}]}}});
const DOT = run(" \u2022 ");
const ARTIST = run("Nova Lane", page("UCartist", "ARTIST")), GUEST = run("Ida Crest", page("UCguest", "ARTIST"));
const ALBUM = run("Tides", page("MPREb_tides", "ALBUM"));
const column = runs => ({musicResponsiveListItemFlexColumnRenderer: {text: {runs}}});

function songRow(id, title, runs, more) {
  return {musicResponsiveListItemRenderer: Object.assign({
    thumbnail: picture(), playlistItemData: {videoId: id},
    flexColumns: [column([run(title, watch(id, (more || {}).kind || AUDIO))]), column(runs)]
  }, more && more.row)};
}
const length = text => ({row: {fixedColumns: [{musicResponsiveListItemFixedColumnRenderer: {text: words(text)}}]}});
const pageRow = (endpoint, title, runs) => ({musicResponsiveListItemRenderer: {
  thumbnail: picture(), navigationEndpoint: endpoint, flexColumns: [column([run(title)]), column(runs)]
}});
const tile = (endpoint, title, runs) => ({musicTwoRowItemRenderer: {
  thumbnailRenderer: picture(), title: words(title), subtitle: {runs}, navigationEndpoint: endpoint
}});
const carousel = (title, contents, more) => ({musicCarouselShelfRenderer: {
  header: {musicCarouselShelfBasicHeaderRenderer: {
    title: words(title), moreContentButton: more && {buttonRenderer: {navigationEndpoint: more}}
  }},
  contents
}});
const sections = contents => ({contents: {singleColumnBrowseResultsRenderer: {tabs: [{tabRenderer: {content: {
  sectionListRenderer: {contents}
}}}]}}});
const queued = (id, title, runs, time) => ({playlistPanelVideoRenderer: {
  videoId: id, title: words(title), longBylineText: {runs}, lengthText: words(time), thumbnail: {thumbnails: [{url: PICTURE, width: 60}]}
}});

// Answers by endpoint; each handler gets the request's body.
function open(handlers) {
  const app = load(ID, (url, init) => {
    const name = /\/youtubei\/v1\/([\w/]+)/.exec(url);
    if (!name) return handlers.file && handlers.file(url, init);
    const body = JSON.parse(init.body), handler = handlers[name[1]];
    const answer = handler && handler(body, init);
    return answer && (answer.status ? answer : {status: 200, json: answer});
  });
  app.bodies = () => app.requests.map(request => request.init.body && JSON.parse(request.init.body));
  return app;
}

const SONGS = sections([{musicShelfRenderer: {
  contents: [
    songRow("song0000001", "Glass Harbor", [ARTIST, run(" & "), GUEST, DOT, ALBUM, DOT, run("3:35")]),
    songRow("song0000002", "Glass Harbor (Live)", [ARTIST, DOT, run("3:36")]),
    pageRow(page("UCartist", "ARTIST"), "Nova Lane", [run("Artist")])
  ],
  continuations: [{nextContinuationData: {continuation: "more-songs"}}]
}}]);

test("songs are read with artists, album, length and a usable cover", () => {
  const app = open({search: body => body.continuation ? {continuationContents: {musicShelfContinuation: {
    contents: [songRow("song0000003", "Third", [ARTIST, DOT, run("1:02:03")])]
  }}} : SONGS});
  const found = plain(app.extension.customSearch("nova", {filter: "track", limit: 3}));
  assert.deepStrictEqual(found[0], {
    id: "song0000001", name: "Glass Harbor", artists: "Nova Lane, Ida Crest", artist_id: "UCartist",
    artist_url: "https://music.youtube.com/channel/UCartist", album_name: "Tides", album_id: "MPREb_tides",
    album_url: "https://music.youtube.com/browse/MPREb_tides", duration_ms: 215000,
    cover_url: "https://yt3.googleusercontent.com/abc=w544-h544-l90-rj",
    external_urls: "https://music.youtube.com/watch?v=song0000001", item_type: "track", provider_id: ID
  });
  assert.deepStrictEqual(found.map(item => item.id), ["song0000001", "song0000002", "song0000003"]);
  assert.strictEqual(found[2].duration_ms, 3723000);
  assert.deepStrictEqual(plain(app.extension.searchTracks("  ", 5)), {tracks: [], total: 0});
  assert.strictEqual(app.extension.searchTracks("nova", 1).tracks.length, 1);
});

test("albums, artists and playlists are found by their filters", () => {
  const app = open({search: body => sections([{musicShelfRenderer: {contents: [
    pageRow(page("MPREb_tides", "ALBUM"), "Tides", [run("EP"), DOT, ARTIST, DOT, run("2024")]),
    pageRow(page("UCartist", "ARTIST"), "Nova Lane", [run("Artist"), DOT, run("1.2M monthly audience")]),
    pageRow(page("VLPLmix", "PLAYLIST"), "Harbor mix", [run("Somebody"), DOT, run("12K views")])
  ]}}])});
  const by = filter => plain(app.extension.customSearch("nova", {filter}));
  const [album] = by("album"), [artist] = by("artist"), [playlist] = by("playlist");
  assert.deepStrictEqual([album.id, album.name, album.artists, album.release_date, album.album_type, album.item_type],
    ["MPREb_tides", "Tides", "Nova Lane", "2024", "ep", "album"]);
  assert.deepStrictEqual([artist.id, artist.name, artist.item_type, artist.artists], ["UCartist", "Nova Lane", "artist", ""]);
  assert.deepStrictEqual([playlist.id, playlist.name, playlist.artists, playlist.item_type], ["VLPLmix", "Harbor mix", "Somebody", "playlist"]);
  assert.strictEqual(new Set(app.bodies().map(body => body.params)).size, 3);
});

function albumPages(body) {
  if (body.browseId === "VLOLAK5uy_tides") {
    return {contents: [{musicPlaylistShelfRenderer: {contents: [
      songRow("audio000001", "Glass Harbor", [ARTIST, DOT, ALBUM], length("3:35")),
      songRow("audio000002", "Low Water", [ARTIST, DOT, ALBUM], length("4:01"))
    ]}}]};
  }
  if (body.browseId !== "MPREb_tides") return null;
  return {
    microformat: {microformatDataRenderer: {urlCanonical: "https://music.youtube.com/playlist?list=OLAK5uy_tides"}},
    contents: {twoColumnBrowseResultsRenderer: {
      tabs: [{musicResponsiveHeaderRenderer: {
        thumbnail: picture(), title: words("Tides"), subtitle: {runs: [run("Album"), DOT, run("2024")]},
        straplineTextOne: {runs: [ARTIST]}, secondSubtitle: words("2 songs \u2022 7 minutes"),
        description: {musicDescriptionShelfRenderer: {description: words("A record about the sea.")}}
      }}],
      secondaryContents: [{musicShelfRenderer: {contents: [
        songRow("video000001", "Glass Harbor", [], Object.assign(length("3:35"), {kind: VIDEO})),
        songRow("audio000002", "Low Water", [ARTIST, run(", "), GUEST], length("4:01"))
      ]}}, carousel("Other versions", [tile(page("MPREb_other", "ALBUM"), "Tides (Live)", [run("2025")])])]
    }}
  };
}

test("an album lists its recordings in place of their videos", () => {
  const app = open({browse: albumPages});
  const album = plain(app.extension.getAlbum("MPREb_tides"));
  assert.deepStrictEqual([album.name, album.artists, album.release_date, album.album_type, album.total_tracks, album.description],
    ["Tides", "Nova Lane", "2024", "album", 2, "A record about the sea."]);
  assert.deepStrictEqual(album.tracks.map(track => [track.id, track.artists, track.track_number, track.duration_ms, track.album_id]), [
    ["audio000001", "Nova Lane", 1, 215000, "MPREb_tides"], ["audio000002", "Nova Lane, Ida Crest", 2, 241000, "MPREb_tides"]
  ]);
  assert(album.tracks.every(track => track.album_artist === "Nova Lane" && track.release_date === "2024" && !("video" in track)));
  // The album's own list leads to the same page.
  assert.strictEqual(app.extension.getAlbum("OLAK5uy_tides").id, "MPREb_tides");
  assert.throws(() => app.extension.getAlbum("MPREb_missing"), /not found/);
});

test("a song that was found alone gets its place on the album", () => {
  const app = open({browse: albumPages});
  const track = plain(app.extension.enrichTrack({id: "audio000002", name: "Low Water", artists: "Nova Lane", album_id: "MPREb_tides", duration_ms: 241000}));
  assert.deepStrictEqual([track.track_number, track.total_tracks, track.release_date, track.album_artist], [2, 2, "2024", "Nova Lane"]);
  assert.deepStrictEqual(plain(app.extension.enrichTrack({id: "254111", name: "Other"})), {id: "254111", name: "Other"});
});

test("a long playlist is read to its end, with songs it holds twice", () => {
  const app = open({browse: body => body.continuation
    ? {onResponseReceivedActions: [{appendContinuationItemsAction: {continuationItems: [
      songRow("song0000003", "Third", [ARTIST], length("3:00")), songRow("song0000001", "First", [ARTIST], length("3:00"))
    ]}}]}
    : {contents: [{musicResponsiveHeaderRenderer: {
      title: words("Harbor mix"), thumbnail: picture(), facepile: {avatarStackViewModel: {text: {content: "Somebody"}}}
    }}, {musicPlaylistShelfRenderer: {contents: [
      songRow("song0000001", "First", [ARTIST], length("3:00")), songRow("song0000002", "Second", [ARTIST], length("3:00")),
      {continuationItemRenderer: {continuationEndpoint: {continuationCommand: {token: "page-2"}}}}
    ]}}]}});
  const list = plain(app.extension.getPlaylist("VLPLmix"));
  assert.deepStrictEqual([list.id, list.name, list.artists, list.total_tracks], ["VLPLmix", "Harbor mix", "Somebody", 4]);
  assert.deepStrictEqual(list.tracks.map(track => track.name), ["First", "Second", "Third", "First"]);
});

test("a playlist without rows is read from its queue", () => {
  const app = open({
    browse: () => ({contents: []}),
    next: body => body.playlistId === "PLmix" && {playlistPanelRenderer: {title: "Harbor mix", contents: [
      queued("song0000001", "First", [ARTIST, DOT, ALBUM, DOT, run("2024")], "3:35")
    ]}}
  });
  const list = plain(app.extension.getPlaylist("PLmix"));
  assert.strictEqual(list.name, "Harbor mix");
  assert.deepStrictEqual([list.tracks[0].album_name, list.tracks[0].release_date, list.tracks[0].duration_ms], ["Tides", "2024", 215000]);
  assert.throws(() => app.extension.getPlaylist("PLother"), /not found/);
});

test("an artist has releases of every kind, top songs and an audience", () => {
  const short = Array.from({length: 10}, (_, index) => tile(page("MPREb_single" + index, "ALBUM"), "Single " + index, [run("2020")]));
  const app = open({browse: body => {
    if (body.browseId === "MPADUCartist") {
      return sections([{gridRenderer: {items: short.concat(
        tile(page("MPREb_ep", "ALBUM"), "Small Boats", [run("EP"), DOT, run("2019")]),
        tile(page("MPREb_last", "ALBUM"), "Last one", [run("Single"), DOT, run("2018")]))}}]);
    }
    if (body.browseId === "VLtop") {
      return {contents: [{musicPlaylistShelfRenderer: {contents: [songRow("song0000001", "Glass Harbor", [ARTIST, DOT, ALBUM], length("3:35"))]}}]};
    }
    return Object.assign(sections([
      {musicShelfRenderer: {bottomEndpoint: page("VLtop", "PLAYLIST"), contents: [songRow("song0000001", "Glass Harbor", [ARTIST])]}},
      carousel("Albums", [tile(page("MPREb_tides", "ALBUM"), "Tides", [run("2024")])]),
      carousel("Singles & EPs", short, page("MPADUCartist", "ARTIST_DISCOGRAPHY", "p")),
      carousel("Featured on", [tile(page("VLPLmix", "PLAYLIST"), "Mix", [run("Playlist")])])
    ]), {header: {musicImmersiveHeaderRenderer: {title: words("Nova Lane"), thumbnail: picture(), monthlyListenerCount: words("1.2M monthly audience")}}});
  }});
  const artist = plain(app.extension.getArtist("UCartist"));
  assert.deepStrictEqual([artist.name, artist.listeners, artist.albums.length], ["Nova Lane", 1200000, 13]);
  const kinds = artist.albums.map(album => album.album_type);
  assert.deepStrictEqual([kinds[0], kinds[1], kinds[11], kinds[12]], ["album", "single", "ep", "single"]);
  assert.deepStrictEqual([artist.top_tracks[0].duration_ms, artist.top_tracks[0].album_name], [215000, "Tides"]);
});

test("the home feed has shelves, song lists, charts and moods", () => {
  const mood = {musicNavigationButtonRenderer: {
    buttonText: words("Chill"), solid: {leftStripeColor: 4278255360},
    clickCommand: {browseEndpoint: {browseId: "FEmusic_moods_and_genres_category", params: "abc"}}
  }};
  const app = open({browse: body => {
    if (body.continuation === "second") {
      return body.context.client.visitorData === "visitor" && {continuationContents: {sectionListContinuation: {contents: [
        carousel("Second", [tile(page("VLPLb", "PLAYLIST"), "B", [run("Playlist")])])
      ]}}};
    }
    if (body.browseId === "FEmusic_home") {
      const home = sections([carousel("Songs", [songRow("song0000001", "Glass Harbor", [ARTIST])]),
        carousel("Mixes", [tile(page("VLPLa", "PLAYLIST"), "A", [run("Nova Lane, Ida Crest")])])]);
      home.contents.singleColumnBrowseResultsRenderer.tabs[0].tabRenderer.content.sectionListRenderer.continuations
        = [{nextContinuationData: {continuation: "second"}}];
      return Object.assign(home, {responseContext: {visitorData: "visitor"}});
    }
    if (body.browseId === "FEmusic_explore") {
      return sections([carousel("Moods & genres", [mood], page("FEmusic_moods_and_genres", "UNKNOWN")),
        carousel("New albums", [tile(page("MPREb_tides", "ALBUM"), "Tides", [run("Album"), DOT, ARTIST])], page("FEmusic_new", "UNKNOWN"))]);
    }
    if (body.browseId === "FEmusic_charts") {
      assert.deepStrictEqual(body.formData, {selectedValues: ["DE"]});
      return sections([carousel("Top artists", [{musicResponsiveListItemRenderer: Object.assign(
        pageRow(page("UCartist", "ARTIST"), "Nova Lane", [run("1M subscribers")]).musicResponsiveListItemRenderer, {customIndexColumn: {}})}])]);
    }
    if (body.browseId === "FEmusic_moods_and_genres_category" && body.params === "abc") {
      return Object.assign(sections([{gridRenderer: {items: [tile(page("VLPLa", "PLAYLIST"), "A", [run("Playlist")])]}}]),
        {header: {musicHeaderRenderer: {title: words("Chill")}}});
    }
    return null;
  }});
  app.extension.initialize({region: "de"});
  const feed = plain(app.extension.getHomeFeed({layouts: ["moods"]}));
  assert.deepStrictEqual(feed.sections.map(item => [item.title, item.layout, item.ranked]), [
    ["Songs", "quick-picks", false], ["Mixes", "shelf", false], ["Second", "shelf", false],
    ["Moods & genres", "moods", false], ["New albums", "shelf", false], ["Top artists", "shelf", true]
  ]);
  const tileItem = feed.sections[3].items[0];
  assert.deepStrictEqual([tileItem.type, tileItem.color, tileItem.id], ["category", "#00ff00", "FEmusic_moods_and_genres_category?abc"]);
  assert.strictEqual(feed.sections[4].more, "FEmusic_new");
  const opened = plain(app.extension.getHomeFeed({section: tileItem.id}));
  assert.deepStrictEqual([opened.sections[0].title, opened.sections[0].items[0].id], ["Chill", "VLPLa"]);
  assert.strictEqual(app.extension.getHomeFeed({}).sections.some(item => item.layout === "moods"), false);
  assert.strictEqual(load(ID).extension.getHomeFeed({}).success, false);
});

test("related songs come from the radio of every seed in turn", () => {
  const app = open({
    search: () => SONGS,
    next: body => ({contents: body.playlistId === "RDAMVMseed0000001"
      ? [queued("seed0000001", "Seed", [ARTIST], "3:00"), queued("rel00000001", "One", [ARTIST], "3:00"), queued("rel00000002", "Two", [ARTIST], "3:00")]
      : [queued("rel00000003", "Three", [ARTIST], "3:00")]})
  });
  const found = plain(app.extension.getRelatedTracks([
    {id: "seed0000001", provider_id: ID}, {id: "x", name: "Glass Harbor", artists: "Nova Lane", duration_ms: 215000, provider_id: "other"}
  ], {limit: 3}));
  assert.deepStrictEqual(found.map(track => track.id), ["rel00000001", "rel00000003", "rel00000002"]);
});

test("links open songs, albums, playlists and artists", () => {
  const target = open({"navigation/resolve_url": body => body.url.endsWith("/@nova") && {endpoint: page("UC" + "a".repeat(22), "ARTIST")}}).part("linkTarget");
  const of = link => { const found = target(link); return found && found.type + " " + found.id; };
  assert.strictEqual(of("https://music.youtube.com/watch?v=song0000001&list=RDAMVM"), "track song0000001");
  assert.strictEqual(of("https://youtu.be/song0000001?si=x"), "track song0000001");
  assert.strictEqual(of("https://www.youtube.com/shorts/song0000001"), "track song0000001");
  assert.strictEqual(of("https://music.youtube.com/playlist?list=PLmix&si=x"), "playlist PLmix");
  assert.strictEqual(of("https://music.youtube.com/playlist?list=OLAK5uy_x"), "album OLAK5uy_x");
  assert.strictEqual(of("https://music.youtube.com/browse/MPREb_tides"), "album MPREb_tides");
  assert.strictEqual(of("https://music.youtube.com/@nova"), "artist UC" + "a".repeat(22));
  for (const link of ["https://youtube.com.example.invalid/watch?v=song0000001", "https://www.youtube.com/", "text", "https://youtu.be/"]) {
    assert.strictEqual(of(link), null, link);
  }
});

const EXPIRES = Math.floor(Date.now() / 1000) + 21600;
const AUDIO_URL = "https://r1.googlevideo.com/videoplayback?expire=" + EXPIRES + "&itag=";
const playable = (streaming, details) => ({
  playabilityStatus: {status: "OK"}, streamingData: Object.assign({expiresInSeconds: "21540"}, streaming),
  videoDetails: Object.assign({title: "Glass Harbor", author: "Nova Lane - Topic", lengthSeconds: "3"}, details)
});
const format = (itag, bitrate, more) => Object.assign({
  itag, mimeType: "audio/mp4; codecs=\"mp4a.40.2\"", averageBitrate: bitrate, url: AUDIO_URL + itag, contentLength: "1000",
  audioSampleRate: "22050", approxDurationMs: "3046"
}, more);
const FORMATS = {adaptiveFormats: [
  format(139, 48000), format(140, 129000), format(141, 256000, {isDrc: true}), format(142, 200000, {audioTrack: {audioIsDefault: false}}),
  format(251, 140000, {mimeType: "audio/webm; codecs=\"opus\""}), {itag: 137, mimeType: "video/mp4", url: AUDIO_URL + 137}
]};
const clientOf = init => init.headers["X-YouTube-Client-Name"];

test("a stream has everything the player needs", () => {
  const app = open({player: () => playable(FORMATS)});
  const stream = plain(app.extension.resolveStream("song0000001", "high", {containers: ["m4a", "webm", "hls"]}));
  assert.deepStrictEqual([stream.url, stream.protocol, stream.container, stream.codec, stream.bitrate, stream.sample_rate, stream.duration_ms],
    [AUDIO_URL + 140, "progressive", "m4a", "aac", 129000, 22050, 3046]);
  assert.deepStrictEqual([stream.expires_at, stream.range_bytes, stream.title, stream.artist, stream.quality],
    [EXPIRES * 1000, 1048576, "Glass Harbor", "Nova Lane", "AAC 129 kbps"]);
  assert(stream.headers["User-Agent"]);
  assert.strictEqual(app.extension.resolveStream("song0000001", "low", {}).url, AUDIO_URL + 139);
  // The second question was answered without asking the service again.
  assert.strictEqual(app.requests.length, 1);
  assert.throws(() => app.extension.resolveStream("254111945", "high", {}), /not found/);
});

test("opus is used only when the player takes it and nothing else is there", () => {
  const app = open({player: () => playable({adaptiveFormats: [FORMATS.adaptiveFormats[4]]})});
  assert.strictEqual(app.extension.resolveStream("song0000001", "high", {containers: ["m4a", "hls"]}), null);
  assert.strictEqual(app.extension.resolveStream("song0000001", "high", {containers: ["m4a", "webm"]}).container, "webm");
});

test("a refused client is followed by the next, a refused address by another client", () => {
  const app = open({player: (body, init) => clientOf(init) === "92"
    ? {playabilityStatus: {status: "LOGIN_REQUIRED", reason: "Sign in"}} : playable(FORMATS)});
  app.extension.resolveStream("song0000001", "high", {});
  assert.deepStrictEqual(app.requests.map(request => clientOf(request.init)), ["92", "5"]);
  app.extension.resolveStream("song0000001", "high", {forceRefresh: true});
  assert.deepStrictEqual(app.requests.slice(2).map(request => clientOf(request.init)), ["92", "101"]);
});

test("songs nobody may play say why", () => {
  const app = open({player: () => ({playabilityStatus: {status: "ERROR", reason: "This video is unavailable"}})});
  assert.throws(() => app.extension.resolveStream("song0000001", "high", {}), /not available on YouTube Music: This video/);
  assert.strictEqual(app.requests.length, 4);
  const live = open({player: () => playable(FORMATS, {isLive: true})});
  assert.throws(() => live.extension.resolveStream("song0000001", "high", {}), /live/);
  const busy = open({player: () => ({status: 429, headers: {"Retry-After": "30"}})});
  assert.throws(() => busy.extension.resolveStream("song0000001", "high", {}), /rate limit/);
  assert.strictEqual(busy.requests.length, 1);
});

const picture4 = (itag, height, more) => Object.assign({
  itag, mimeType: "video/mp4; codecs=\"avc1.4d401f\"", width: height * 16 / 9, height, averageBitrate: height * 1000,
  url: AUDIO_URL + itag, approxDurationMs: "251000"
}, more);
const CLIP_FORMATS = {adaptiveFormats: FORMATS.adaptiveFormats.concat(
  picture4(137, 1080), picture4(136, 720), picture4(134, 360), picture4(298, 720, {averageBitrate: 5000}),
  picture4(399, 720, {mimeType: "video/mp4; codecs=\"av01.0.08M.08\""}), picture4(247, 720, {mimeType: "video/webm; codecs=\"vp9\""})
)};
const OFFICIAL = VIDEO, UPLOAD = "MUSIC_VIDEO_TYPE_UGC";
const VIDEOS = sections([{musicShelfRenderer: {contents: [
  songRow("fanvideo001", "Glass Harbor", [ARTIST, DOT, run("3:35")], {kind: UPLOAD}),
  songRow("lyricvid001", "Glass Harbor (Official Lyric Video)", [ARTIST, DOT, run("3:35")], {kind: OFFICIAL}),
  songRow("livevideo01", "Glass Harbor (Live at the Pier)", [ARTIST, DOT, run("3:50")], {kind: OFFICIAL}),
  songRow("clipvideo01", "Nova Lane - Glass Harbor (Official Video)", [ARTIST, DOT, run("4:11")], {kind: OFFICIAL}),
  songRow("makingof001", "Glass Harbor (Behind The Scenes)", [ARTIST, DOT, run("4:11")], {kind: OFFICIAL}),
  songRow("othersong01", "Low Water", [ARTIST, DOT, run("3:35")], {kind: OFFICIAL}),
  songRow("teaservid01", "Glass Harbor", [ARTIST, DOT, run("0:30")], {kind: OFFICIAL})
]}}]);
const SONG = {name: "Glass Harbor", artists: "Nova Lane", album_name: "Tides", duration_ms: 215000};

test("the official video of a song comes with its picture and its sound", () => {
  const app = open({search: () => VIDEOS, player: () => playable(CLIP_FORMATS)});
  const clip = plain(app.extension.getMusicVideo(SONG, {}));
  assert.deepStrictEqual([clip.id, clip.title, clip.artist, clip.url, clip.protocol, clip.mime_type, clip.height, clip.duration_ms, clip.range_bytes, clip.expires_at],
    ["clipvideo01", "Nova Lane - Glass Harbor (Official Video)", "Nova Lane", AUDIO_URL + 136, "progressive", "video/mp4", 720, 251000, 1048576, EXPIRES * 1000]);
  assert.deepStrictEqual([clip.sound.url, clip.sound.container, clip.sound.protocol], [AUDIO_URL + 139, "m4a", "progressive"]);
  assert(clip.headers["User-Agent"]);
  const height = max_height => app.extension.getMusicVideo(SONG, {max_height}).height;
  assert.deepStrictEqual([height(1080), height(480), height(144)], [1080, 360, 360]);
  // The search and the addresses were asked for once.
  assert.strictEqual(app.requests.length, 2);
});

test("a video that did not fit is followed by the next, a known one is not searched for", () => {
  const app = open({search: () => VIDEOS, player: () => playable(CLIP_FORMATS)});
  const next = skip => app.extension.getMusicVideo(SONG, {skip});
  assert.strictEqual(next(["clipvideo01"]).id, "lyricvid001");
  assert.strictEqual(next(["clipvideo01", "lyricvid001"]), null);
  const known = open({player: () => playable(CLIP_FORMATS)});
  assert.strictEqual(known.extension.getMusicVideo(SONG, {id: "clipvideo01"}).title, "Glass Harbor");
  assert.strictEqual(known.requests.length, 1);
  assert.strictEqual(app.extension.getMusicVideo({name: "", artists: ""}, {}), null);
});

test("a video without a picture or that is gone is none, a refusal says why", () => {
  const only = answer => open({search: () => VIDEOS, player: answer});
  assert.strictEqual(only(() => playable(FORMATS)).extension.getMusicVideo(SONG, {}), null);
  const gone = only(() => ({playabilityStatus: {status: "ERROR", reason: "This video is unavailable"}}));
  assert.strictEqual(gone.extension.getMusicVideo(SONG, {}), null);
  const refused = only(() => ({playabilityStatus: {status: "LOGIN_REQUIRED", reason: "Sign in"}}));
  assert.throws(() => refused.extension.getMusicVideo(SONG, {}), /Sign in/);
  const busy = only(() => ({status: 429}));
  assert.throws(() => busy.extension.getMusicVideo(SONG, {}), /rate limit/);
});

test("a video without files is taken from its playlist", () => {
  const master = "https://manifest.googlevideo.com/api/manifest/hls_variant/x/file/index.m3u8";
  const variant = (height, codec) => "#EXT-X-STREAM-INF:BANDWIDTH=" + height * 1000 + ",CODECS=\"" + codec + ",mp4a.40.2\",RESOLUTION="
    + Math.round(height * 16 / 9) + "x" + height + ",AUDIO=\"234\"\nhttps://manifest.googlevideo.com/" + codec.slice(0, 4) + height + "\n";
  const app = open({search: () => VIDEOS, player: () => playable({hlsManifestUrl: master}), file: url => url === master && {
    status: 200, text: "#EXTM3U\n#EXT-X-MEDIA:URI=\"https://manifest.googlevideo.com/low\",TYPE=AUDIO,GROUP-ID=\"233\"\n"
      + variant(1080, "avc1.640028") + variant(720, "vp09.00.31.08") + variant(720, "avc1.4d401f") + variant(360, "avc1.4d401e")
  }});
  const clip = plain(app.extension.getMusicVideo(SONG, {}));
  assert.deepStrictEqual([clip.url, clip.protocol, clip.width, clip.height, clip.range_bytes, clip.sound.url, clip.sound.protocol],
    ["https://manifest.googlevideo.com/avc1720", "hls", 1280, 720, undefined, "https://manifest.googlevideo.com/low", "hls"]);
});

const fixture = name => fs.readFileSync(path.join(__dirname, "fixtures", name));
const CONTEXT = {preparedContext: {song: {id: "song0000001", name: "Glass Harbor", artists: "Nova Lane", album_name: "Tides"}}};

test("a download becomes an M4A file with the song's details", () => {
  const app = open({player: () => playable(FORMATS), file: url => url === AUDIO_URL + 140 && {status: 200, bytes: fixture("tone-fragmented.m4a")}});
  const percent = [];
  const result = plain(app.extension.download("song0000001", "high", "/s/Song.flac", value => percent.push(value), CONTEXT));
  assert.deepStrictEqual(result, {
    success: true, file_path: "/s/Song.m4a", audio_codec: "aac", sample_rate: 22050, duration_ms: 3046, title: "Glass Harbor",
    artist: "Nova Lane", album: "Tides", actual_extension: "m4a", output_extension: "m4a", actual_container: "m4a"
  });
  assert.deepStrictEqual(Array.from(app.files.keys()), ["/s/Song.m4a"]);
  assert.deepStrictEqual(percent, [100]);
});

test("a refused download address is asked for again once", () => {
  let refusals = 1;
  const app = open({player: () => playable(FORMATS), file: () => refusals-- > 0 ? {status: 403} : {status: 200, bytes: fixture("tone-fragmented.m4a")}});
  assert.strictEqual(app.extension.download("song0000001", "high", "/s/Song.m4a", null, CONTEXT).success, true);
  refusals = 9;
  const failed = plain(app.extension.download("song0000001", "high", "/s/Song.m4a", null, CONTEXT));
  assert.deepStrictEqual([failed.success, failed.error_type], [false, "network"]);
});

test("a song without files is taken from its audio playlist", () => {
  const master = "https://manifest.googlevideo.com/api/manifest/hls_variant/x/file/index.m3u8";
  const app = open({player: () => playable({hlsManifestUrl: master}), file: url => {
    if (url === master) {
      return {status: 200, text: "#EXTM3U\n#EXT-X-MEDIA:URI=\"https://manifest.googlevideo.com/low\",TYPE=AUDIO,GROUP-ID=\"233\"\n"
        + "#EXT-X-MEDIA:URI=\"https://manifest.googlevideo.com/high\",TYPE=AUDIO,GROUP-ID=\"234\"\n#EXT-X-STREAM-INF:BANDWIDTH=1\nvideo.m3u8\n"};
    }
    if (url === "https://manifest.googlevideo.com/high") {
      return {status: 200, text: "#EXTM3U\n" + "#EXTINF:1,\nhttps://r1.googlevideo.com/seg\n".repeat(3) + "#EXT-X-ENDLIST\n"};
    }
    return url.endsWith("/seg") && {status: 200, bytes: fixture("tone.aac")};
  }});
  const stream = plain(app.extension.resolveStream("song0000001", "high", {containers: ["m4a", "hls"]}));
  assert.deepStrictEqual([stream.url, stream.protocol], ["https://manifest.googlevideo.com/high", "hls"]);
  const result = plain(app.extension.download("song0000001", "high", "/s/Song.m4a", null, CONTEXT));
  assert.deepStrictEqual([result.success, result.sample_rate, result.file_path], [true, 22050, "/s/Song.m4a"]);
});

test("half a song is no song", () => {
  const app = open({player: () => playable(FORMATS, {lengthSeconds: "200"}), file: () => ({status: 200, bytes: fixture("tone-fragmented.m4a")})});
  const result = plain(app.extension.download("song0000001", "high", "/s/Song.m4a", null, CONTEXT));
  assert.strictEqual(result.success, false);
  assert.strictEqual(app.files.size, 0);
});

test("a song of another source is matched, its own is taken as it is", () => {
  const app = open({search: () => SONGS});
  const track = {name: "Glass Harbor", artists: "Nova Lane", duration_ms: 214000, provider_id: "other", id: "9"};
  const found = plain(app.extension.checkAvailability("", "Glass Harbor", "Nova Lane", {duration_ms: 214000, track}));
  assert.deepStrictEqual([found.available, found.track_id, found.title, found.prepared_context.song.id], [true, "song0000001", "Glass Harbor", "song0000001"]);
  const missing = plain(app.extension.checkAvailability("", "Other Song", "Nova Lane", {}));
  assert.strictEqual(missing.available, false);
  const own = open({});
  assert.strictEqual(own.extension.checkAvailability("", "x", "y", {track: {id: "song0000001", provider_id: ID, name: "x"}}).track_id, "song0000001");
  assert.strictEqual(own.requests.length, 0);
});

test("lyrics have line times when there are any and plain words otherwise", () => {
  const timed = {lyricsData: {timedLyricsData: [
    {lyricLine: "First line", cueRange: {startTimeMilliseconds: "1500", endTimeMilliseconds: "3000"}},
    {lyricLine: "Second line", cueRange: {startTimeMilliseconds: "3000", endTimeMilliseconds: "5000"}}
  ], sourceMessage: "Source: Words Inc"}};
  const handlers = {
    search: () => SONGS,
    next: () => ({tabs: [{tabRenderer: {title: "Lyrics", endpoint: page("MPLYt_x", "TRACK_LYRICS")}}]}),
    browse: body => body.context.client.clientName === "ANDROID_MUSIC" ? timed
      : {musicDescriptionShelfRenderer: {description: words("First line\nSecond line"), footer: words("Source: Words Inc")}}
  };
  const first = plain(open(handlers).extension.fetchLyrics("Glass Harbor", "Nova Lane", "", 215));
  assert.deepStrictEqual([first.syncType, first.provider, first.lines[1]], ["LINE_SYNCED", "Words Inc", {words: "Second line", startTimeMs: 3000, endTimeMs: 5000}]);
  timed.lyricsData.timedLyricsData = [];
  const second = plain(open(handlers).extension.fetchLyrics("Glass Harbor", "Nova Lane", "", 215));
  assert.deepStrictEqual([second.syncType, second.plainLyrics, second.lines], ["UNSYNCED", "First line\nSecond line", []]);
  handlers.next = () => ({tabs: []});
  assert.throws(() => open(handlers).extension.fetchLyrics("Glass Harbor", "Nova Lane", "", 215), /no lyrics found/);
});

test("the site's own player gets the songs by their ids", () => {
  const app = open({search: () => SONGS});
  const player = plain(app.extension.getWebPlayer());
  assert.strictEqual(player.address, "https://music.youtube.com/");
  assert.ok(player.sign_in.startsWith("https://accounts.google.com/"));
  assert.ok(player.script.includes("window.codaPlayer"));
  assert.deepStrictEqual(plain(app.extension.findWebPlayerSong({name: "x", id: "song0000007", provider_id: ID})), {id: "song0000007"});
  assert.strictEqual(app.requests.length, 0);
  const wanted = {name: "Glass Harbor", artists: "Nova Lane", duration_ms: 214000};
  assert.deepStrictEqual(plain(app.extension.findWebPlayerSong(wanted)), {id: "song0000001"});
  assert.strictEqual(app.extension.findWebPlayerSong({name: "Other Song", artists: "Nova Lane"}), null);
});
