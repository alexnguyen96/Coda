# Streaming from an extension

An extension can give the address a song plays from, so the app plays it at
once without saving a file. It is offered on Android and iOS. Downloads are a
separate contract (`download`), and an extension may offer either or both.

## Manifest

```json
{
  "type": ["metadata_provider"],
  "capabilities": {"streaming": true},
  "requiredRuntimeFeatures": ["streamResolve"],
  "permissions": {"network": ["api.example.com", "*.media.example.com"]}
}
```

- At least one of the existing types is still required.
- List `streamResolve` in `requiredRuntimeFeatures` only when the extension has
  no use without streaming. An app that does not know a listed feature refuses
  to load the extension, so one that also downloads must not list it.
- `permissions.network` must include the hosts of the audio addresses, not only
  those of the API.
- `streamResolutionTimeoutSeconds` (1 to 120) in `capabilities` replaces the
  default allowance of 30 seconds, which `checkAvailability` and
  `resolveStream` share.

## `resolveStream(trackId, quality, options)`

Returns an object, or `null` when there is no audio. The call is synchronous: a
returned Promise is not awaited.

- `trackId` is the extension's own id: the `track_id` that `checkAvailability`
  returned, or the id of a song that came from this extension.
- `quality` is the id of one of the `qualityOptions`, or `""` without any. List
  them from the best to the smallest. The app asks for the first one, for `high`
  (the best lossy one when no option has that id) or for `low` (the smallest
  lossy one). A quality the extension does not have selects its closest or first
  option.
- `options.resolutionTimeoutMs` is the time that is left.
- `options.preparedContext` holds what `checkAvailability` returned as
  `prepared_context`, and the wanted song as `host_track`.
- `options.forceRefresh` is `true` when the media host refused the last address.
  Do not answer from a cache then.
- `options.containers` lists the containers the player opens, best first, for
  example `["m4a", "mp3", "flac", "wav", "hls", "dash"]`. Return a `manifest`
  only when `dash` is among them.

```json
{
  "url": "https://cdn.media.example.com/audio/123",
  "protocol": "progressive",
  "headers": {"User-Agent": "Example/1.0"},
  "mime_type": "audio/mp4",
  "container": "m4a",
  "codec": "aac",
  "bitrate": 256000,
  "sample_rate": 44100,
  "duration_ms": 201000,
  "expires_at": 1798761600000,
  "range_bytes": 10485760,
  "title": "Example Song",
  "artist": "Example Artist",
  "album": "Example Album",
  "isrc": "AABBC0000001",
  "quality": "AAC 256"
}
```

Only `url` is required, or a `manifest` in its place.

- `url` must pass the extension's own network permissions: `https` unless
  `allowHttp` is granted, a listed host, no credentials and no private address.
- `protocol` is `progressive` (the default) or `hls`. With `hls`, `url` is a
  master or media playlist.
- `manifest` is a DASH manifest of the song (an MPD, at most 1 MB), as text or
  in base64. The app plays the parts it names as HLS, so each host in it must
  pass the network permissions too. It needs one period and absolute addresses,
  or a `BaseURL`, and may use `SegmentTemplate` (with a `SegmentTimeline` or a
  `duration`), `SegmentList` or a single file. The audio with the highest
  `bandwidth` plays. FLAC and AAC in fragmented MP4 work on both systems. A live
  or encrypted manifest is refused. `codec`, `bitrate`, `sample_rate` and
  `duration_ms` are read from it when the answer leaves them out.
- `headers` are the request headers the media host needs, at most 20. The app
  sets `Host`, `Content-Length`, `Transfer-Encoding`, `Connection`,
  `Accept-Encoding` and `Range` itself and drops them here. A name or value with
  control or non-ASCII characters refuses the whole answer.
- `container` is the file kind without a dot: `m4a`, `mp3`, `webm`, `ogg`,
  `flac` or `wav`. Without it, `mime_type` decides.
- `bitrate` is in bits per second, `expires_at` in milliseconds since 1970.
- `range_bytes` makes the app fetch the file in requests of at most this many
  bytes, for hosts that throttle or refuse unranged requests.
- `quality` is a short label shown with the player's audio details.

## Finding the song

A song from the extension itself is resolved by its own id, without
`checkAvailability` and without a check of what was found. Return `null` rather
than a preview.

For any other song, `checkAvailability(isrc, name, artist, options)` is asked
first, as for downloads. `title`, `artist`, `album` and `isrc` of the answer are
then compared with the wanted song. When the answer has neither `title` nor
`artist`, the same fields and `duration_ms` in the result of `checkAvailability`
are used. When nothing can be compared, the answer is refused, unless the
manifest declares `trackMatching.customMatching`.

## Several sources at once

The extensions are asked in the listener's order. One that has not answered
after 0.6 seconds gets company: the next one starts to look too, and 0.6
seconds later the one after it. The order still decides who plays. Only a source
that takes longer than 2.5 seconds while another has the song ready is passed,
unless the listener chose it. Do not count on being asked last, and stop cheaply:
the work of the others is interrupted once a song plays.

A source that reports `rate_limit` is asked after the others for the seconds in
`retry_after_seconds` of `checkAvailability` (60 without it, at most 15
minutes). So is one that could not be reached three times in a row.

An extension with several servers can have them raced:

```json
{"capabilities": {"streaming": true, "lanes": ["north", "south"]}}
```

It then runs once per lane, two to four of them, each in a VM of its own. The
name is in `options.lane` of `checkAvailability` and `resolveStream`. The first
lane with audio plays and the others are stopped. For downloads only
`checkAvailability` is raced; the lane that had the song is in
`preparedContext.lane` of `download`. An app that does not know lanes sends no
name, so choose a server yourself then.

## Failures

Throw an error to report one. Its text decides how the app reacts, as in the
native backend (`native_error_response`):

| Text contains | Reported as |
| --- | --- |
| `VERIFY_REQUIRED` as the whole message, with a pending signed session, or `verification_required` | `verification_required` |
| `reauth_provider`, `provider_auth_failed`, `request_auth_invalid` | the matching sign-in failure |
| `rate limit`, `too many requests`, `429` | `rate_limit`; the next provider is asked |
| `GATEWAY_RATE_LIMITED`, `SERVER_BUSY`, `CLOCK_SKEW` | the matching failure; no other provider is asked |
| `not found`, `not available`, `no results` | `not_found` |
| anything else | `script_error` |

`skip_fallback` in the result of `checkAvailability` stops the search after this
extension, as it does for downloads.

`resolveStream`, and the `checkAvailability` and `enrichTrack` calls before it,
run in a separate JavaScript VM so that a running search does not delay a tap.
Share state between calls with `storage`, not with global variables.

## App interface

The platform method `resolveStreamByStrategy` takes `{request, request_id}`,
where `request` is the JSON of a download request with the optional
`stream_containers` (list) and `stream_force_refresh` (boolean), and
`cancelExtensionRequest` cancels it. It answers one of these:

```json
{"success": true, "provider": "example.audio", "provider_name": "Example Audio",
 "track_id": "123", "quality": "high", "stream": {"url": "..."},
 "attempts": [{"provider": "example.other", "reason": "No match"}]}
```

```json
{"success": false, "error": "...", "error_type": "not_found",
 "provider": "example.audio", "attempts": []}
```

`error_type` is one that downloads use, `no_stream_provider` when no enabled
extension streams, or `cancelled`. The Rust side is
`rust_backend/crates/extensions/src/backend/downloads/stream.rs`; the provider
loop it shares with downloads is `planner.rs` beside it.
