"use strict";
// Runs an extension's packaged script in Node with a stand-in for the app's
// host: scripted answers instead of the network and files in memory.

const {execFileSync} = require("child_process");
const path = require("path");
const vm = require("vm");

const PACKAGER = path.join(__dirname, "..", "..", "scripts", "package_extensions.py");
const scripts = {};
const tests = [];

function script(id) {
  if (!scripts[id]) {
    const whole = execFileSync(process.env.PYTHON || "python3", [PACKAGER, "--print", id], {encoding: "utf8"});
    // Without the enclosing function a test can also reach the parts inside.
    scripts[id] = whole.replace(/^\(function \(\) \{\n/, "").replace(/\}\)\(\);\s*$/, "");
  }
  return scripts[id];
}

// `answer(url, init)` gives {status, json | text, headers, url, bytes}; no
// answer counts as a missing page.
function load(id, answer, saved) {
  const requests = [], files = new Map(), stored = new Map(Object.entries(saved || {})), messages = [];
  const reply = (url, init) => {
    requests.push({url, init: init || {}});
    return Object.assign({status: 404, headers: {}}, answer && answer(url, init || {}));
  };
  const context = vm.createContext({
    fetch(url, init) {
      const found = reply(url, init);
      const text = found.json !== undefined ? JSON.stringify(found.json) : found.text || "";
      return {
        ok: found.status >= 200 && found.status < 300, status: found.status, url: found.url || url,
        headers: found.headers, error: found.error, text: () => text,
        json() { try { return JSON.parse(text); } catch (_) { return undefined; } }
      };
    },
    file: {
      download(url, target, options) {
        const found = reply(url, options);
        if (found.status !== 200) {
          return {success: false, error: "HTTP " + found.status, error_type: "network", http_status: found.status};
        }
        files.set(target, Buffer.from(found.bytes));
        return {success: true, path: target, size: found.bytes.length};
      },
      downloadSegments(segments, target, options) {
        const parts = segments.map(url => reply(url, options));
        const bad = parts.find(part => part.status !== 200);
        if (bad) return {success: false, error: "HTTP " + bad.status, error_type: "network", http_status: bad.status};
        files.set(target, Buffer.concat(parts.map(part => Buffer.from(part.bytes))));
        return {success: true, path: target, size: files.get(target).length};
      },
      exists: target => files.has(target),
      delete: target => ({success: files.delete(target)}),
      getSize: target => files.has(target) ? {success: true, size: files.get(target).length} : {success: false, error: "missing"},
      readBytes(target, options) {
        const bytes = files.get(target).slice(options.offset, options.offset + options.length);
        return {success: true, data: new Uint8Array(bytes).buffer, bytes_read: bytes.length};
      },
      writeBytes(target, data, options) {
        const old = options.append ? files.get(target) : Buffer.alloc(0);
        files.set(target, Buffer.concat([old, Buffer.from(data)]));
        return {success: true};
      }
    },
    storage: {
      get: (key, fallback) => stored.has(key) ? stored.get(key) : fallback,
      set: (key, value) => { stored.set(key, value); return true; },
      remove: key => stored.delete(key)
    },
    utils: {sleep() {}, isRequestCancelled: () => false, isDownloadCancelled: () => false},
    log: {info: text => messages.push(text), warn: text => messages.push(text)}
  });
  vm.runInContext("var extension; function registerExtension(value) { extension = value; }", context);
  vm.runInContext(script(id), context, {filename: id + ".js"});
  return {
    requests, files, stored, messages,
    extension: context.extension,
    // Reaches a function or constant inside the script.
    part: name => vm.runInContext("(" + name + ")", context)
  };
}

// Values made in the other context have other prototypes; compare their JSON.
const plain = value => JSON.parse(JSON.stringify(value));

function test(name, run) { tests.push({name, run}); }

function report() {
  let failed = 0;
  for (const entry of tests) {
    try { entry.run(); }
    catch (error) {
      failed++;
      console.error("FAILED " + entry.name + "\n" + (error.stack || error));
    }
  }
  console.log(tests.length - failed + " passed, " + failed + " failed");
  return failed ? 1 : 0;
}

module.exports = {load, plain, test, report};
