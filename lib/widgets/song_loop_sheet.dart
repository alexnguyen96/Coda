import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/app_icon_button.dart';
import 'package:mornye/widgets/expressive_button.dart';
import 'package:mornye/widgets/player_kinds/player_kind_state.dart';
import 'package:mornye/widgets/settings_group.dart';

/// How far a tap on a point's minus or plus moves it.
const _step = Duration(milliseconds: 100);

/// [at] to a tenth of a second, such as `1:02.5`.
String songLoopTime(Duration at) {
  final tenths = (at.inMilliseconds / 100).round();
  final seconds = (tenths ~/ 10) % 60;
  return '${tenths ~/ 600}:${seconds.toString().padLeft(2, '0')}'
      '.${tenths % 10}';
}

/// The part that repeats, for menu rows; null while none does.
String? songLoopSummary(SongLoop? loop) => loop == null || !loop.runs
    ? null
    : '${songLoopTime(loop.start!)} – ${songLoopTime(loop.end!)}';

/// Whether the playing item can repeat a part: not a station, and not what
/// another device plays.
bool canLoop(WidgetRef ref) =>
    ref.read(activeRemotePlaybackProvider) == null &&
    !ref.read(playerMediaKindProvider).isLive;

/// Opens A-B repeat for the playing item.
Future<void> showSongLoopSheet(BuildContext context) =>
    showAppModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      dialogSize: AppDialogSize.compact,
      builder: (context) => AppBottomSheet(
        title: context.l10n.songLoop,
        maxHeightFactor: 0.85,
        child: const SingleChildScrollView(
          padding: EdgeInsets.only(bottom: 16),
          child: SongLoopControls(),
        ),
      ),
    );

/// The two points of the repeated part, each with where it is, and what sets
/// and moves it.
class SongLoopControls extends ConsumerWidget {
  const SongLoopControls({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final theme = Theme.of(context);
    final controller = ref.read(musicPlayerControllerProvider);
    final loop = ref.watch(playerLoopProvider);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            tokens.gapXl,
            0,
            tokens.gapXl,
            tokens.gapMd,
          ),
          child: Text(
            l10n.songLoopDescription,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        SettingsGroup(
          connected: true,
          children: [
            _LoopPoint(
              name: 'start',
              title: l10n.songLoopStart,
              at: loop?.start,
              onSet: controller.setLoopStart,
            ),
            _LoopPoint(
              name: 'end',
              title: l10n.songLoopEnd,
              at: loop?.end,
              onSet: controller.setLoopEnd,
            ),
          ],
        ),
        Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            tokens.gapXl,
            tokens.gapSm,
            tokens.gapXl,
            0,
          ),
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: ExpressiveButton(
              key: const ValueKey('song-loop-clear'),
              text: true,
              icon: const AppIcon(Icons.restart_alt),
              onPressed: loop == null ? null : controller.clearLoop,
              child: Text(l10n.songLoopClear),
            ),
          ),
        ),
      ],
    );
  }
}

class _LoopPoint extends StatelessWidget {
  const _LoopPoint({
    required this.name,
    required this.title,
    required this.at,
    required this.onSet,
  });

  final String name;
  final String title;
  final Duration? at;

  /// Puts the point at a time, or where the item plays.
  final Future<void> Function([Duration? at]) onSet;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final theme = Theme.of(context);
    final at = this.at;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.rowPaddingH,
        vertical: tokens.gapSm,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.bodyLarge),
                Text(
                  at == null ? l10n.songLoopNotSet : songLoopTime(at),
                  key: ValueKey('song-loop-$name'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          AppIconButton(
            key: ValueKey('song-loop-$name-earlier'),
            tooltip: l10n.songLoopEarlier,
            icon: const AppIcon(Icons.remove),
            onPressed: at == null ? null : () => onSet(at - _step),
          ),
          AppIconButton(
            key: ValueKey('song-loop-$name-later'),
            tooltip: l10n.songLoopLater,
            icon: const AppIcon(Icons.add),
            onPressed: at == null ? null : () => onSet(at + _step),
          ),
          SizedBox(width: tokens.gapXs),
          ExpressiveButton(
            key: ValueKey('song-loop-$name-set'),
            tonal: true,
            onPressed: onSet,
            child: Text(l10n.songLoopSet),
          ),
        ],
      ),
    );
  }
}
