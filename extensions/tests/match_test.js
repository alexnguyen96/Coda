"use strict";
const assert = require("assert");
const {load, test} = require("./harness");

const compare = load("soundcloud").part("compareSongs");
const best = load("soundcloud").part("bestMatch");
const texts = load("soundcloud").part("searchTexts");
const readings = load("soundcloud").part("titleReadings");

const song = (title, artists, seconds, more) => Object.assign({title, artists, duration_ms: seconds * 1000}, more);
const wanted = song("Glass Harbor", "Nova Lane, Ida Crest", 215, {album: "Tides"});
const accepted = (offered, asked) => compare(asked || wanted, offered).accepted;

test("the same song is accepted however its guests and remarks are written", () => {
  for (const title of [
    "Glass Harbor", "Glass Harbor (feat. Ida Crest)", "GLASS HARBOR [Official Audio]", "Glass Harbor - 2011 Remaster",
    "Glass Harbor (Radio Edit)", "Glass Harbor ft. Ida Crest", "Glass Harbor (Official Video) [HD]", "Glass Harbour"
  ]) assert(accepted(song(title, "Nova Lane", 216)), title);
});

test("other versions are turned down unless they are wanted", () => {
  for (const remark of [
    "(Live at the Pier)", "- Live", "(Someone Remix)", "(Someone Edit)", "(Someone Flip)", "[sped up]", "(slowed + reverb)",
    "(Nightcore)", "(Cover)", "(Piano Version)", "(Instrumental)", "(Acoustic)", "(Demo)", "(8D Audio)", "(Karaoke Version)",
    "(Nova's Version)", "(1 hour loop)", "(Extended Mix)", "(A Cappella)", "ft. Ida Crest Remix", "live", "cover"
  ]) {
    const title = "Glass Harbor " + remark;
    assert(!accepted(song(title, "Nova Lane", 215)), title);
    assert(accepted(song(title, "Nova Lane", 215), song(title, "Nova Lane", 215)), title + " as wanted");
    assert(!accepted(song("Glass Harbor", "Nova Lane", 215), song(title, "Nova Lane", 215)), title + " is not the plain song");
  }
});

test("words of a title are no remark", () => {
  for (const title of ["Live Forever", "Cover Me", "Remix the World", "Demo Man", "With You", "Fast Car", "Edit"]) {
    assert(accepted(song(title, "Nova Lane", 200), song(title, "Nova Lane", 200)), title);
  }
  assert(!accepted(song("With You", "Nova Lane", 200), song("Without You", "Nova Lane", 200)));
});

test("an album names a live recording that the title does not", () => {
  const live = song("Glass Harbor", "Nova Lane", 215, {album: "Live at the Pier"});
  assert(!accepted(live));
  assert(accepted(live, live));
});

test("length, artist, title and part number have to agree", () => {
  assert(accepted(song("Glass Harbor", "Nova Lane", 224)));
  assert(!accepted(song("Glass Harbor", "Nova Lane", 226)));
  assert(!accepted(song("Glass Harbor", "Someone Else", 215)));
  assert(!accepted(song("Glass Garden", "Nova Lane", 215)));
  const part = number => song("Voyage, Pt. " + number, "Nova Lane", 215);
  assert(accepted(part("II"), part("2")));
  assert(!accepted(part(1), part(2)));
});

test("an equal ISRC decides unless the length is off", () => {
  const code = {isrc: "QZABC2400001"};
  const asked = song("Glass Harbor", "Nova Lane", 215, code);
  assert.strictEqual(compare(asked, song("Another spelling", "N. Lane", 216, code)).score, 100);
  assert(!accepted(song("Glass Harbor", "Nova Lane", 30, code), asked));
});

test("a name in another script needs the same title and length", () => {
  const asked = song("Lemon", "\u7c73\u6d25\u7384\u5e2b", 255);
  assert(accepted(song("Lemon", "Kenshi Yonezu", 256), asked));
  assert(!accepted(song("Lemon", "Kenshi Yonezu", 261), asked));
  assert(!accepted(song("Lemon Tree", "Kenshi Yonezu", 255), asked));
});

test("uploads of strangers have to agree in everything", () => {
  const stranger = {stranger: true};
  assert(accepted(song("Glass Harbor", "Nova Lane", 214, stranger)));
  assert(!accepted(song("Glass Harbor", "Nova Lane", 219, stranger)));
  assert(!accepted(song("Glass Harbor (Some & Other)", "Nova Lane", 215, stranger)));
  const codes = [Object.assign({isrc: "QZABC2400001"}), Object.assign({isrc: "QZXYZ2400009"}, stranger)];
  assert(!accepted(song("Glass Harbor", "Nova Lane", 215, codes[1]), song("Glass Harbor", "Nova Lane", 215, codes[0])));
});

test("the closest and preferred candidate wins", () => {
  const list = [song("Glass Harbor", "Nova Lane", 222), song("Glass Harbor", "Nova Lane", 215), song("Glass Harbor (Live)", "Nova Lane", 215)];
  assert.strictEqual(best(wanted, list).candidate, list[1]);
  list[0].bonus = 20;
  assert.strictEqual(best(wanted, list).candidate, list[0]);
  assert.strictEqual(best(wanted, [list[2]]).candidate, null);
  assert(/another version/.test(best(wanted, [list[2]]).reason));
  assert.strictEqual(best(wanted, []).reason, "no results");
});

test("titles that name the artist are read both ways", () => {
  const found = readings("Nova Lane - Glass Harbor (Official Audio)", "uploader");
  assert(found.some(item => item.artist === "Nova Lane" && item.title === "Glass Harbor (Official Audio)"));
  assert(readings("Glass Harbor | Nova Lane", "x").some(item => item.artist === "Nova Lane" && item.title === "Glass Harbor"));
});

test("search texts go from exact to simple", () => {
  const found = Array.from(texts(song("Glass Harbor (feat. Ida Crest) - 2011 Remaster", "Nova Lane, Ida Crest", 215)));
  assert.deepStrictEqual(found, ["Nova Lane, Ida Crest Glass Harbor (feat. Ida Crest) - 2011 Remaster", "Nova Lane Glass Harbor"]);
});
