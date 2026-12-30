// Opens links of the web pages and the short links of the apps.

function pageAddress(link) {
  const match = /^https?:\/\/([^/?#]+)(\/[^?#]*)?/i.exec(clean(link));
  if (!match) return "";
  const host = match[1].toLowerCase().replace(/:\d+$/, ""), path = match[2] || "/";
  if (host === "on.soundcloud.com") {
    // The short address answers with the page it stands for.
    const response = send("https://on.soundcloud.com" + path, {headers: {"User-Agent": WEB_AGENT}});
    const target = clean(response.url);
    return response.status && /^https:\/\/(www\.|m\.)?soundcloud\.com\//.test(target) ? pageAddress(target) : "";
  }
  return /^(www\.|m\.)?soundcloud\.com$/.test(host) && path.length > 1 ? SITE + path.replace(/\/+$/, "") : "";
}

const collectionPage = (type, album) =>
  ({type, id: album.id, name: album.name, cover_url: album.cover_url, album, tracks: album.tracks});

function artistPage(id) {
  const artist = getArtist(id);
  return {type: "artist", id: artist.id, name: artist.name, cover_url: artist.image_url, artist};
}

function handleUrl(link) {
  const address = pageAddress(link);
  if (!address) return null;
  const station = /\/discover\/sets\/([\w:-]+)$/.exec(address);
  if (station) return collectionPage("playlist", getPlaylist(encodeId("soundcloud:system-playlists:" + station[1])));
  const tab = /^(https:\/\/soundcloud\.com\/[\w-]+)\/(tracks|popular-tracks|albums|sets|reposts|likes)$/.exec(address);
  const found = api("/resolve", {url: tab ? tab[1] : address});
  if (found.kind === "track") {
    const track = songEntry(found);
    return {type: "track", id: track.id, name: track.name, cover_url: track.cover_url, track};
  }
  if (found.kind === "user") {
    const id = String(found.id);
    if (tab && /tracks$/.test(tab[2])) return collectionPage("playlist", getPlaylist("uploads~" + id));
    if (tab && tab[2] === "likes") return collectionPage("playlist", getPlaylist("likes~" + id));
    return artistPage(id);
  }
  if (found.kind === "playlist" || found.kind === "system-playlist") {
    const page = setPage(found);
    return collectionPage(page.item_type, page);
  }
  return null;
}
