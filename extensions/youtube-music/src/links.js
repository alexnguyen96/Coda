// Opens links of the web pages and the apps.

function readLink(link) {
  const match = /^https?:\/\/([^/?#]+)([^?#]*)(?:\?([^#]*))?/i.exec(clean(link));
  if (!match) return null;
  const host = match[1].toLowerCase().replace(/:\d+$/, "");
  if (!/(^|\.)youtube\.com$/.test(host) && host !== "youtu.be") return null;
  const fields = {};
  for (const pair of (match[3] || "").split("&")) {
    const cut = pair.indexOf("=");
    if (cut < 0) continue;
    try { fields[pair.slice(0, cut)] = decodeURIComponent(pair.slice(cut + 1).replace(/\+/g, " ")); }
    catch (_) { /* a damaged field is as good as none */ }
  }
  return {host, parts: match[2].split("/").filter(Boolean), fields};
}

function pageLink(id) {
  if (/^MPREb_/.test(id)) return {type: "album", id};
  if (/^VL/.test(id)) return {type: "playlist", id};
  if (/^UC[\w-]{20,}$/.test(id)) return {type: "artist", id};
  return null;
}

function linkTarget(link) {
  const url = readLink(link);
  if (!url) return null;
  const head = url.parts[0] || "", tail = url.parts[1] || "";
  const song = id => isSongId(id) ? {type: "track", id} : null;
  if (url.host === "youtu.be") return song(head);
  if (head === "watch" && url.fields.v) return song(url.fields.v);
  if (/^(shorts|embed|live|v)$/.test(head)) return song(tail);
  if ((head === "playlist" || head === "watch") && url.fields.list) {
    const list = url.fields.list;
    return {type: /^OLAK5uy_/.test(list) ? "album" : "playlist", id: list};
  }
  if (head === "browse" || head === "channel") return pageLink(tail);
  if (/^@/.test(head) || ((head === "c" || head === "user") && tail)) {
    const path = /^@/.test(head) ? head : head + "/" + tail;
    const page = pageOf(postMusic("navigation/resolve_url", {url: SITE + "/" + path}).endpoint);
    return page ? pageLink(page.id) : null;
  }
  return null;
}

function handleUrl(link) {
  const target = linkTarget(link);
  if (!target) return null;
  if (target.type === "track") {
    const track = getTrack(target.id);
    return {type: "track", id: track.id, name: track.name, cover_url: track.cover_url, track};
  }
  if (target.type === "artist") {
    const artist = getArtist(target.id);
    return {type: "artist", id: artist.id, name: artist.name, cover_url: artist.image_url, artist};
  }
  const album = target.type === "album" ? getAlbum(target.id) : getPlaylist(target.id);
  return {type: target.type, id: album.id, name: album.name, cover_url: album.cover_url, album, tracks: album.tracks};
}
