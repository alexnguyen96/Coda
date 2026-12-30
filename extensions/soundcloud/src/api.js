// Requests to the interface behind the web player.

const PROVIDER = "soundcloud";
const SOURCE = "SoundCloud";
const SITE = "https://soundcloud.com";
const API = "https://api-v2.soundcloud.com";
const WEB_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36";
const CLIENT_ID_KEY = "client_id";
const CLIENT_ID_LIFETIME_MS = 12 * 60 * 60 * 1000;

let clientId = "";

function loadText(url) {
  const response = send(url, {headers: {"User-Agent": WEB_AGENT}});
  if (response.status === 0 || response.status >= 500) {
    throw failure("network", "network error: " + SOURCE + " could not be reached");
  }
  return response.ok ? response.text() : "";
}

function idIn(text) { return (/client_id\s*[:=]\s*"([A-Za-z0-9]{20,64})"/.exec(text) || [])[1] || ""; }

// The web player's own id, read from the scripts of its start page.
function findClientId() {
  const page = loadText(SITE + "/");
  const scripts = [];
  const pattern = /<script[^>]+src="(https:\/\/[a-z0-9-]+\.sndcdn\.com\/[^"]+\.js)"/g;
  let match;
  while ((match = pattern.exec(page))) scripts.push(match[1]);
  // It is in one of the last scripts.
  for (const url of scripts.reverse()) {
    const id = idIn(loadText(url));
    if (id) return id;
  }
  const inline = /"hydratable"\s*:\s*"apiClient"\s*,\s*"data"\s*:\s*\{\s*"id"\s*:\s*"([A-Za-z0-9]{20,64})"/.exec(page);
  if (inline) return inline[1];
  throw failure("unavailable", SOURCE + " changed its web player; no access id was found");
}

function currentClientId(renew) {
  if (!renew) {
    if (clientId) return clientId;
    const saved = storage.get(CLIENT_ID_KEY, null);
    const age = Date.now() - Number(at(saved, "at"));
    if (saved && clean(saved.id) && age >= 0 && age < CLIENT_ID_LIFETIME_MS) return (clientId = saved.id);
  }
  clientId = findClientId();
  storage.set(CLIENT_ID_KEY, {id: clientId, at: Date.now()});
  return clientId;
}

// One request with the access id; a refused id is replaced once.
function getJson(url, fields) {
  const request = renew => {
    const query = queryString(Object.assign({}, fields, {client_id: currentClientId(renew)}));
    return send(url + (url.indexOf("?") < 0 ? "?" : "&") + query, {
      headers: {"User-Agent": WEB_AGENT, "Origin": SITE, "Referer": SITE + "/", "Accept": "application/json"}
    });
  };
  const known = clientId;
  let response = request(false);
  if (response.status === 401 || (response.status === 403 && known)) response = request(true);
  return readJson(response, SOURCE);
}

function api(path, fields) { return getJson(API + path, fields); }

// The entries of a list that comes in pages, up to `limit`.
function pagedList(path, fields, limit) {
  const entries = [];
  let page = api(path, Object.assign({limit: Math.min(limit, 200), linked_partitioning: 1}, fields));
  for (;;) {
    const found = page.collection || [];
    entries.push.apply(entries, found);
    const next = clean(page.next_href);
    if (!found.length || entries.length >= limit || !next.startsWith(API + "/")) break;
    stopIfCancelled();
    page = getJson(next, {});
  }
  return entries.slice(0, limit);
}
