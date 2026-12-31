// Runs in the pages of music.youtube.com, before their own scripts, while the
// app plays with the site's own player. The app operates it by
// `window.codaPlayer`, see docs/extension_web_player.md.
(() => {
  "use strict";
  if (window.codaPlayer || window !== window.top) return;

  // What the app asked for. It outlasts the page, as a song can need a new one.
  const KEPT = "codaPlayer";
  const PATIENCE = 5000;
  // `heard` is how far it has come, `lost` how often the site took it away.
  const wish = {id: "", next: "", position: 0, plays: false, started: false, ended: false, since: 0, heard: 0, lost: 0};
  const parse = JSON.parse;
  try {
    if (location.pathname === "/watch") Object.assign(wish, parse(sessionStorage.getItem(KEPT)));
    else sessionStorage.removeItem(KEPT);
  } catch (_) { /* Then there was no wish. */ }
  const keep = () => {
    try { sessionStorage.setItem(KEPT, JSON.stringify(wish)); } catch (_) { /* It holds for this page. */ }
  };

  // Advertisements are named beside the song they come with.
  const ADVERTS = ["adPlacements", "adSlots", "playerAds", "adBreakHeartbeatParams"];
  const isThing = value => value !== null && typeof value === "object";
  const strip = value => {
    const answers = Array.isArray(value) ? value : [value];
    for (const answer of answers) {
      for (const part of [answer, isThing(answer) && answer.playerResponse]) {
        if (!isThing(part)) continue;
        for (const name of ADVERTS) {
          try { delete part[name]; } catch (_) { /* It is silent then. */ }
        }
      }
    }
    return value;
  };
  JSON.parse = function () { return strip(parse.apply(this, arguments)); };
  const json = Response.prototype.json;
  Response.prototype.json = function () { return json.apply(this, arguments).then(strip); };
  let first;
  Object.defineProperty(window, "ytInitialPlayerResponse", {
    configurable: true, get: () => first, set: value => { first = strip(value); }
  });

  // The player of the site, once it has one.
  const ENDED = 0, PLAYING = 1, PAUSED = 2, WAITING = 3;
  const find = () => {
    const player = document.getElementById("movie_player");
    return player && typeof player.getPlayerState === "function" ? player : null;
  };
  const songOn = player => (player.getVideoData() || {}).video_id || "";
  const showsAdvert = player => player.classList.contains("ad-showing");
  const setting = name => {
    try { return window.ytcfg.get(name); } catch (_) { return undefined; }
  };
  // The site plays some songs in another recording, and keeps the address.
  const isWished = song => !!song && (
    song === wish.id || new URLSearchParams(location.search).get("v") === wish.id
  );

  let late = 0, ending = 0;
  function start(id, position) {
    Object.assign(wish, {
      id, next: "", position, plays: true, started: false, ended: false, since: Date.now(), heard: position, lost: 0
    });
    keep();
    clearTimeout(late);
    clearTimeout(ending);
    ending = 0;
    const player = find();
    if (player && songOn(player) === id && !showsAdvert(player)) {
      wish.position = 0;
      player.seekTo(position / 1000, true);
      player.playVideo();
      return;
    }
    if (player) player.pauseVideo();
    const load = () => location.assign("/watch?v=" + encodeURIComponent(id));
    const app = document.querySelector("ytmusic-app");
    if (!app) return load();
    // As a tap on a song in the site does it, without loading a page.
    app.dispatchEvent(new CustomEvent("yt-navigate", {
      bubbles: true, composed: true,
      detail: {endpoint: {
        watchEndpoint: {videoId: id}, commandMetadata: {webCommandMetadata: {url: "/watch?v=" + encodeURIComponent(id)}}
      }}
    }));
    late = setTimeout(() => {
      const now = find();
      if (wish.id === id && !wish.started && !(now && isWished(songOn(now)))) load();
    }, PATIENCE);
  }

  function finish(player) {
    if (wish.next && wish.plays) return start(wish.next, 0);
    wish.ended = true;
    keep();
    player.pauseVideo();
  }

  const left = player => (Number(player.getDuration()) || 0) - (Number(player.getCurrentTime()) || 0);

  // At the end of a song the site goes on too, and would take away the next
  // one. So that starts a moment earlier.
  function follow() {
    const player = find();
    if (!player || showsAdvert(player) || !wish.started || wish.ended || !isWished(songOn(player))) return;
    wish.heard = (Number(player.getCurrentTime()) || 0) * 1000;
    const rest = left(player);
    if (ending || !wish.next || !(rest > 0 && rest < 1.5)) return;
    const id = wish.id;
    ending = setTimeout(() => {
      ending = 0;
      const now = find();
      if (now && wish.id === id && wish.next && wish.plays && isWished(songOn(now)) && left(now) < 0.5) start(wish.next, 0);
    }, Math.max(0, rest * 1000 - 200));
  }

  // The site went to another song: because this one was over, or in between.
  function leave(player) {
    const length = wish.length || 0;
    if (!wish.plays || wish.lost >= 2 || !length || length - wish.heard < 3000) return finish(player);
    const {next, heard, lost} = wish;
    start(wish.id, heard);
    Object.assign(wish, {next, lost: lost + 1});
    keep();
  }

  // Nobody sees the picture, and the sound is the same with the smallest.
  function begin(player) {
    wish.started = true;
    try {
      if (wish.position > 0) player.seekTo(wish.position / 1000, true);
      player.unMute();
      player.setVolume(100);
      player.setPlaybackQualityRange("tiny", "tiny");
    } catch (_) { /* The song plays all the same. */ }
    wish.position = 0;
    wish.length = (Number(player.getDuration()) || 0) * 1000;
    keep();
  }

  // Keeps the player to the song that was asked for: the site goes on with
  // songs of its own choice.
  function tend() {
    const player = find();
    if (!player || showsAdvert(player)) return;
    const state = player.getPlayerState(), busy = state === PLAYING || state === WAITING;
    if (!wish.id || !isWished(songOn(player))) {
      if (wish.started && !wish.ended) leave(player);
      else if (busy) player.pauseVideo();
      return;
    }
    if (wish.ended) {
      if (busy) player.pauseVideo();
    } else if (!wish.plays) {
      if (state === PLAYING) player.pauseVideo();
    } else if (!wish.started) {
      if (state === PLAYING) begin(player);
      else if (state !== WAITING && state !== ENDED) player.playVideo();
    } else if (state === ENDED) {
      finish(player);
    }
  }

  // Why the song does not play.
  function problem(player) {
    if (!wish.id || wish.started) return undefined;
    const answer = typeof player.getPlayerResponse === "function" && player.getPlayerResponse() || {};
    const status = (answer.playabilityStatus || {}).status;
    if (!status || status === "OK") return undefined;
    // The answer may still be the one about the song before.
    const about = (answer.videoDetails || {}).videoId;
    if (about ? about !== wish.id : Date.now() - wish.since < 3000) return undefined;
    return status === "LOGIN_REQUIRED" ? "sign_in" : "unavailable";
  }

  function state() {
    tend();
    const player = find();
    const signedIn = setting("LOGGED_IN");
    const now = {
      ready: signedIn !== undefined && !!document.querySelector("ytmusic-app"),
      signed_in: signedIn === true, id: wish.id, started: wish.started, ended: wish.ended
    };
    if (!player) return now;
    const doing = player.getPlayerState();
    return Object.assign(now, {
      playing: doing === PLAYING, waiting: doing === WAITING, advert: showsAdvert(player),
      position_ms: Math.round((Number(player.getCurrentTime()) || 0) * 1000),
      duration_ms: Math.round((Number(player.getDuration()) || 0) * 1000),
      problem: problem(player)
    });
  }

  // The site asks whether anybody still listens. Whoever presses play does.
  function answerPrompt() {
    const prompt = document.querySelector("ytmusic-you-there-renderer");
    const button = prompt && prompt.getClientRects().length > 0 && prompt.querySelector("[dialog-confirm] button");
    if (button) button.click();
  }

  const told = act => function () {
    act.apply(null, arguments);
    return state();
  };
  window.codaPlayer = {
    state,
    open: told((id, options) => {
      start(String(id), Number(options && options.position_ms) || 0);
      wish.next = String(options && options.next || "");
      keep();
    }),
    next: told(id => { wish.next = String(id || ""); keep(); }),
    play: told(() => {
      if (!wish.id) return;
      if (wish.ended) return start(wish.id, 0);
      wish.plays = true;
      keep();
      answerPrompt();
      const player = find();
      if (player) player.playVideo();
    }),
    pause: told(() => {
      wish.plays = false;
      keep();
      const player = find();
      if (player) player.pauseVideo();
    }),
    seek: told(position => {
      const player = find();
      if (wish.started && player) player.seekTo(position / 1000, true);
      else wish.position = position;
      keep();
    })
  };

  for (const event of ["playing", "pause", "ended", "loadedmetadata"]) document.addEventListener(event, tend, true);
  document.addEventListener("timeupdate", follow, true);
  setInterval(tend, 1000);
  // A phone stops the picture of an app that is left, and the sound with it.
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState !== "hidden") return;
    for (const time of [300, 1500]) {
      setTimeout(() => {
        const now = find();
        if (wish.plays && wish.started && !wish.ended && now && now.getPlayerState() === PAUSED) now.playVideo();
      }, time);
    }
  });
})();
