// Small helpers every source uses. The host calls block, so nothing here is
// asynchronous.

// Follows a path of keys; undefined as soon as one step is missing.
function at(value) {
  for (let index = 1; index < arguments.length; index++) {
    if (value === null || value === undefined) return undefined;
    value = value[arguments[index]];
  }
  return value === null ? undefined : value;
}

function clean(value) {
  return typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";
}

function positive(value) {
  const number = Number(value);
  return Number.isFinite(number) && number > 0 ? Math.round(number) : 0;
}

// Drops empty fields, so the host sees only what the source stated.
function compact(fields) {
  const result = {};
  for (const key of Object.keys(fields)) {
    const value = fields[key];
    if (value === undefined || value === null || value === "" || value === 0 || value === false) continue;
    result[key] = value;
  }
  return result;
}

function chunksOf(list, size) {
  const result = [];
  for (let index = 0; index < list.length; index += size) result.push(list.slice(index, index + size));
  return result;
}

function uniqueBy(list, key) {
  const seen = new Set();
  return list.filter(item => {
    const value = key(item);
    if (!value || seen.has(value)) return false;
    seen.add(value);
    return true;
  });
}

// "3:05" or "1:02:03" in milliseconds; 0 for anything else.
function clockMs(value) {
  const text = clean(value);
  if (!/^\d{1,3}(:\d{2}){1,2}$/.test(text)) return 0;
  return text.split(":").reduce((total, part) => total * 60 + Number(part), 0) * 1000;
}

function queryString(fields) {
  return Object.keys(fields)
    .filter(key => fields[key] !== undefined && fields[key] !== null && fields[key] !== "")
    .map(key => encodeURIComponent(key) + "=" + encodeURIComponent(String(fields[key])))
    .join("&");
}

function logInfo(message) { log.info(message); }

// An error with the kind the host reports for a failed download.
function failure(kind, message, retryAfter) {
  const error = new Error(message);
  error.kind = kind;
  if (retryAfter) error.retryAfter = retryAfter;
  return error;
}

function isCancelled() { return utils.isRequestCancelled() || utils.isDownloadCancelled(); }

function stopIfCancelled() {
  if (isCancelled()) throw failure("cancelled", "download cancelled");
}

function headerValue(headers, name) {
  for (const key of Object.keys(headers || {})) {
    if (key.toLowerCase() !== name) continue;
    const value = headers[key];
    return String(Array.isArray(value) ? value[0] : value);
  }
  return "";
}

// One request, repeated once when the connection or the server failed. The
// caller sees every other status.
function send(url, init) {
  let response;
  for (let attempt = 0; attempt < 2; attempt++) {
    stopIfCancelled();
    response = fetch(url, init);
    if (response.status !== 0 && response.status < 500) break;
    if (attempt === 0) utils.sleep(400);
  }
  return response;
}

// The JSON body of a successful response, or an error with its kind. The host
// reads the kind of a thrown error from its words, so each names it.
function readJson(response, source) {
  const status = response.status;
  if (status === 0) throw failure("network", "network error: " + source + " could not be reached " + clean(String(response.error || "")));
  if (status === 404 || status === 410) throw failure("not_found", "not found on " + source);
  if (status === 429) {
    throw failure("rate_limited", source + " rate limit reached", positive(headerValue(response.headers, "retry-after")) || 60);
  }
  if (!response.ok) throw status >= 500
    ? failure("network", "network error: " + source + " answered with HTTP " + status)
    : failure("unknown", source + " answered with HTTP " + status);
  const value = response.json();
  if (value === undefined || value === null) throw failure("unknown", source + " sent an unreadable answer");
  return value;
}

// A cache for answers that stay valid while the extension is loaded.
function memo(limit) {
  const values = new Map();
  return {
    get(key) {
      const entry = values.get(key);
      if (!entry) return undefined;
      if (entry.until <= Date.now()) { values.delete(key); return undefined; }
      return entry.value;
    },
    set(key, value, lifetimeMs) {
      values.delete(key);
      values.set(key, {value, until: Date.now() + lifetimeMs});
      if (values.size > limit) values.delete(values.keys().next().value);
      return value;
    },
    remove(key) { values.delete(key); }
  };
}

// The path of the finished file next to the one the host planned.
function withExtension(path, extension) {
  const cut = path.lastIndexOf("/") + 1;
  const name = path.slice(cut);
  const dot = name.lastIndexOf(".");
  return path.slice(0, cut) + (dot > 0 ? name.slice(0, dot) : name) + "." + extension;
}

// What download() returns for an error, in the host's words.
function downloadFailure(error) {
  const result = {
    success: false,
    error_type: error && error.kind || "unknown",
    error_message: error && error.message || String(error)
  };
  if (error && error.retryAfter) result.retry_after_seconds = error.retryAfter;
  return result;
}

// Turns a failed host transfer into an error. `refused` is set when the media
// address itself was turned down, which a fresh address can cure.
function transferFailure(result, source) {
  const status = Number(result.http_status) || 0;
  const error = failure(
    clean(result.error_type) || "network",
    source + " download failed: " + (clean(result.error) || "HTTP " + status),
    positive(result.retry_after_seconds));
  error.refused = status === 401 || status === 403 || status === 404 || status === 410;
  return error;
}
