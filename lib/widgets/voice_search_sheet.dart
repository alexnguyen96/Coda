import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/services/voice_search.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/expressive_button.dart';

/// Hears what to search for; null when nothing was said, or a message told
/// why the phone can't listen. A song that plays here waits meanwhile:
/// Android's own window sees to that itself.
Future<String?> searchByVoice(BuildContext context, WidgetRef ref) async {
  final search = ref.read(voiceSearchProvider);
  final l10n = context.l10n;
  final player = ref.read(musicPlayerControllerProvider);
  final paused =
      search.showsPage &&
      ref.read(activeRemotePlaybackProvider) == null &&
      ref.read(playbackPlayingProvider);
  try {
    if (!search.showsPage) {
      return await search.listen(prompt: l10n.voiceSearchPrompt);
    }
    if (paused) await player.togglePlayPause(true);
    if (!context.mounted) return null;
    return await showAppModalBottomSheet<String>(
      context: context,
      useRootNavigator: true,
      builder: (_) => _VoiceSearchSheet(search: search),
    );
  } on VoiceSearchException catch (error) {
    if (context.mounted) _explain(context, error.error);
    return null;
  } finally {
    if (paused) unawaited(player.togglePlayPause(false));
  }
}

void _explain(BuildContext context, VoiceSearchError error) => showAppSnackBar(
  context,
  content: Text(switch (error) {
    VoiceSearchError.permission => context.l10n.voiceSearchPermission,
    VoiceSearchError.unavailable => context.l10n.voiceSearchUnavailable,
    VoiceSearchError.failed => context.l10n.voiceSearchFailed,
  }),
);

/// Shows the words as the iPhone hears them, until the person stops talking.
class _VoiceSearchSheet extends StatefulWidget {
  const _VoiceSearchSheet({required this.search});

  final VoiceSearch search;

  @override
  State<_VoiceSearchSheet> createState() => _VoiceSearchSheetState();
}

class _VoiceSearchSheetState extends State<_VoiceSearchSheet> {
  String _heard = '';
  bool _started = false;
  bool _listening = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_listen());
  }

  @override
  void dispose() {
    // Closed before the words were in: the microphone goes off at once.
    if (_listening) unawaited(widget.search.cancel());
    super.dispose();
  }

  Future<void> _listen() async {
    _listening = true;
    final messenger = Navigator.of(context, rootNavigator: true).context;
    String? words;
    VoiceSearchError? failure;
    try {
      words = await widget.search.listen(
        prompt: context.l10n.voiceSearchPrompt,
        onHeard: (words) {
          if (mounted) setState(() => _heard = words);
        },
      );
    } on VoiceSearchException catch (error) {
      failure = error.error;
    }
    _listening = false;
    if (!mounted) return;
    Navigator.of(context).pop(words);
    if (!messenger.mounted) return;
    if (failure != null) {
      _explain(messenger, failure);
    } else if (words == null) {
      showAppSnackBar(
        messenger,
        content: Text(messenger.l10n.voiceSearchNothing),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final theme = Theme.of(context);
    return AppBottomSheet(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.gapXl,
          tokens.gapLg,
          tokens.gapXl,
          tokens.gapXl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIcon.adaptive(
              Icons.mic,
              size: 40,
              color: theme.colorScheme.primary,
            ),
            SizedBox(height: tokens.gapLg),
            Semantics(
              liveRegion: true,
              child: Text(
                _heard.isEmpty ? l10n.voiceSearchPrompt : _heard,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleLarge?.copyWith(
                  color: _heard.isEmpty
                      ? theme.colorScheme.onSurfaceVariant
                      : null,
                ),
              ),
            ),
            SizedBox(height: tokens.gapLg),
            ExpressiveButton(
              text: true,
              onPressed: _heard.isEmpty
                  ? () => Navigator.of(context).pop()
                  : widget.search.stop,
              child: Text(_heard.isEmpty ? l10n.dialogCancel : l10n.dialogDone),
            ),
          ],
        ),
      ),
    );
  }
}
