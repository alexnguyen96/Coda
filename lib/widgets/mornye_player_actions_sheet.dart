import 'package:audio_service/audio_service.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/widgets/extension_blocks.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/song_clip_provider.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/love_controls.dart';
import 'package:mornye/widgets/coda/coda_action_sheet.dart';
import 'package:mornye/widgets/hidden_song.dart';
import 'package:mornye/widgets/mornye_context_menu.dart';
import 'package:mornye/widgets/playback_gain_sheet.dart';
import 'package:mornye/widgets/player_artwork.dart';
import 'package:mornye/widgets/player_collection_actions.dart';
import 'package:mornye/widgets/player_kinds/player_kind_state.dart';
import 'package:mornye/services/network_offline_saver.dart';
import 'package:mornye/widgets/song_loop_sheet.dart';
import 'package:mornye/widgets/song_source_sheet.dart';

/// Navigation for the title/artist, separate from playback and file actions.
class MornyePlayerNavigationMenu extends StatelessWidget {
  const MornyePlayerNavigationMenu({super.key, required this.mediaItem});

  final MediaItem mediaItem;

  @override
  Widget build(BuildContext context) {
    return _MornyePlayerMenuSurface(
      child: MornyeContextMenu(
        header: codaPlayerMenuHeader(context, mediaItem),
        inheritSurface: true,
        clearGlass: true,
        dense: true,
        groups: [
          [
            if ((mediaItem.artist ?? '').trim().isNotEmpty)
              MornyeMenuAction(
                icon: CupertinoIcons.mic,
                label: context.l10n.mornyeGoToArtist,
                subtitle: mediaItem.artist,
                onPressed: () => Navigator.of(context).pop('artist'),
              ),
            if ((mediaItem.album ?? '').trim().isNotEmpty)
              MornyeMenuAction(
                icon: CupertinoIcons.square_stack,
                label: context.l10n.homeGoToAlbum,
                subtitle: mediaItem.album,
                onPressed: () => Navigator.of(context).pop('album'),
              ),
          ],
        ],
      ),
    );
  }
}

/// The own actions of a station, an episode or an audiobook file. Each pops
/// its name for the caller to carry out.
List<MornyeMenuAction> mornyePlayerKindActions(
  BuildContext context,
  WidgetRef ref,
  MediaItem mediaItem,
  MediaKind kind,
) {
  final l10n = context.l10n;
  MornyeMenuAction action(
    String value,
    String label,
    IconData icon, {
    String? subtitle,
    bool selected = false,
  }) => MornyeMenuAction(
    icon: icon,
    label: label,
    subtitle: subtitle,
    selected: selected,
    onPressed: () => Navigator.of(context).pop(value),
  );
  if (kind.isLive) {
    final saved = ref.watch(
      playerStationFavoriteProvider(
        mediaCollectionOf(mediaItem) ?? mediaItem.id,
      ),
    );
    return [
      action(
        'stationFavorite',
        saved ? l10n.playerStationRemove : l10n.playerStationAdd,
        saved ? CupertinoIcons.star_fill : CupertinoIcons.star,
        selected: saved,
      ),
    ];
  }
  final book = kind == MediaKind.book;
  final owner = (mediaItem.artist ?? '').trim();
  return [
    book
        ? action('bookmark', l10n.playerAddBookmark, CupertinoIcons.bookmark)
        : action(
            'markPlayed',
            l10n.playerMarkPlayed,
            CupertinoIcons.checkmark_circle,
          ),
    action(
      book ? 'book' : 'show',
      book ? l10n.playerGoToBook : l10n.playerGoToShow,
      book ? CupertinoIcons.book : CupertinoIcons.antenna_radiowaves_left_right,
      subtitle: book || owner.isEmpty ? null : owner,
    ),
  ];
}

/// A floating menu that inherits the player's dark appearance. Coda's player
/// has the lyrics in its bottom row, opens the details from the song's name
/// and always shows the cover and the volume, so its menu has no rows for
/// those.
class MornyePlayerActionsSheet extends ConsumerWidget {
  const MornyePlayerActionsSheet({
    super.key,
    required this.mediaItem,
    this.sleepTimerSubtitle,
    this.tempoSubtitle,
    this.volumeShown = true,
    this.sendToDesktop,
    this.sendToPhoneHost = false,
    this.saveToPhone = false,
  });

  final MediaItem mediaItem;
  final String? sleepTimerSubtitle;

  /// The speed and pitch while either differs from normal.
  final String? tempoSubtitle;

  /// Whether the player shows its volume slider, which the menu toggles.
  final bool volumeShown;

  /// The paired desktop's name while this phone's song can go there.
  final String? sendToDesktop;

  /// Whether that paired device is another phone rather than a computer.
  final bool sendToPhoneHost;

  /// Whether the song is the paired desktop's, which can be saved here.
  final bool saveToPhone;

  MornyeMenuAction _gainAction(BuildContext context, WidgetRef ref) => _action(
    context,
    'gain',
    context.l10n.playbackGainTitle,
    CupertinoIcons.arrow_up_right,
    subtitle: playbackGainSummary(
      context.l10n,
      ref.watch(settingsProvider),
      own: ref.watch(playerOwnGainProvider),
    ),
  );

  MornyeMenuAction _loopAction(BuildContext context, WidgetRef ref) => _action(
    context,
    'loop',
    context.l10n.songLoop,
    CupertinoIcons.repeat,
    subtitle: songLoopSummary(ref.watch(playerLoopProvider)),
  );

  /// The menu of a station, episode or audiobook file: its own actions and
  /// the playback ones that apply, none of a song's.
  Widget _kindMenu(BuildContext context, WidgetRef ref, MediaKind kind) {
    final l10n = context.l10n;
    final playback = [
      _action(
        context,
        'equalizer',
        l10n.equalizerTitle,
        CupertinoIcons.slider_horizontal_3,
      ),
      if (kind.isSpoken)
        _action(
          context,
          'tempo',
          l10n.playbackTempoSpeed,
          CupertinoIcons.gauge,
          subtitle: tempoSubtitle,
        ),
      if (canLoop(ref)) _loopAction(context, ref),
      _gainAction(context, ref),
      if (!context.isCoda)
        _action(
          context,
          'volume',
          volumeShown ? l10n.nowPlayingHideVolume : l10n.nowPlayingShowVolume,
          volumeShown ? CupertinoIcons.speaker_slash : CupertinoIcons.speaker_2,
        ),
      if (ref.watch(sleepTimerAvailableProvider))
        _action(
          context,
          'sleepTimer',
          l10n.nowPlayingSleepTimer,
          CupertinoIcons.moon_zzz,
          subtitle: sleepTimerSubtitle,
        ),
    ];
    return _MornyePlayerMenuSurface(
      child: MornyeContextMenu(
        header: codaPlayerMenuHeader(context, mediaItem),
        inheritSurface: true,
        clearGlass: true,
        dense: true,
        groups: [
          mornyePlayerKindActions(context, ref, mediaItem, kind),
          playback,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final kind = mediaKindOf(mediaItem);
    if (!kind.isSong) return _kindMenu(context, ref, kind);
    final loved = watchPlayerItemLoved(ref, mediaItem);
    final stream = playingStream(mediaItem);
    final hidden = isSongHidden(ref, playingSongToHide(mediaItem));
    return _MornyePlayerMenuSurface(
      child: MornyeContextMenu(
        header: codaPlayerMenuHeader(context, mediaItem),
        inheritSurface: true,
        clearGlass: true,
        dense: true,
        quickActions: [
          if (LoveControls.shown)
            _action(
              context,
              'favorite',
              loved
                  ? context.l10n.mornyeFavorited
                  : context.l10n.mornyeFavorite,
              CupertinoIcons.star_fill,
              selected: loved,
            ),
          _action(
            context,
            'share',
            context.l10n.trackMetadataShare,
            CupertinoIcons.share_solid,
          ),
        ],
        groups: [
          [
            _action(
              context,
              'playlist',
              context.l10n.collectionAddToPlaylist,
              CupertinoIcons.text_badge_plus,
            ),
            _action(
              context,
              'hide',
              hidden ? context.l10n.songShow : context.l10n.songHide,
              hidden ? CupertinoIcons.eye : CupertinoIcons.eye_slash,
            ),
          ],
          [
            if ((mediaItem.album ?? '').trim().isNotEmpty)
              _action(
                context,
                'album',
                context.l10n.homeGoToAlbum,
                CupertinoIcons.square_stack,
                subtitle: mediaItem.album,
              ),
            if ((mediaItem.artist ?? '').trim().isNotEmpty)
              _action(
                context,
                'artist',
                context.l10n.mornyeGoToArtist,
                CupertinoIcons.mic,
                subtitle: mediaItem.artist,
              ),
            // The song's name opens them in Coda.
            if (!context.isCoda)
              _action(
                context,
                'details',
                context.l10n.nowPlayingDetails,
                CupertinoIcons.info,
              ),
            _action(
              context,
              'credits',
              context.l10n.songCredits,
              CupertinoIcons.person_2,
            ),
            if (extensionMenuOffered(
              ref,
              extensionSubjectOfPlaying(mediaItem),
              playing: true,
            ))
              _action(
                context,
                'extensions',
                context.l10n.extensionMenu,
                Icons.extension_outlined,
              ),
            if (mediaItem.artUri != null && !context.isCoda)
              _action(
                context,
                'viewCover',
                context.l10n.coverViewerOpen,
                CupertinoIcons.photo,
              ),
            if (ref.watch(songClipAvailableProvider)) ...[
              _action(
                context,
                'clip',
                ref.watch(songClipProvider.select((clip) => clip.on))
                    ? context.l10n.musicVideoHide
                    : context.l10n.musicVideoShow,
                CupertinoIcons.film,
              ),
              if (ref.watch(songClipProvider.select((clip) => clip.shown)))
                _action(
                  context,
                  'clipFullScreen',
                  context.l10n.musicVideoFullScreen,
                  CupertinoIcons.fullscreen,
                ),
            ],
            _action(
              context,
              'shareLyrics',
              context.l10n.lyricsShareTitle,
              CupertinoIcons.quote_bubble,
            ),
            _action(
              context,
              'meaning',
              context.l10n.songMeaning,
              CupertinoIcons.lightbulb,
            ),
            if (sendToDesktop case final name?)
              _action(
                context,
                'linkSend',
                context.l10n.linkSendToDesktop(name),
                sendToPhoneHost
                    ? CupertinoIcons.device_phone_portrait
                    : CupertinoIcons.desktopcomputer,
              ),
            if (saveToPhone)
              _action(
                context,
                'linkSave',
                context.l10n.linkSaveToPhone,
                CupertinoIcons.device_phone_portrait,
              ),
            if (!saveToPhone &&
                canSaveNetworkOfflineSource(
                  mediaItem.extras?['source']?.toString() ?? '',
                ))
              _action(
                context,
                'networkOffline',
                context.l10n.offlineSave,
                CupertinoIcons.arrow_down_circle,
              ),
            if (stream != null) ...[
              _action(
                context,
                'download',
                context.l10n.dialogDownload,
                CupertinoIcons.arrow_down_circle,
              ),
              if (canChangeSongSource(ref))
                _action(
                  context,
                  'songSource',
                  context.l10n.songSource,
                  CupertinoIcons.dot_radiowaves_left_right,
                  subtitle: stream.providerName,
                ),
            ],
          ],
          [
            _action(
              context,
              'equalizer',
              context.l10n.equalizerTitle,
              CupertinoIcons.slider_horizontal_3,
            ),
            _action(
              context,
              'tempo',
              context.l10n.playbackTempoTitle,
              CupertinoIcons.gauge,
              subtitle: tempoSubtitle,
            ),
            if (canLoop(ref)) _loopAction(context, ref),
            _gainAction(context, ref),
            if (!context.isCoda)
              _action(
                context,
                'volume',
                volumeShown
                    ? context.l10n.nowPlayingHideVolume
                    : context.l10n.nowPlayingShowVolume,
                volumeShown
                    ? CupertinoIcons.speaker_slash
                    : CupertinoIcons.speaker_2,
              ),
            if (ref.watch(sleepTimerAvailableProvider))
              _action(
                context,
                'sleepTimer',
                context.l10n.nowPlayingSleepTimer,
                CupertinoIcons.moon_zzz,
                subtitle: sleepTimerSubtitle,
              ),
            // Another app has no file to open.
            if (stream == null)
              _action(
                context,
                'external',
                context.l10n.nowPlayingOpenInExternalPlayer,
                CupertinoIcons.arrow_up_right_square,
              ),
          ],
        ],
      ),
    );
  }

  MornyeMenuAction _action(
    BuildContext context,
    String value,
    String label,
    IconData icon, {
    String? subtitle,
    bool selected = false,
  }) => MornyeMenuAction(
    icon: icon,
    label: label,
    subtitle: subtitle,
    selected: selected,
    onPressed: () => Navigator.of(context).pop(value),
  );
}

/// The player is dark in both themes, and so are its menus. Their glass is
/// clear (`clearGlass`): the page behind colours it, as it colours the rest
/// of the player, instead of a tint taken from the cover's average.
class _MornyePlayerMenuSurface extends StatelessWidget {
  const _MornyePlayerMenuSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => context.isCoda
      ? child
      : Theme(
          data: MornyeTheme.fromContext(context, brightness: Brightness.dark),
          child: child,
        );
}

/// The bar over Coda's player menus, naming the song they are about. Null in
/// the Mornye style, whose menu opens from the song itself.
Widget? codaPlayerMenuHeader(BuildContext context, MediaItem mediaItem) =>
    !context.isCoda
    ? null
    : CodaMenuHeader(
        cover: PlayerArtwork(
          artUri: mediaItem.artUri?.toString(),
          colorScheme: Theme.of(context).colorScheme,
          cacheWidth: 144,
        ),
        title: mediaItem.title,
        subtitle: mediaItem.artist,
        caption: mediaKindOf(mediaItem).isSong ? mediaItem.album : null,
      );
