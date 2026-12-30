import 'dart:async';
import 'dart:convert';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/extension_surface_actions.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/extension.dart';
import 'package:mornye/models/extension_block.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/extension_playback_events.dart';
import 'package:mornye/providers/extension_surfaces_provider.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/theme/corners.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/app_loading_indicator.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/player_artwork.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:mornye/widgets/song_length.dart';
import 'package:mornye/widgets/track_collection_quick_actions.dart';

/// What an extension is told of a song or collection it may add to.
Map<String, Object?> extensionSubject({
  required String kind,
  required String name,
  String id = '',
  String providerId = '',
  String artists = '',
  String album = '',
  String isrc = '',
  int seconds = 0,
}) => {
  'kind': kind,
  'id': id,
  'provider_id': providerId,
  'name': name,
  'artists': artists,
  if (album.isNotEmpty) 'album_name': album,
  if (isrc.isNotEmpty) 'isrc': isrc,
  if (seconds > 0) 'duration_ms': seconds * 1000,
};

/// The song or episode that plays, as the events describe it.
Map<String, Object?> extensionSubjectOfPlaying(MediaItem item) =>
    ExtensionPlaybackEvents.describe(item);

Map<String, Object?> extensionSubjectOf(Track track) => extensionSubject(
  kind: track.itemType ?? 'track',
  name: track.name,
  id: track.id,
  providerId: track.source ?? '',
  artists: track.artistName,
  album: track.albumName,
  isrc: track.isrc ?? '',
  seconds: track.duration,
);

/// What the extensions add to one place of the app, each under its name.
/// Takes no room while there is nothing.
class ExtensionBlocks extends ConsumerWidget {
  const ExtensionBlocks({
    super.key,
    required this.surface,
    this.about = const {},
    this.onDone,
  });

  final ExtensionSurface surface;
  final Map<String, Object?> about;

  /// Runs after a tap did its work, unless it brought new blocks here.
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = jsonEncode(about);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final extension in ref.watch(extensionsAddingProvider(surface)))
          if (ref
                  .watch(
                    extensionBlocksProvider((
                      extensionId: extension.id,
                      surface: surface,
                      about: shown,
                    )),
                  )
                  .value
              case final blocks? when blocks.isNotEmpty)
            _Addition(
              key: ValueKey(extension.id),
              extension: extension,
              blocks: blocks,
              onTap: (target) => unawaited(
                tapExtensionBlock(
                  context,
                  ref,
                  extension: extension,
                  target: target,
                  surface: surface,
                  about: shown,
                ).then((stays) => stays ? null : onDone?.call()),
              ),
            ),
      ],
    );
  }
}

class _Addition extends StatelessWidget {
  const _Addition({
    super.key,
    required this.extension,
    required this.blocks,
    required this.onTap,
  });

  final Extension extension;
  final List<ExtensionBlock> blocks;
  final ValueChanged<BlockTarget> onTap;

  @override
  Widget build(BuildContext context) {
    final from = context.l10n.extensionBlocksFrom(extension.displayName);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionHeader(title: from),
        ..._drawn(context, blocks),
        SizedBox(height: context.tokens.gapMd),
      ],
    );
  }

  /// Buttons and cards that follow each other share one group.
  List<Widget> _drawn(BuildContext context, List<ExtensionBlock> blocks) {
    final drawn = <Widget>[];
    var rows = <Widget Function(bool divider)>[];
    void close() {
      if (rows.isEmpty) return;
      drawn.add(
        SettingsGroup(
          children: [
            for (final (index, row) in rows.indexed)
              row(index < rows.length - 1),
          ],
        ),
      );
      rows = [];
    }

    for (final block in blocks) {
      switch (block) {
        case ButtonBlock(:final label, :final icon, :final target):
          rows.add(
            (divider) => SettingsItem(
              icon: extensionIcon(icon),
              showIconInMornye: true,
              title: label,
              showDivider: divider,
              showChevron: target is OpensItem,
              onTap: () => onTap(target),
            ),
          );
        case CardBlock(
          :final title,
          :final subtitle,
          :final image,
          :final target,
        ):
          rows.add(
            (divider) => SettingsItem(
              leading: image == null ? null : _Picture(image, size: 48),
              title: title,
              subtitle: subtitle.isEmpty ? null : subtitle,
              showDivider: divider,
              onTap: () => onTap(target),
            ),
          );
        case _:
          close();
          drawn.addAll(_single(context, block));
      }
    }
    close();
    return drawn;
  }

  List<Widget> _single(BuildContext context, ExtensionBlock block) {
    final tokens = context.tokens, theme = Theme.of(context);
    final side = EdgeInsets.symmetric(
      horizontal: tokens.gapXl,
      vertical: tokens.gapSm,
    );
    return switch (block) {
      SectionBlock(:final title, :final subtitle, :final blocks) => [
        if (title.isNotEmpty) SettingsSectionHeader(title: title),
        if (subtitle.isNotEmpty)
          Padding(
            padding: side,
            child: Text(subtitle, style: theme.textTheme.bodySmall),
          ),
        ..._drawn(context, blocks),
      ],
      ItemsBlock(:final title, :final items, songs: true) => [
        if (title.isNotEmpty) SettingsSectionHeader(title: title),
        SettingsGroup(
          children: [
            for (final (index, song) in items.indexed)
              _SongRow(
                song: song,
                showDivider: index < items.length - 1,
                onTap: () => onTap(OpensItem(song)),
              ),
          ],
        ),
      ],
      ItemsBlock(:final title, :final items) => [
        if (title.isNotEmpty) SettingsSectionHeader(title: title),
        _Covers(items: items, onTap: (item) => onTap(OpensItem(item))),
      ],
      TextBlock(:final text, :final style) => [
        Padding(
          padding: side,
          child: Text(
            text,
            style: switch (style) {
              BlockTextStyle.title => theme.textTheme.titleMedium,
              BlockTextStyle.body => theme.textTheme.bodyMedium,
              BlockTextStyle.caption => theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            },
          ),
        ),
      ],
      ImageBlock(:final image, :final ratio, :final target) => [
        Padding(
          padding: side,
          child: GestureDetector(
            onTap: target == null ? null : () => onTap(target),
            child: AspectRatio(aspectRatio: ratio, child: _Picture(image)),
          ),
        ),
      ],
      ButtonBlock() || CardBlock() => const [],
    };
  }
}

class _Picture extends StatelessWidget {
  const _Picture(this.image, {this.size, this.round = false});

  final String? image;
  final double? size;
  final bool round;

  @override
  Widget build(BuildContext context) {
    final picture = PlayerArtwork(
      artUri: image,
      colorScheme: Theme.of(context).colorScheme,
      cacheWidth: ((size ?? 480) * MediaQuery.devicePixelRatioOf(context))
          .round(),
      iconSize: (size ?? 80) / 2,
    );
    return ClipRRect(
      borderRadius: Corners.circular(round ? (size ?? 0) / 2 : 8),
      child: size == null
          ? picture
          : SizedBox.square(dimension: size, child: picture),
    );
  }
}

class _SongRow extends ConsumerWidget {
  const _SongRow({
    required this.song,
    required this.showDivider,
    required this.onTap,
  });

  final Track song;
  final bool showDivider;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) => GestureDetector(
    onLongPress: () => TrackCollectionQuickActions.showTrackOptionsSheet(
      context,
      ref,
      song,
      held: true,
    ),
    child: SettingsItem(
      leading: _Picture(song.coverUrl, size: 44),
      title: song.name,
      subtitle: song.artistName.isEmpty ? null : song.artistName,
      trailing: SongLength.seconds(song.duration),
      showDivider: showDivider,
      showChevron: false,
      onTap: onTap,
    ),
  );
}

/// Albums, playlists or artists side by side.
class _Covers extends StatelessWidget {
  const _Covers({required this.items, required this.onTap});

  final List<Track> items;
  final ValueChanged<Track> onTap;

  static const _size = 132.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), tokens = context.tokens;
    final lines =
        MediaQuery.textScalerOf(
          context,
        ).scale(theme.textTheme.bodySmall!.fontSize!) *
        1.5;
    return SizedBox(
      height: _size + tokens.gapSm + lines * 2,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: tokens.gapXl),
        itemCount: items.length,
        separatorBuilder: (_, _) => SizedBox(width: tokens.gapMd),
        itemBuilder: (context, index) {
          final item = items[index];
          return Semantics(
            button: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onTap(item),
              child: SizedBox(
                width: _size,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _Picture(
                      item.coverUrl,
                      size: _size,
                      round: item.isArtistItem,
                    ),
                    SizedBox(height: tokens.gapSm),
                    Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                    if (item.artistName.isNotEmpty && !item.isArtistItem)
                      Text(
                        item.artistName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The app's own icon for the [name] an extension gives.
IconData extensionIcon(String name) => switch (name) {
  'add' => Icons.add,
  'album' => Icons.album_outlined,
  'artist' => Icons.person_outline,
  'bookmark' => Icons.bookmark_border,
  'chart' => Icons.bar_chart,
  'check' => Icons.check,
  'download' => Icons.download_outlined,
  'edit' => Icons.edit_outlined,
  'favorite' => Icons.favorite_border,
  'headphones' => Icons.headphones_outlined,
  'info' => Icons.info_outline,
  'language' => Icons.language,
  'link' => Icons.link,
  'lyrics' => Icons.lyrics_outlined,
  'music' => Icons.music_note_outlined,
  'open' => Icons.open_in_new,
  'play' => Icons.play_arrow,
  'playlist' => Icons.playlist_play,
  'queue' => Icons.queue_music,
  'radio' => Icons.radio,
  'refresh' => Icons.refresh,
  'repeat' => Icons.repeat,
  'search' => Icons.search,
  'settings' => Icons.settings_outlined,
  'share' => Icons.share_outlined,
  'shuffle' => Icons.shuffle,
  'star' => Icons.star_border,
  'timer' => Icons.timer_outlined,
  'tune' => Icons.tune,
  'volume' => Icons.volume_up_outlined,
  _ => Icons.extension_outlined,
};

/// Whether an extension adds something to one of [surfaces].
bool _anyAdds(WidgetRef ref, List<ExtensionSurface> surfaces) => surfaces.any(
  (surface) => ref.read(extensionsAddingProvider(surface)).isNotEmpty,
);

/// What an extension is told of a search for [query].
Map<String, Object?> extensionSearch(String query) => {'query': query.trim()};

/// The places a menu of the [playing] song, or of another song or a
/// collection, shows together.
List<ExtensionSurface> _menuSurfaces(String? kind, {required bool playing}) => [
  if (playing) ExtensionSurface.player,
  ExtensionSurface.menu,
  if (kind == 'track') ExtensionSurface.song,
];

/// Whether [showExtensionMenu] has an extension to ask for [subject].
bool extensionMenuOffered(
  WidgetRef ref,
  Map<String, Object?> subject, {
  bool playing = false,
}) =>
    _anyAdds(ref, _menuSurfaces(subject['kind'] as String?, playing: playing));

/// The row of a menu that opens [showExtensionMenu]; null when no extension
/// adds to the menus of [subject].
ContextMenuAction? extensionMenuAction(
  BuildContext context,
  WidgetRef ref,
  Map<String, Object?> subject, {
  VoidCallback? onDone,
}) {
  if (!extensionMenuOffered(ref, subject)) return null;
  final root = Navigator.of(context, rootNavigator: true).context;
  return ContextMenuAction(
    icon: Icons.extension_outlined,
    label: context.l10n.extensionMenu,
    kind: MenuKind.asks,
    onSelected: () {
      onDone?.call();
      unawaited(showExtensionMenu(root, subject));
    },
  );
}

/// What the extensions offer for a song or collection.
Future<void> showExtensionMenu(
  BuildContext context,
  Map<String, Object?> subject, {
  bool playing = false,
}) => _showSheet(
  context,
  subject,
  surfaces: _menuSurfaces(subject['kind'] as String?, playing: playing),
  subtitle: [
    '${subject['name'] ?? ''}',
    '${subject['artists'] ?? ''}',
  ].where((part) => part.isNotEmpty).join(' · '),
);

/// What the extensions add to a search, where its results leave no room.
Future<void> showExtensionSearch(BuildContext context, String query) =>
    _showSheet(
      context,
      extensionSearch(query),
      surfaces: const [ExtensionSurface.search],
      subtitle: query.trim(),
    );

Future<void> _showSheet(
  BuildContext context,
  Map<String, Object?> subject, {
  required List<ExtensionSurface> surfaces,
  required String subtitle,
}) {
  return showAppScrollableBottomSheet<void>(
    context: context,
    title: context.l10n.extensionMenu,
    subtitle: subtitle,
    builder: (sheet, controller) => _ExtensionMenu(
      surfaces: surfaces,
      subject: subject,
      controller: controller,
    ),
  );
}

class _ExtensionMenu extends ConsumerWidget {
  const _ExtensionMenu({
    required this.surfaces,
    required this.subject,
    required this.controller,
  });

  final List<ExtensionSurface> surfaces;
  final Map<String, Object?> subject;
  final ScrollController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final about = jsonEncode(subject);
    final answers = [
      for (final surface in surfaces)
        for (final extension in ref.watch(extensionsAddingProvider(surface)))
          ref.watch(
            extensionBlocksProvider((
              extensionId: extension.id,
              surface: surface,
              about: about,
            )),
          ),
    ];
    final empty = answers.every((answer) => answer.value?.isEmpty ?? true);
    final tokens = context.tokens;
    return ListView(
      controller: controller,
      padding: EdgeInsets.only(bottom: tokens.gapXl),
      children: [
        for (final surface in surfaces)
          ExtensionBlocks(
            surface: surface,
            about: subject,
            onDone: () {
              // A page that opened has closed the sheet already.
              if (context.mounted &&
                  (ModalRoute.of(context)?.isCurrent ?? false)) {
                Navigator.of(context).pop();
              }
            },
          ),
        if (empty)
          Padding(
            padding: EdgeInsets.all(tokens.gapXl),
            child: Center(
              child: answers.any((answer) => answer.isLoading)
                  ? const AppLoadingIndicator()
                  : Text(context.l10n.extensionMenuEmpty),
            ),
          ),
      ],
    );
  }
}
