// The site's own player, which the app can run unseen in place of the
// addresses of stream.js. The script that operates it is page/player.js.

const SIGN_IN = "https://accounts.google.com/ServiceLogin?" + queryString({
  service: "youtube", continue: "https://www.youtube.com/signin?" + queryString({action_handle_signin: "true", app: "desktop", next: SITE + "/"})
});

function getWebPlayer() {
  return {
    address: SITE + "/",
    sign_in: SIGN_IN,
    script: PLAYER_PAGE,
    blocked: [
      "youtube.com/api/stats/ads", "youtube.com/get_midroll_info", "youtube.com/pagead/", "youtube.com/pcs/activeview",
      "google.com/pagead/"
    ]
  };
}

function findWebPlayerSong(track) {
  if (at(track, "provider_id") === PROVIDER && isSongId(at(track, "id"))) return {id: track.id};
  const id = matchedId(track);
  return id ? {id} : null;
}
