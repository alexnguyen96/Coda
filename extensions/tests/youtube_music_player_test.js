"use strict";
// The script that operates the player of YouTube Music, in a page made of the
// few parts it touches.

const assert = require("assert");
const fs = require("fs");
const path = require("path");
const vm = require("vm");
const {test} = require("./harness");

const SCRIPT = fs.readFileSync(path.join(__dirname, "..", "youtube-music", "page", "player.js"), "utf8");
const A = "song0000001", B = "song0000002", OWN = "song0000009";
const ENDED = 0, PLAYING = 1, PAUSED = 2, WAITING = 3, CUED = 5;

class Page {
  constructor(options) {
    const given = options || {};
    this.kept = given.kept || new Map();
    this.done = [];
    this.timers = [];
    this.time = 100000;
    this.song = "";
    this.doing = CUED;
    this.position = 0;
    this.answer = {playabilityStatus: {status: "OK"}};
    this.advert = false;
    this.prompt = false;
    this.navigates = true;
    this.listeners = {};
    const page = this;
    const player = {
      classList: {contains: name => name === "ad-showing" && page.advert},
      getVideoData: () => ({video_id: page.song}),
      getPlayerState: () => page.doing,
      getPlayerResponse: () => page.answer,
      getCurrentTime: () => page.position,
      getDuration: () => page.song ? 200 : 0,
      playVideo() { page.done.push("play"); page.doing = PLAYING; },
      pauseVideo() { page.done.push("pause"); page.doing = PAUSED; },
      seekTo(seconds) { page.done.push("seek " + seconds); page.position = seconds; },
      unMute() {}, setVolume() {}, setPlaybackQualityRange() {}
    };
    this.app = {dispatchEvent(event) {
      const id = event.detail.endpoint.watchEndpoint.videoId;
      page.done.push(event.type + " " + id);
      if (page.navigates) page.plays(id);
    }};
    const document = {
      visibilityState: "visible",
      getElementById: () => page.hasPlayer ? player : null,
      querySelector: name => name === "ytmusic-app" ? page.app : name !== "ytmusic-you-there-renderer" || !page.prompt ? null : {
        getClientRects: () => [{}],
        querySelector: () => ({click() { page.done.push("still here"); page.prompt = false; }})
      },
      addEventListener: (name, call) => { page.listeners[name] = call; }
    };
    this.hasPlayer = true;
    const location = {
      pathname: given.path || "/", search: given.search || "",
      assign: address => page.done.push("load " + address)
    };
    this.location = location;
    this.document = document;
    class Response { json() {} }
    const context = vm.createContext({
      document, location, Response, URLSearchParams,
      sessionStorage: {
        getItem: key => page.kept.has(key) ? page.kept.get(key) : null,
        setItem: (key, value) => page.kept.set(key, value),
        removeItem: key => page.kept.delete(key)
      },
      CustomEvent: class { constructor(type, init) { this.type = type; this.detail = init.detail; } },
      ytcfg: {get: () => given.signedIn === true},
      setTimeout: (call, time) => page.timers.push({call, at: page.time + time}),
      clearTimeout: id => { if (id) page.timers[id - 1].call = () => {}; },
      setInterval: call => { page.tick = call; },
      Date: {now: () => page.time}
    });
    context.window = context.top = context;
    vm.runInContext(SCRIPT, context);
    this.context = context;
    this.player = context.codaPlayer;
  }

  plays(id) {
    this.song = id;
    this.position = 0;
    this.doing = PLAYING;
  }

  // The song has come this far.
  reaches(seconds) {
    this.position = seconds;
    this.listeners.timeupdate();
  }

  // Lets `time` pass and the page look after itself.
  pass(time) {
    this.time += time;
    for (const timer of this.timers.splice(0)) {
      if (timer.at <= this.time) timer.call();
      else this.timers.push(timer);
    }
    this.tick();
  }

  // What was done since the last time.
  take() { return this.done.splice(0); }
}

test("the player opens a song inside the site and tells how it goes", () => {
  const page = new Page();
  assert.deepStrictEqual([page.player.state().ready, page.player.state().signed_in, page.player.state().id], [true, false, ""]);
  page.player.open(A, {position_ms: 30000});
  const now = page.player.state();
  assert.deepStrictEqual(page.take(), ["pause", "yt-navigate " + A, "seek 30"]);
  assert.deepStrictEqual(
    [now.id, now.started, now.playing, now.position_ms, now.duration_ms, now.ended, now.problem],
    [A, true, true, 30000, 200000, false, undefined]
  );
  page.player.pause();
  assert.strictEqual(page.player.state().playing, false);
  page.player.seek(90000);
  page.player.play();
  assert.strictEqual(page.player.state().position_ms, 90000);
  assert.strictEqual(new Page({signedIn: true}).player.state().signed_in, true);
});

test("a song the site picks itself is stopped", () => {
  const page = new Page();
  page.plays(OWN);
  page.tick();
  assert.deepStrictEqual(page.take(), ["pause"]);
  page.player.open(A);
  page.reaches(199);
  page.take();
  page.plays(OWN);
  page.tick();
  assert.deepStrictEqual(page.take(), ["pause"]);
  assert.deepStrictEqual([page.player.state().id, page.player.state().ended], [A, true]);
  // Playing it again starts it from the beginning.
  page.player.play();
  assert.deepStrictEqual(page.take(), ["pause", "yt-navigate " + A]);
});

test("a song the site takes away comes back where it was, twice at most", () => {
  const page = new Page();
  page.player.open(A, {next: B});
  for (const position of [40, 60]) {
    page.reaches(position);
    page.take();
    page.plays(OWN);
    page.tick();
    page.tick();
    assert.deepStrictEqual(page.take(), ["pause", "yt-navigate " + A, "seek " + position]);
  }
  page.plays(OWN);
  page.tick();
  assert.strictEqual(page.player.state().id, B);
});

test("the next song starts just before the site would go on", () => {
  const page = new Page();
  page.player.open(A, {next: B});
  page.reaches(198);
  page.pass(2000);
  assert.strictEqual(page.player.state().id, A);
  page.reaches(199);
  page.reaches(199.3);
  page.position = 199.8;
  page.pass(900);
  assert.strictEqual(page.player.state().id, B);
  // Moved back in the last moment, the song goes on.
  page.player.next(A);
  page.reaches(199);
  page.player.seek(10000);
  page.pass(900);
  assert.deepStrictEqual([page.player.state().id, page.player.state().position_ms], [B, 10000]);
});

test("the next song follows by itself", () => {
  const page = new Page();
  page.player.open(A, {next: B});
  page.doing = ENDED;
  page.listeners.ended();
  assert.strictEqual(page.player.state().id, B);
  assert.strictEqual(page.player.state().started, true);
  page.player.next("");
  page.doing = ENDED;
  page.tick();
  assert.deepStrictEqual([page.player.state().id, page.player.state().ended], [B, true]);
});

test("a song that is paused before it starts stays silent", () => {
  const page = new Page();
  page.navigates = false;
  page.player.open(A);
  page.player.pause();
  page.plays(A);
  page.tick();
  assert.strictEqual(page.player.state().playing, false);
  page.player.play();
  assert.strictEqual(page.player.state().started, true);
});

test("a song the site does not open gets a page of its own", () => {
  const page = new Page();
  page.navigates = false;
  page.player.open(A, {position_ms: 5000, next: B});
  page.pass(4000);
  assert.deepStrictEqual(page.take(), ["pause", "yt-navigate " + A]);
  page.pass(2000);
  assert.deepStrictEqual(page.take(), ["load /watch?v=" + A]);
  // The new page knows what was asked for. The site may play another recording there.
  const next = new Page({kept: page.kept, path: "/watch", search: "?v=" + A});
  next.plays(OWN);
  next.tick();
  assert.deepStrictEqual(next.take(), ["seek 5"]);
  assert.strictEqual(next.player.state().id, A);
  next.reaches(200);
  next.location.search = "?v=" + OWN;
  next.doing = ENDED;
  next.tick();
  assert.strictEqual(next.player.state().id, B);
  assert.strictEqual(new Page({kept: page.kept}).player.state().id, "");
});

test("the site says why a song does not play", () => {
  const page = new Page();
  page.navigates = false;
  page.answer = {playabilityStatus: {status: "UNPLAYABLE"}, videoDetails: {videoId: OWN}};
  page.player.open(A);
  page.pass(3500);
  assert.strictEqual(page.player.state().problem, undefined);
  page.answer = {playabilityStatus: {status: "LOGIN_REQUIRED"}};
  assert.strictEqual(page.player.state().problem, "sign_in");
  page.answer = {playabilityStatus: {status: "UNPLAYABLE"}, videoDetails: {videoId: A}};
  assert.strictEqual(page.player.state().problem, "unavailable");
});

test("advertisements are taken out of the answers, and told of when one comes", () => {
  const page = new Page();
  const read = vm.runInContext("JSON.parse", page.context);
  const plain = value => JSON.parse(JSON.stringify(value));
  assert.deepStrictEqual(plain(read('{"adPlacements":[1],"adSlots":[2],"videoDetails":{"videoId":"x"}}')), {videoDetails: {videoId: "x"}});
  assert.deepStrictEqual(plain(read('[{"playerResponse":{"playerAds":[1],"a":2}}]')), [{playerResponse: {a: 2}}]);
  assert.strictEqual(read("null"), null);
  assert.throws(() => read("{"));
  vm.runInContext("ytInitialPlayerResponse = {adPlacements: [1], ok: true}", page.context);
  assert.deepStrictEqual(plain(page.context.ytInitialPlayerResponse), {ok: true});
  page.player.open(A);
  page.take();
  page.advert = true;
  page.song = "advert00001";
  assert.strictEqual(page.player.state().advert, true);
  assert.deepStrictEqual(page.take(), []);
});

test("only pressing play answers whether anybody still listens", () => {
  const page = new Page();
  page.player.open(A);
  page.doing = PAUSED;
  page.prompt = true;
  page.take();
  page.pass(1000);
  assert.deepStrictEqual(page.take(), []);
  page.player.play();
  assert.deepStrictEqual(page.take(), ["still here", "play"]);
});

test("a song the phone stops when the app is left goes on", () => {
  const page = new Page();
  page.player.open(A);
  page.document.visibilityState = "hidden";
  page.listeners.visibilitychange();
  page.doing = PAUSED;
  page.take();
  page.pass(400);
  assert.deepStrictEqual(page.take(), ["play"]);
  page.player.pause();
  page.take();
  page.pass(2000);
  assert.deepStrictEqual(page.take(), []);
});
