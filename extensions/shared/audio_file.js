// Finishes a downloaded stream on disk.

function openSource(path) {
  const size = file.getSize(path);
  if (!size.success) throw failure("unknown", "the downloaded file cannot be read");
  return {
    size: size.size,
    read(offset, length) {
      const parts = [];
      // The host caps one read; a large index may need several.
      while (length > 0) {
        const step = file.readBytes(path, {offset, length: Math.min(length, 8 << 20), encoding: "bytes"});
        if (!step.success || !step.bytes_read) throw failure("unknown", "the downloaded file cannot be read: " + clean(step.error));
        parts.push(new Uint8Array(step.data));
        offset += step.bytes_read;
        length -= step.bytes_read;
      }
      return parts.length === 1 ? parts[0] : joinBytes(parts);
    }
  };
}

function openSink(path) {
  let first = true;
  return bytes => {
    const result = file.writeBytes(path, bytes, first ? {truncate: true} : {append: true});
    if (!result.success) throw failure("unknown", "the song cannot be saved: " + clean(result.error));
    first = false;
  };
}

function startsWithAacFrames(source) {
  const head = source.read(0, Math.min(16, source.size));
  return (head[0] === 0x49 && head[1] === 0x44 && head[2] === 0x33) || (head[0] === 0xff && (head[1] & 0xf6) === 0xf0);
}

// Turns the joined stream at `raw` into an ordinary M4A file at `target`.
function finishAudioFile(raw, target) {
  try {
    const source = openSource(raw);
    if (source.size < 1024) throw failure("network", "the download is empty");
    return (startsWithAacFrames(source) ? wrapAacFrames : flattenFragments)(source, openSink(target));
  } catch (error) {
    file.delete(target);
    throw error;
  } finally {
    file.delete(raw);
  }
}

// A length that is clearly shorter than the song means that parts are missing
// or that the source only handed out a preview.
function requireWholeSong(durationMs, expectedMs) {
  if (expectedMs && durationMs < expectedMs - 5000 && durationMs < expectedMs * 0.95) {
    throw failure("unavailable", "only a part of the song was available");
  }
}
