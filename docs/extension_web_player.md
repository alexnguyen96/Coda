# The web player of a service

An extension can let the app play with the web player of its service. The app
runs the website unseen on the phone, and the extension brings the script that
operates it. The songs come from the website, as they would in a browser, so
this works where the extension finds no address of its own for a song.

It is offered on Android and iOS. The person chooses it as *This phone* among
the devices of the output button, and the whole queue plays there: a song from
elsewhere is looked for at the service, and one it does not have is skipped.

## Manifest

```json
{
  "type": ["metadata_provider"],
  "capabilities": {"webPlayer": true},
  "permissions": {"network": ["play.example.com"]}
}
```

`permissions.network` must include the host of the website. The page of the
extension says that it operates the service's own player.

## `getWebPlayer()`

```json
{
  "address": "https://play.example.com/",
  "sign_in": "https://accounts.example.com/login?continue=https://play.example.com/",
  "script": "...",
  "blocked": ["play.example.com/ads/", "stats.example.com"]
}
```

- `address` is the website, over `https`. It opens as in a desktop browser.
- `sign_in` is where the service takes a sign-in, when it has one. It is shown
  to a person who is not signed in, who can also go on as a guest. Each
  extension has a sign-in of its own, which it never sees.
- `script` runs on every page of the website before its own scripts, and defines
  `window.codaPlayer`. It cannot use the functions of the extension.
- `blocked` lists what the website may not load: a host with all below it, or a
  part of one, such as `example.com/ads/`. The usual hosts of advertisements are
  blocked anyway.

The call has 15 seconds, and the answer up to 512 KB.

## `findWebPlayerSong(track)`

Returns `{id}` with the id the script takes, or `null` when the service does not
have the song. It has 20 seconds. `track` has `name` and `artists` and, when
known, `isrc` and `duration_ms`. A song from an extension also has its `id`
there and `provider_id`, the name of that extension.

## `window.codaPlayer`

Every function returns the state right after what it did. The app asks for the
state about once a second, and more often near the end of a song.

| Function | What it does |
| --- | --- |
| `state()` | Only returns the state |
| `open(id, {position_ms, next})` | Plays a song, from `position_ms`. `next` is the song after it, or `""` |
| `next(id)` | Names another next song, `""` for none |
| `play()`, `pause()` | Go on and pause |
| `seek(ms)` | Moves in the song |

| State | Meaning |
| --- | --- |
| `ready` | The website is loaded and takes songs |
| `signed_in` | Someone is signed in |
| `id` | The song it was asked for last, or the next one once it went on to it |
| `started` | That song has been heard |
| `ended` | It is over, and there was no next one |
| `playing`, `waiting` | It plays; it would, but still loads |
| `position_ms`, `duration_ms` | Of that song |
| `advert` | An advertisement plays. The app makes the page silent meanwhile |
| `problem` | Why the song does not start: `sign_in` when it takes an account, or any other word |

- Go on to the `next` song without waiting to be asked, so that there is no gap.
- Websites play on with songs of their own choice. Stop those: only what `open`
  and `next` named may be heard.
- A script starts anew with each page. Keep what was asked for in
  `sessionStorage` when a song needs a page of its own. While no page has
  `codaPlayer` for 20 seconds, the app gives up.
- Give the state at once. A returned Promise is not awaited.

Coda's own extension for YouTube Music is an example: `src/web_player.js` and
`page/player.js` in `extensions/youtube-music`. A line `//#text NAME page/file.js`
in `index.js` puts a file into the package as a text constant.
