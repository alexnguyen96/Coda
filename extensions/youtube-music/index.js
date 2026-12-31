(function () {
"use strict";
//#include ../shared/base.js
//#include ../shared/match.js
//#include ../shared/hls.js
//#include ../shared/mp4.js
//#include ../shared/adts.js
//#include ../shared/audio_file.js
//#include src/api.js
//#include src/nodes.js
//#include src/songs.js
//#include src/catalog.js
//#include src/home.js
//#include src/stream.js
//#include src/clips.js
//#text PLAYER_PAGE page/player.js
//#include src/web_player.js
//#include src/lyrics.js
//#include src/links.js

registerExtension({
  initialize,
  searchTracks,
  customSearch,
  getTrack,
  enrichTrack,
  getAlbum,
  getPlaylist,
  getArtist,
  getRelatedTracks,
  getMusicVideo,
  getWebPlayer,
  findWebPlayerSong,
  getHomeFeed,
  handleUrl,
  fetchLyrics,
  checkAvailability,
  resolveStream,
  download
});
})();
