// The home feed and the pages its "more" buttons and mood tiles open.

function sectionId(page) { return page.id + (page.params ? "?" + page.params : ""); }

function homeItem(entry) {
  const type = entry.item_type;
  return Object.assign(compact({
    description: entry.description,
    cover_url: entry.cover_url,
    explicit: entry.explicit,
    album_id: entry.album_id,
    album_name: entry.album_name,
    release_date: entry.release_date,
    duration_ms: entry.duration_ms
  }), {
    id: entry.id, uri: PROVIDER + "/" + type + "/" + entry.id, type, name: entry.name,
    artists: entry.artists || "", provider_id: PROVIDER
  });
}

function moodItem(button) {
  const page = pageOf(button.clickCommand), name = runText(button.buttonText);
  if (!page || !name) return null;
  const item = {
    id: sectionId(page), uri: PROVIDER + "/category/" + sectionId(page), type: "category",
    name, artists: "", provider_id: PROVIDER
  };
  const color = at(button, "solid", "leftStripeColor");
  if (typeof color === "number") item.color = "#" + (color & 0xffffff).toString(16).padStart(6, "0");
  return item;
}

function sectionOf(shelf) {
  const header = shelfHeader(shelf), title = runText(header.title);
  const moods = collect(shelf, "musicNavigationButtonRenderer").map(moodItem).filter(item => item && item.color);
  const rows = collect(shelf, "musicResponsiveListItemRenderer");
  const items = moods.length ? moods : uniqueBy(rows.map(listEntry).concat(tilesOf(shelf)).filter(Boolean),
    entry => entry.item_type + entry.id).map(homeItem);
  if (!items.length) return null;
  const songs = !moods.length && items.every(item => item.type === "track");
  const section = {
    uri: PROVIDER + "/section/" + plain(title).replace(/ /g, "-"), title,
    layout: moods.length ? "moods" : songs && rows.length ? "quick-picks" : "shelf",
    ranked: rows.some(row => row.customIndexColumn), items
  };
  const more = moreOf(shelf);
  // Playlists behind a "more" button open as sections too.
  if (more && !/ARTIST/.test(more.kind)) section.more = sectionId(more);
  return section;
}

function sectionsOf(page) {
  const shelves = [];
  (function visit(node) {
    if (Array.isArray(node)) node.forEach(visit);
    else if (node && typeof node === "object") {
      for (const key of Object.keys(node)) {
        if (key === "musicCarouselShelfRenderer" || key === "gridRenderer" || key === "musicShelfRenderer"
            || key === "musicPlaylistShelfRenderer") shelves.push(node[key]);
        else if (node[key] && typeof node[key] === "object") visit(node[key]);
      }
    }
  })(at(page, "contents") || page);
  return shelves.map(sectionOf).filter(Boolean);
}

function homePage(id, params) {
  try { return browse(id, params); }
  catch (error) {
    if (isCancelled()) throw error;
    logInfo(id + " is not available: " + error.message);
    return null;
  }
}

function openSection(id) {
  const cut = id.indexOf("?");
  const pageId = cut < 0 ? id : id.slice(0, cut), params = cut < 0 ? "" : id.slice(cut + 1);
  const page = browse(pageId, params);
  const sections = sectionsOf(page);
  const title = runText(at(collect(page, "musicHeaderRenderer")[0], "title")) || runText(pageHeader(page).title);
  for (const section of sections) {
    section.title = section.title || title;
    if (section.layout !== "moods") section.layout = "shelf";
    // A list that opened from this very button has nothing more to show.
    if (section.more === id) delete section.more;
  }
  return sections;
}

function getHomeFeed(options) {
  try {
    const wanted = clean(at(options, "section"));
    if (wanted) {
      const sections = openSection(wanted);
      return sections.length ? {success: true, sections} : {success: false, error: "This page is empty"};
    }
    const first = browse("FEmusic_home");
    let sections = sectionsOf(first);
    const token = continuationOf(collect(first, "sectionListRenderer")[0]);
    if (token) {
      try { sections = sections.concat(sectionsOf(at(browseMore(token), "continuationContents"))); }
      catch (error) {
        if (isCancelled()) throw error;
        logInfo("more of the home page is not available: " + error.message);
      }
    }
    const moods = (at(options, "layouts") || []).indexOf("moods") >= 0;
    sections = sections.concat(sectionsOf(homePage("FEmusic_explore")), sectionsOf(homePage("FEmusic_charts")))
      .filter(section => section.title && (moods || section.layout !== "moods"));
    sections = uniqueBy(sections, section => section.uri);
    return sections.length ? {success: true, sections} : {success: false, error: "The home page is empty"};
  } catch (error) {
    return {success: false, error: error.message};
  }
}
