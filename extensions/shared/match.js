// Decides whether a catalogue entry is the wanted recording. Title, artist and
// length are scored; another version of the song is turned down outright.

const LENGTH_TOLERANCE_MS = 10000;
const STRANGER_TOLERANCE_MS = 3000;
const ACCEPTED_SCORE = 72;

// Words that name another version wherever they stand in a title.
const VERSION_WORDS = [
  ["remix", /\b(re ?mix(e[sd])?|rmx|bootleg|mash ?up|re ?work(ed)?|re ?fix|vip mix|dubstep|hardstyle|amapiano|phonk)\b/],
  ["cover", /\b(covered by|cover version|drum cover|guitar cover|piano cover|bass cover|violin cover|metal cover|rock cover|tribute( to| version)?|karaoke|in the style of|made famous by|originally performed|reaction|tutorial|lesson|how to play|parody|type beat)\b/],
  ["speed", /\b(sped ?up|speed(ed)? ?up|nightcore|daycore|slowed|chopped (and|n) screwed|super slow|ultra slowed)\b/],
  ["effect", /\b(8d|16d|32d|9d) ?(audio|music|version|sound)?\b|\bbass ?boosted\b/],
  ["instrumental", /\b(instrumental|backing track|off vocal|minus one)\b/],
  ["live", /\blive (at|from|in|on|version|session|sessions|performance|acoustic|concert|recording|video|bootleg|lounge)\b|\blive \d{2,4}\b|\bunplugged\b/]
];

// Words that name another version only next to the title: in brackets or
// behind a dash. "Live Forever" and "Cover Me" are plain titles.
const SIDE_WORDS = [
  ["remix", /\b(flip|vip|re ?edit|dub|club mix|house mix|dance mix|tik ?tok)\b/],
  ["cover", /\b(cover|covers|covering|version by|sung by|played by|performed by)\b/],
  ["speed", /\b(reverb|slow(er)?|fast(er)?|pitched)( |$)/],
  ["instrumental", /\b(inst|beat only|no vocals?)\b/],
  ["vocals", /\b(a ?cap+el+a|vocals? only|isolated vocals?)\b/],
  ["live", /\b(live|concert|tour|festival|rehearsal|soundcheck|session|sessions)\b/],
  ["acoustic", /\b(acoustic|stripped|unplugged)\b/],
  ["arrangement", /\b(piano|orchestral|orchestra|symphonic|strings?|lo ?fi|jazz|8 ?bit|music box|lullaby|choir|re ?imagined|chill|a ?minor|orgel) ?(version|mix|arrangement|edition|rendition)?$/],
  ["demo", /\b(demo|demos|rough mix|early version|work in progress|wip)\b/],
  ["alternate", /\b(alternat(e|ive) (take|version|mix|cut)|out ?take|take \d+)\b/],
  ["rerecorded", /\b(re ?record(ed|ing)|\w+ s version)\b/],
  ["part", /\b(preview|snippet|teaser|excerpt|short version|intro version|loop|looped|\d+ (hours?|min(ute)?s?))\b/],
  ["extended", /\b(extended|12 inch|long version)\b/]
];

// Remarks made only of these words leave the recording what it is.
const NEUTRAL_WORDS = new Set(("the a full new digital digitally official original album single radio video audio "
  + "music lyric lyrics visualizer visualiser hd hq 4k uhd mv m v explicit clean edited uncensored mono stereo "
  + "remaster remastered deluxe bonus track song version edit mix edition anniversary expanded out now free "
  + "download dl premiere high quality on screen clip officiel oficial and with").split(" "));

function isNeutral(text) {
  if (/^(prod|produced|from|taken from|premiere)\b/.test(text)) return true;
  return text.split(" ").every(word => NEUTRAL_WORDS.has(word) || /^(\d{4}|\d+(st|nd|rd|th))$/.test(word));
}

const PART_NUMBERS = {one: 1, two: 2, three: 3, four: 4, i: 1, ii: 2, iii: 3, iv: 4, v: 5, vi: 6};
const PART = /[\s,:]+(?:pt|part)\b\.?\s*(\d+|one|two|three|four|i{1,3}|iv|vi?)$/i;

const FEATURE = /\b(?:feat|ft|featuring)\b\.?\s+(.*)$/i;
const SIDE_FEATURE = /(?:^\s*with|\b(?:feat|ft|featuring)\b\.?)\s+(.*)$/i;

// Lower-case letters and digits of any script, single spaces, no accents.
function plain(value) {
  return String(value || "")
    .normalize("NFKD").replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[$]/g, "s")
    .replace(/&/g, " and ")
    .replace(/['\u2019\u2018`\u00b4]/g, " ")
    .replace(/[^\p{L}\p{M}\p{N}]+/gu, " ")
    .normalize("NFC")
    .trim();
}

function squeezed(value) { return plain(value).replace(/ /g, ""); }

// Splits "Song (Live at X) [feat. Y] - 2011 Remaster" into the name, the
// remarks beside it and the featured artists.
function splitTitle(title) {
  let rest = clean(title);
  const sides = [];
  const featured = [];
  const takeFeature = (text, pattern) => text.replace(pattern, (_, names) => {
    featured.push(names);
    return " ";
  });
  rest = rest.replace(/[([{\u3010\uff08]([^()[\]{}\u3010\u3011\uff08\uff09]*)[)\]}\u3011\uff09]/g, (whole, inner, offset) => {
    // A title may begin with brackets, as in "(I Can't Get No) Satisfaction".
    if (offset === 0 && !versionTags("", [inner]).size && !isNeutral(plain(inner))) return inner + " ";
    const text = takeFeature(inner, SIDE_FEATURE);
    if (plain(text)) sides.push(clean(text));
    return " ";
  });
  const parts = rest.split(/\s+[-\u2013\u2014|~]\s+|\s*\|\s*/)
    .map((part, index) => clean(takeFeature(part, index ? SIDE_FEATURE : FEATURE))).filter(Boolean);
  let name = parts.shift() || "";
  for (const part of parts) sides.push(part);
  if (!plain(name)) name = clean(title);
  // "Song ft. Someone Remix" hides the version behind the guest.
  for (const names of featured) {
    const last = /\b(remix|cover|live|acoustic|flip|demo|edit|instrumental|slowed|reverb)\s*$/i.exec(names);
    if (last) sides.push("guest " + last[1]);
  }
  const part = PART.exec(name);
  if (part) {
    name = name.slice(0, part.index);
    sides.push("part " + (PART_NUMBERS[part[1].toLowerCase()] || part[1]));
  }
  return {name, sides: sides.map(side => side.replace(/^(?:pt|part)\b\.?\s*(\w+)$/i,
    (_, number) => "part " + (PART_NUMBERS[number.toLowerCase()] || number))), featured};
}

function versionTags(name, sides) {
  const tags = new Set();
  const everywhere = [name].concat(sides).map(plain);
  for (const [tag, pattern] of VERSION_WORDS) if (everywhere.some(text => pattern.test(text))) tags.add(tag);
  for (const side of sides) {
    const text = plain(side);
    for (const [tag, pattern] of SIDE_WORDS) if (pattern.test(text)) tags.add(tag);
    // "(Someone Edit)" and "(Someone Mix)" are remixes; "(Radio Edit)" is not.
    if (/\b(edit|mix)$/.test(text) && !isNeutral(text)) tags.add("remix");
  }
  return tags;
}

function albumTags(album) {
  const text = plain(album);
  const tags = new Set();
  if (/\blive (at|from|in|on)\b|\blive$|\bunplugged\b|\blive \d{4}\b|\bin concert\b/.test(text)) tags.add("live");
  if (/\bkaraoke\b|\btribute\b|\bcovers?\b|\bmade famous\b/.test(text)) tags.add("cover");
  if (/\bremix(es|ed)?\b/.test(text)) tags.add("remix");
  if (/\binstrumentals?\b/.test(text)) tags.add("instrumental");
  if (/\bacoustic\b/.test(text)) tags.add("acoustic");
  return tags;
}

function artistNames(value) {
  const list = Array.isArray(value) ? value : [value];
  const names = [];
  for (const entry of list) {
    const whole = clean(String(entry || "")).replace(/\s+-\s+topic$/i, "");
    if (!whole) continue;
    names.push(whole);
    const parts = whole.split(/\s*(?:[,;/+\u2022\u00d7]|\s&\s|\band\b|\bfeat\b\.?|\bft\b\.?|\bfeaturing\b|\bwith\b|\bvs\b\.?|\sx\s)\s*/i).map(clean).filter(Boolean);
    if (parts.length > 1) names.push.apply(names, parts);
  }
  return names;
}

function pairOverlap(first, second) {
  const pairs = text => {
    const squeezedText = text.replace(/ /g, "");
    const result = new Map();
    for (let index = 0; index + 1 < squeezedText.length; index++) {
      const pair = squeezedText.slice(index, index + 2);
      result.set(pair, (result.get(pair) || 0) + 1);
    }
    return result;
  };
  const left = pairs(first), right = pairs(second);
  let shared = 0, total = 0;
  for (const count of left.values()) total += count;
  for (const [pair, count] of right) {
    total += count;
    shared += Math.min(count, left.get(pair) || 0);
  }
  return total ? 2 * shared / total : 0;
}

function similarity(first, second) {
  const left = plain(first), right = plain(second);
  // Titles made only of signs, such as "???".
  if (!left && !right) return clean(first) && clean(first) === clean(second) ? 1 : 0;
  if (!left || !right) return 0;
  if (left === right || left.replace(/ /g, "") === right.replace(/ /g, "")) return 1;
  // Articles and joining words are often left out.
  const bare = text => text.replace(/\b(the|a|an|and|n)\b/g, " ").replace(/\s+/g, "");
  if (bare(left) && bare(left) === bare(right)) return 0.97;
  return pairOverlap(left, right);
}

function digitsOf(value) { return (plain(value).match(/\d+/g) || []).map(Number).sort().join(" "); }

// Numbers tell "Part 1" from "Part 2"; years of a remaster do not count.
function sameNumbers(wanted, offered) {
  const numbers = parts => digitsOf([parts.name].concat(
    parts.sides.filter(side => !isNeutral(plain(side)))).join(" "));
  return numbers(wanted) === numbers(offered);
}

// The words of `text` that `other` does not have.
function extraWords(text, other) {
  const known = new Set(plain(other).split(" "));
  return plain(text).split(" ").filter(word => !known.has(word)).join(" ");
}

// 1 for the same artist, 0 for a stranger.
function artistSimilarity(wanted, offered) {
  const wantedNames = artistNames(wanted), offeredNames = artistNames(offered);
  if (!wantedNames.length || !offeredNames.length) return 0;
  // The first name is the main artist; a guest alone is a weaker sign.
  let best = 0;
  wantedNames.forEach((name, index) => {
    const main = index === 0 || (index === 1 && wantedNames.length > 1 && wantedNames[0] !== name && plain(wantedNames[0]).startsWith(plain(name)));
    const left = squeezed(name);
    for (const other of offeredNames) {
      const right = squeezed(other);
      let score = similarity(name, other);
      if (left.length >= 4 && right.length > left.length && right.includes(left)
          && /^(the|official|real|iam|its|this|)$/.test(right.slice(0, right.indexOf(left)))
          && /^(official|music|band|vevo|hq|tv|channel|topic|records|)$/.test(right.slice(right.indexOf(left) + left.length))) score = Math.max(score, 0.95);
      if (score < 0.72) score = 0;
      best = Math.max(best, main ? score : score * 0.85);
    }
  });
  return best;
}

function differentScripts(first, second) {
  const latin = value => /[a-z]/.test(plain(value));
  const other = value => /[^\u0000-\u024f]/.test(plain(value));
  return (latin(first) && !other(first) && other(second) && !latin(second))
    || (latin(second) && !other(second) && other(first) && !latin(first));
}

// The ways a title such as "Artist - Song (Official Audio)" can be read.
function titleReadings(title, artist) {
  const readings = [{title, artist, fromTitle: false}];
  const match = /^(.+?)\s*(?:\s[-\u2013\u2014|~:]\s|:\s|\s\|\s*)(.+)$/.exec(clean(title));
  if (match) {
    readings.push({title: match[2], artist: match[1], fromTitle: true});
    readings.push({title: match[1], artist: match[2], fromTitle: true});
  }
  const quoted = /^(.+?)\s*["\u201c\u300c](.+?)["\u201d\u300d]\s*(.*)$/.exec(clean(title));
  if (quoted) readings.push({title: quoted[2] + (quoted[3] ? " (" + quoted[3].replace(/[()[\]]/g, " ") + ")" : ""), artist: quoted[1], fromTitle: true});
  return readings;
}

function sameIsrc(first, second) {
  const code = value => String(value || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  const left = code(first), right = code(second);
  if (left.length !== 12 || right.length !== 12) return undefined;
  return left === right;
}

// Compares one candidate {title, artists, album, duration_ms, isrc, explicit,
// remarks} with the wanted song of the same shape. A `stranger` is an upload
// of somebody else: it has to agree in everything that can be compared.
function compareSongs(wanted, offered) {
  const reject = reason => ({score: 0, accepted: false, reason});
  const wantedLength = positive(wanted.duration_ms), offeredLength = positive(offered.duration_ms);
  const gap = wantedLength && offeredLength ? Math.abs(wantedLength - offeredLength) : -1;
  if (gap > (offered.stranger ? STRANGER_TOLERANCE_MS : LENGTH_TOLERANCE_MS)) return reject("length differs");
  const isrc = sameIsrc(wanted.isrc, offered.isrc);
  if (isrc) return {score: 100, accepted: true, reason: "same ISRC", gap};
  if (isrc === false && offered.stranger) return reject("another recording");

  const want = splitTitle(wanted.title), offer = splitTitle(offered.title);
  // "Song Live" names a version without brackets; the words that only one of
  // the two titles has are read like a remark.
  const wantTags = versionTags(want.name, want.sides.concat(extraWords(want.name, offer.name)));
  const offerTags = versionTags(offer.name, offer.sides.concat(extraWords(offer.name, want.name), offered.remarks || []));
  const allowed = albumTags(wanted.album);
  for (const tag of albumTags(offered.album)) if (!allowed.has(tag)) offerTags.add(tag);
  for (const tag of offerTags) if (!wantTags.has(tag) && !allowed.has(tag)) return reject("another version: " + tag);
  for (const tag of wantTags) if (!offerTags.has(tag)) return reject("not the wanted version: " + tag);
  if (!sameNumbers(want, offer)) return reject("another part");

  const name = similarity(want.name, offer.name);
  if (name < 0.8) return reject("another title");
  const artist = artistSimilarity(wanted.artists, offered.artists);
  let artistPoints = artist;
  if (artist < 0.7) {
    // The same name in another script cannot be compared, so the title and
    // the length have to carry the decision.
    const foreign = differentScripts(artistNames(wanted.artists)[0], artistNames(offered.artists)[0]);
    if (!foreign || name < 0.97 || gap < 0 || gap > 2500) return reject("another artist");
    artistPoints = 0.7;
  }

  // Remarks nobody explained: the same on both sides is a good sign, one
  // that only the candidate has is a small warning.
  const remarks = parts => parts.sides.map(plain).filter(side => side && !isNeutral(side));
  const wantRemarks = remarks(want), offerRemarks = remarks(offer);
  const odd = offerRemarks.filter(side => !wantRemarks.some(other => similarity(side, other) > 0.8)).length
    + wantRemarks.filter(side => !offerRemarks.some(other => similarity(side, other) > 0.8)).length;

  if (offered.stranger && (odd || name < 0.95 || gap < 0)) return reject("not surely the same recording");

  let score = 45 * name + 30 * artistPoints + (gap < 0 ? 15 : 25 * (1 - gap / LENGTH_TOLERANCE_MS));
  score -= Math.min(odd, 3) * 5;
  if (isrc === false) score -= 2;
  if (wanted.album && offered.album && similarity(wanted.album, offered.album) > 0.85) score += 4;
  if (wanted.explicit !== undefined && offered.explicit !== undefined && wanted.explicit !== offered.explicit) score -= 3;
  return {score: Math.max(0, Math.min(99, score)), accepted: score >= ACCEPTED_SCORE, reason: score >= ACCEPTED_SCORE ? "matched" : "too different", gap};
}

// The best of `candidates`; each may add {bonus} for a preferred upload. Null
// when none is the wanted song.
function bestMatch(wanted, candidates) {
  let best = null;
  let closest = "";
  const name = splitTitle(wanted.title).name;
  for (const candidate of candidates) {
    const result = compareSongs(wanted, candidate);
    if (!result.accepted) {
      // Only an upload with the same title says something about the song.
      if (!closest && similarity(name, splitTitle(candidate.title).name) >= 0.8) closest = ": " + result.reason;
      continue;
    }
    const total = result.score + (candidate.bonus || 0);
    if (!best || total > best.total) best = {candidate, total, score: result.score, reason: result.reason};
  }
  return best || {candidate: null, total: 0, score: 0, reason: candidates.length ? "no matching song" + closest : "no results"};
}

// What the app asks for, from the arguments of checkAvailability.
function wantedSong(isrc, name, artist, options) {
  const track = at(options, "track") || {};
  return {
    isrc: clean(isrc) || clean(track.isrc),
    title: clean(name) || clean(track.name),
    artists: clean(artist) || clean(track.artists),
    album: clean(track.album_name),
    duration_ms: positive(at(options, "duration_ms")) || positive(track.duration_ms),
    explicit: track.explicit === true ? true : undefined
  };
}

// Search texts for a song, the most exact first.
function searchTexts(wanted) {
  const parts = splitTitle(wanted.title);
  const main = artistNames(wanted.artists);
  const lead = main.length > 1 ? main[1] : main[0] || "";
  const bare = parts.name.replace(/[^\p{L}\p{M}\p{N}'\s-]+/gu, " ");
  return uniqueBy([
    clean(wanted.artists + " " + wanted.title),
    clean(lead + " " + bare + " " + parts.sides.filter(side => !isNeutral(plain(side))).join(" "))
  ], plain);
}
