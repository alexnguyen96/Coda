# Music videos from an extension

An extension can offer the music video of a song. On Android and iOS the player
then has *Show Music Video* in its "..." menu, which shows the video in place of
the cover while the song goes on. Only the picture is shown: the sound stays the
song's own, whichever source it plays from.

## Manifest

```json
{
  "type": ["metadata_provider"],
  "capabilities": {"musicVideos": true},
  "permissions": {"network": ["api.example.com", "*.media.example.com"]}
}
```

`permissions.network` must include the hosts of the media addresses too.

## `getMusicVideo(track, options)`

Returns an object, or `null` when the song has no video. The call is synchronous
and has 40 seconds. It runs in a separate JavaScript VM, as `resolveStream` does.

- `track` is the song that plays: `name`, `artists`, `album_name`, `duration_ms`
  and what else the app knows of it, such as `isrc`.
- `options.max_height` is the tallest picture the user's streaming quality
  allows, in lines. Return the best one up to it, or else the smallest.
- `options.skip` lists the ids of videos whose sound was not the song's. Return
  the next best one, or `null`.
- `options.id` asks for one video again, by its id. Do not search then.
- `options.force_refresh` is `true` when the media host refused the last
  address. Do not answer from a cache then.

```json
{
  "id": "video-1",
  "title": "Example Song (Official Video)",
  "artist": "Example Artist",
  "url": "https://cdn.media.example.com/video/1",
  "protocol": "progressive",
  "mime_type": "video/mp4",
  "width": 1280,
  "height": 720,
  "duration_ms": 215000,
  "sound": {
    "url": "https://cdn.media.example.com/audio/1",
    "mime_type": "audio/mp4"
  }
}
```

`id`, `url` and `sound` are required. The picture and the `sound` take the
fields of a [song's address](extension_streaming.md#resolvestreamtrackid-quality-options),
with the same checks: `protocol`, `headers`, `mime_type`, `duration_ms`,
`range_bytes` and `expires_at`. H.264 in MP4 plays on every phone. Give the
smallest `sound` there is, as it is only compared with the song and never heard.

## How the app uses it

The app compares the sound of the video with the song, and finds which part of
the video belongs to which part of the song. So a video may begin later, have
scenes of its own or leave a verse out. When less than half of the song is found
in it, its id goes into `skip` and the extension is asked again, three times at
most. When the sound cannot be read, a video of the song's length is taken as it
is.

The id and what was found are kept on the device, so the next time only the
addresses are asked for, with `options.id`.
