"use strict";
// node extensions/tests/run.js

require("./match_test");
require("./audio_test");
require("./youtube_music_test");
require("./youtube_music_player_test");
require("./soundcloud_test");

process.exitCode = require("./harness").report();
