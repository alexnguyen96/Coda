# Pages, menus and playback events

An extension can add to the app beside songs: blocks on the app's own pages, a
page of its own, a sign-in on a website, and code that runs when something
plays. It answers with data, and the app draws it in its own style. Nothing here
can change the app's own rows, and an extension that fails shows nothing.

Every call runs beside the searches of the extension, in a copy of it that may
be a new one. Keep what has to last in `storage`.

## Manifest

```json
{
  "type": ["metadata_provider"],
  "capabilities": {
    "surfaces": ["home", "search", "song", "menu", "player"],
    "playbackEvents": true,
    "page": true,
    "webSignIn": true
  },
  "permissions": {"network": ["api.example.com", "img.example.com"]}
}
```

At least one of the existing types is still required. List only what the
extension has. The person sees each of these on the page of the extension.

| Capability | Calls | Time |
| --- | --- | --- |
| `surfaces` | `getBlocks(surface, context)`, `onBlockTap(action, surface, context)` | 15 s, 20 s |
| `playbackEvents` | `onPlaybackEvent(event)` | 10 s |
| `page` | `getPage()`, `onPageMessage(message)` | 15 s, 20 s |
| `webSignIn` | `onSignIn(result)` | 20 s |

Calls are synchronous: a returned Promise is not awaited.

## `getBlocks(surface, context)`

Returns a list of blocks, one block, or `null` for none.

| `surface` | Where it shows | `context` |
| --- | --- | --- |
| `home` | A section of Home, which the person can move or hide | `{}` |
| `search` | Under the results, or behind a button beside them | `{query}` |
| `song` | The credits of a song, and its menu | a song |
| `menu` | *Extensions* in the menu of a song, album, playlist or artist | a song or collection |
| `player` | *Extensions* in the menu of the song that plays | a song |

A song or collection has `kind` (`track`, `album`, `playlist`, `artist`, and in
the player also `radio`, `episode` and `book`), `id`, `provider_id`, `name`,
`artists` and, when known, `album_name`, `isrc` and `duration_ms`. The `id`
belongs to the extension `provider_id`. Both are empty for songs from files.

Home asks again after an hour, a search once the words rest for a moment.

| `type` | Fields |
| --- | --- |
| `section` | `title`, `subtitle`, `blocks` (no section inside) |
| `card` | `title`, `subtitle`, `image`, and `open` or `action` |
| `tracks`, `albums`, `playlists`, `artists` | `title`, `items` |
| `button` | `label`, `icon`, and `open` or `action` |
| `text` | `text`, `style`: `title`, `body` or `caption` |
| `image` | `image`, `ratio` (width by height, 0.5 to 3), and `open` or `action` |

- `items` and `open` have `id` and `name`, and what is known of `artists`,
  `album_name`, `cover_url`, `duration_ms` and `isrc`, as the results of
  `customSearch`. An `open` also has its `item_type` (`track`, `album`,
  `playlist` or `artist`). A song plays, the rest opens its page.
- `action` is a name of up to 64 letters, digits and `_ . : -`. A tap calls
  `onBlockTap` with it.
- `icon` is one of `add album artist bookmark chart check download edit
  favorite headphones info language link lyrics music open play playlist queue
  radio refresh repeat search settings share shuffle star timer tune volume`.
- Images are `https` addresses.
- 10 blocks, 12 in a section and 50 items are shown. Longer texts are cut, and a
  block the app does not know is left out.

## What an answer can do

`onBlockTap`, `onPlaybackEvent`, `onPageMessage`, `onSignIn` and the action of a
setting may return an object with any of these:

| Field | Effect |
| --- | --- |
| `message` | A short note |
| `refresh` | A surface, or a list of them, to ask for blocks again |
| `player` | `play`, `pause`, `next`, `previous`, or `{"command": "seek", "position_ms": 1000}` |
| `play_next`, `add_to_queue` | Songs for the queue |
| `open` | A song or collection to open |
| `open_page` | `true` opens the page of the extension |
| `sign_in` | `{url, callback}`, see below |
| `post` | Anything, for the page of the extension while it is open |

An answer to a playback event can only use `message`, `refresh`, `player` (20
times a minute) and `post`.

## `onPlaybackEvent(event)`

| `type` | When |
| --- | --- |
| `start` | A song sounds. `reason`: `play`, `skip` or `next` |
| `progress` | Every 10 seconds that were heard |
| `pause`, `resume` | |
| `seek` | `reason`: `forward` or `backward` |
| `skip` | The song was left early. `reason`: `forward`, `backward` or `other` |
| `end` | `reason`: `finished` or `stop` |
| `queue` | `next` has the five songs that come |
| `online` | The network is back |

Every `start` is followed by one `skip` or `end`. All have `timestamp_ms`. The
events of a song also have `track` (with `cover_url` when it is online),
`position_ms`, `duration_ms`, `played_ms` (what was heard, without pauses and
jumps), `shuffle`, `origin` (`library` or `stream`) and `provider`, the extension
the sound comes from. Events come in order, one after the other. When 40 wait,
old ones are dropped, `progress` first.

## `getPage()`

Returns `{title, html}` or the HTML alone, up to 1 MB. *Open its page* on the
page of the extension shows it, on Android and iOS.

The page is locked. It loads pictures, styles, fonts, sound and data over
`https` from the hosts in `permissions.network` only, cannot go to another
address, and keeps no cookies or storage. Its scripts have to be in the HTML.

`CodaPage.postMessage(data)` calls `onPageMessage(data)` with up to 64 KB. What
the extension posts arrives as an event:

```html
<button onclick="CodaPage.postMessage({want: 'count'})">Count</button>
<p id="count"></p>
<script>
  addEventListener('message', (event) => {
    document.getElementById('count').textContent = event.data.count;
  });
</script>
```

```js
onPageMessage(message) {
  const count = (storage.get('count') || 0) + 1;
  storage.set('count', count);
  return {post: {count}};
}
```

The colors of the app are in the variables `--coda-background`, `--coda-surface`,
`--coda-text`, `--coda-secondary`, `--coda-accent` and `--coda-on-accent`.

## Signing in on a website

An answer with `sign_in` opens a website in the app:

```json
{"sign_in": {
  "url": "https://login.example.com/start",
  "callback": "myextension://done"
}}
```

`callback` is an address with a scheme of its own, or an `https` one. When the
site goes there, the page closes and `onSignIn({url})` gets the whole address.
`onSignIn({error})` gets `closed`, `unavailable` or `network: ...`. The answer to
`onSignIn` cannot start another sign-in.

The app shows the host of the site and which extension opened it. Cookies are
forgotten when the page closes, and the extension never sees them. A site that
can return to `mornye://callback` does not need this: use the sign-in in the
browser.
