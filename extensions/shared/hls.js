// Reads HLS playlists: the audio renditions of a master playlist and the
// segments of a media playlist.

function hlsAttributes(text) {
  const result = {};
  const pattern = /([A-Z0-9-]+)=("[^"]*"|[^,]*)/g;
  let match;
  while ((match = pattern.exec(text))) result[match[1]] = match[2].replace(/^"|"$/g, "");
  return result;
}

function resolveUrl(address, base) {
  if (/^https?:\/\//i.test(address)) return address;
  const origin = /^(https?:\/\/[^/?#]+)([^?#]*)/i.exec(base);
  if (!origin) return address;
  if (address.startsWith("//")) return origin[1].split("//")[0] + address;
  if (address.startsWith("/")) return origin[1] + address;
  return origin[1] + origin[2].slice(0, origin[2].lastIndexOf("/") + 1) + address;
}

function isMasterPlaylist(text) { return /^#EXT-X-(STREAM-INF|MEDIA):/m.test(text); }

// The audio-only renditions of a master playlist.
function readMasterPlaylist(text, base) {
  const audio = [];
  for (const line of text.split(/\r?\n/)) {
    if (!line.startsWith("#EXT-X-MEDIA:")) continue;
    const fields = hlsAttributes(line.slice(13));
    if (fields.TYPE !== "AUDIO" || !fields.URI) continue;
    audio.push({
      url: resolveUrl(fields.URI, base),
      group: fields["GROUP-ID"] || "",
      name: fields.NAME || "",
      preferred: fields.DEFAULT === "YES"
    });
  }
  return audio;
}

// The pictures of a master playlist in the format every phone can decode.
function readVideoPlaylists(text, base) {
  const videos = [];
  let fields = null;
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (line.startsWith("#EXT-X-STREAM-INF:")) fields = hlsAttributes(line.slice(18));
    else if (line && !line.startsWith("#")) {
      const size = fields && /^(\d+)x(\d+)$/.exec(fields.RESOLUTION || "");
      if (size && /\bavc1/.test(fields.CODECS || "")) {
        videos.push({
          url: resolveUrl(line, base), width: Number(size[1]), height: Number(size[2]),
          bitrate: positive(fields["AVERAGE-BANDWIDTH"]) || positive(fields.BANDWIDTH)
        });
      }
      fields = null;
    }
  }
  return videos;
}

function readMediaPlaylist(text, base) {
  if (!/^\s*#EXTM3U/.test(text)) throw failure("unknown", "the playlist is not readable");
  const result = {init: "", segments: [], durationMs: 0, complete: false, encrypted: false, ranged: false};
  let length = 0;
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (!line) continue;
    if (line.startsWith("#EXTINF:")) length = parseFloat(line.slice(8)) || 0;
    else if (line.startsWith("#EXT-X-MAP:")) {
      const fields = hlsAttributes(line.slice(11));
      result.init = resolveUrl(fields.URI || "", base);
      if (fields.BYTERANGE) result.ranged = true;
    } else if (line.startsWith("#EXT-X-KEY:") || line.startsWith("#EXT-X-SESSION-KEY:")) {
      if (hlsAttributes(line.slice(line.indexOf(":") + 1)).METHOD !== "NONE") result.encrypted = true;
    } else if (line.startsWith("#EXT-X-BYTERANGE")) result.ranged = true;
    else if (line.startsWith("#EXT-X-ENDLIST")) result.complete = true;
    else if (!line.startsWith("#")) {
      result.segments.push(resolveUrl(line, base));
      result.durationMs += length * 1000;
      length = 0;
    }
  }
  result.durationMs = Math.round(result.durationMs);
  return result;
}

// A media playlist that can be joined into one file, or an error.
function requireWholePlaylist(playlist, source) {
  if (playlist.encrypted) throw failure("unavailable", source + " only offers a protected stream of this song");
  if (playlist.ranged || !playlist.complete || !playlist.segments.length) {
    throw failure("unavailable", source + " sent an incomplete playlist");
  }
  return playlist;
}
