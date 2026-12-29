<div align="center">

<img src="assets/brand/coda/coda-badge.png" width="128" alt="Coda's icon, white notes on purple, coral, blue and turquoise">

# Coda

[Mornye](https://github.com/mornyeapp/Mornye) in the look of Apple Music on iOS 9.

</div>

## What Coda is

Coda is a fork of Mornye with another face. Everything Mornye does is still
here, including its extensions; [its own README](docs/mornye.md) describes that.
Coda adds:

- **The player, tabs and pages of iOS 9.** Home, Browse, Radio, Library and
  Search. The player ends under the status bar and its volume line follows the
  volume of the phone.
- **A Home made from your listening.** Shelves from Last.fm stand beside
  Mornye's own, each marked with where it comes from. Settings > Edit Home sets
  their order and hides those you don't want.
- **Light, dark and paper mode.** Paper mode is for e-ink screens such as the
  Mudita Kompakt: black on white, no animations, and lists that turn by the
  page. Coda starts in it on the e-ink phones and readers it knows.

Material and Mornye's own style are still in Settings > Appearance.

## Install

### iPhone and iPad

Add this source to [FlareStore](https://flarestore.app), AltStore or SideStore,
then install Coda from it:

```text
https://raw.githubusercontent.com/alexnguyen96/Coda/main/apps.json
```

The IPA is unsigned, so it needs one of these apps or a certificate of your own.

With [TrollStore](https://github.com/opa334/TrollStore), which exists for iOS
14.0 to 16.6.1, 16.7 RC and 17.0, take the `.tipa` from the newest of the
[releases](https://github.com/alexnguyen96/Coda/releases) that has one and open
it there. Coda needs iOS 15 or later, and its widget iOS 17.
If TrollStore asks for `ldid`, install that in its settings first.

### Android

Get the APK from the newest of the
[releases](https://github.com/alexnguyen96/Coda/releases) that has one, as most
are for iPhone and iPad only. Take `arm64` unless your device is old. The
release notes give the package name and the fingerprint of the certificate, and
say so when the APK was signed with a one-time key. Such an APK does not
install over an older Coda.

### Computers

Some releases also have packages for macOS, Windows and Linux. None of them is
signed by Apple or Microsoft, so the system asks before the first start.

Coda has its own app ID and installs next to Mornye. Both answer `mornye://`
links, which services use to return to the app after you sign in; if a sign-in
opens the wrong app, close that one first.

## ListenBrainz and Last.fm

Home has shelves made from what you listen to: albums, artists and songs you
may like, new releases, recent albums and a blast from the past. Connect either
service in Settings > Accounts to fill them.

[ListenBrainz](https://listenbrainz.org) is free. Sign up there, copy the user
token from its settings page and paste it into Coda. The shelves fill once it
has counted some of your listens, which takes a day or so for a new account.

Last.fm needs an API key from
[last.fm/api](https://www.last.fm/api/account/create). Since December 2026
Last.fm gives new ones to Last.fm Pro subscribers. Enter the key and its secret
in Settings > Accounts.

Covers, pictures and release dates come from the Cover Art Archive and from
Deezer's open API, which gets only the names of artists, albums and songs.

## Build

Coda builds the way Mornye does: Flutter from `.fvmrc`, Rust from
`rust_backend/rust-toolchain.toml`.

```sh
flutter pub get
dart scripts/gen_l10n.dart
dart scripts/prepare_flutter_sdk.dart
bash scripts/build_android.sh --lite --target lib/main.dart
```

Pushing a tag such as `v5.6.3` builds the IPA and publishes a release with it.
For the others, choose Actions > Release > Run workflow on GitHub, enter the
version and tick TrollStore, Android, Unix (macOS and Linux) or Windows. There
is no web version: the parts of Coda that play and read music do not run in a
browser.

The TrollStore file is made from the IPA. With iOS unticked it takes the one the
release already has, which needs no Mac and only a few minutes.

These repository secrets are optional:

| Secret | For |
|---|---|
| `KEYSTORE_BASE64`, `KEY_ALIAS`, `KEYSTORE_PASSWORD`, `KEY_PASSWORD` | One signing key for every Android release, so updates install over each other |
| `LASTFM_API_KEY`, `LASTFM_API_SECRET` | A Last.fm key inside the app |
| `DISCORD_MOBILE_SDK_PASSPHRASE` | The status on Discord from phones; without it the build leaves that out |

`python3 scripts/build_brand_art.py` draws the icons for all platforms.

## License and credits

Coda is a modified version of Mornye by [zarzet](https://github.com/zarzet) and
its [contributors](https://github.com/mornyeapp/Mornye/graphs/contributors),
under the [LGPL-3.0-only](LICENSE) with the [GPL-3.0](COPYING) terms it
includes. Third-party parts keep their own licenses; see [NOTICE](NOTICE) and
Settings > About > Licenses. The services behind lyrics, radio and artwork are
listed in [Mornye's README](docs/mornye.md).

Coda is not affiliated with Apple, Spotify, Last.fm or Mornye. It hosts no
music. Apple Music is a trademark of Apple Inc.

If you like the app, [support Mornye's developer](https://ko-fi.com/zarzet).
