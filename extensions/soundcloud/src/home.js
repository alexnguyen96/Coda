// The home feed: the lists the start page shows to everybody.

function homeEntry(entry) {
  const type = entry.item_type;
  return Object.assign(compact({
    description: entry.description, cover_url: entry.cover_url, explicit: entry.explicit,
    album_name: entry.album_name, release_date: entry.release_date, duration_ms: entry.duration_ms
  }), {
    id: entry.id, uri: PROVIDER + "/" + type + "/" + entry.id, type, name: entry.name,
    artists: entry.artists, provider_id: PROVIDER
  });
}

function selectionSection(selection) {
  const items = (at(selection, "items", "collection") || []).map(item => {
    if (!item || !item.id) return null;
    if (item.kind === "user") return userEntry(item);
    if (item.kind === "track") return isSong(item) ? songEntry(item) : null;
    return setEntry(item, item.is_album ? "album" : "playlist");
  }).filter(entry => entry && entry.name);
  if (!items.length || !clean(selection.title)) return null;
  return {
    uri: PROVIDER + "/section/" + encodeId(selection.urn || selection.id), title: clean(selection.title),
    layout: "shelf", items: uniqueBy(items, entry => entry.item_type + entry.id).map(homeEntry)
  };
}

function getHomeFeed(options) {
  try {
    const wanted = clean(at(options, "section"));
    if (wanted) return {success: false, error: "This page is not available"};
    const sections = pagedList("/mixed-selections", {}, 20).map(selectionSection).filter(Boolean);
    const trending = optionalPart(() => api("/charts", {
      kind: "trending", genre: "soundcloud:genres:all-music", limit: 30
    }).collection || []).map(item => at(item, "track")).filter(isSong).map(songEntry).map(homeEntry);
    if (trending.length) {
      sections.unshift({
        uri: PROVIDER + "/section/trending", title: "Trending", layout: "quick-picks", ranked: true, items: trending
      });
    }
    return sections.length ? {success: true, sections} : {success: false, error: "The home page is empty"};
  } catch (error) {
    return {success: false, error: error.message};
  }
}
