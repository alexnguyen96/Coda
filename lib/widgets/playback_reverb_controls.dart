import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/reverb.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/playback_deck.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/widgets/app_slider.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:mornye/widgets/slider_hold.dart' show SliderHoldScope;
import 'package:mornye/widgets/slider_value_header.dart';

/// Phones: the room songs play in, under Speed and pitch. The sliders of
/// Custom preview on the shared [playbackReverb] while dragging and save on
/// release.
class PlaybackReverbControls extends ConsumerStatefulWidget {
  const PlaybackReverbControls({
    super.key,
    required this.enabled,
    required this.slowed,
    required this.onSlowed,
  });

  /// False where the audio doesn't pass through the app.
  final bool enabled;

  /// Whether songs play as Slowed + Reverb sets them, speed included.
  final bool slowed;
  final ValueChanged<bool> onSlowed;

  @override
  ConsumerState<PlaybackReverbControls> createState() =>
      _PlaybackReverbControlsState();
}

class _PlaybackReverbControlsState
    extends ConsumerState<PlaybackReverbControls> {
  ReverbRoom? _draft;

  void _preview(ReverbRoom room) {
    playbackReverb.value = room;
    setState(() => _draft = room);
  }

  void _save(ReverbRoom room) {
    ref.read(settingsProvider.notifier).setReverbRoom(room);
    setState(() => _draft = null);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final theme = Theme.of(context);
    final (preset, saved) = ref.watch(
      settingsProvider.select(
        (settings) => (settings.reverb, settings.ownReverbRoom),
      ),
    );
    final room = _draft ?? saved;
    final rowPadding = EdgeInsets.symmetric(
      horizontal: tokens.rowPaddingH,
      vertical: tokens.rowPaddingV,
    );
    Widget slider(
      String name,
      String title,
      double value,
      ReverbRoom Function(double value) at,
    ) {
      String label(double value) =>
          NumberFormat.percentPattern(l10n.localeName).format(value);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SliderValueHeader(
            title: title,
            value: label(value),
            enabled: widget.enabled,
          ),
          AppSlider(
            key: ValueKey('playback-reverb-$name'),
            value: value,
            divisions: 20,
            label: label(value),
            semanticLabel: title,
            semanticFormatterCallback: label,
            onChanged: widget.enabled ? (value) => _preview(at(value)) : null,
            onChangeEnd: widget.enabled ? (value) => _save(at(value)) : null,
          ),
        ],
      );
    }

    return SettingsGroup(
      connected: true,
      children: [
        SettingsSwitchItem(
          key: const ValueKey('playback-slowed-reverb'),
          title: l10n.reverbSlowed,
          subtitle: l10n.reverbSlowedDescription,
          value: widget.slowed,
          enabled: widget.enabled,
          onChanged: widget.onSlowed,
        ),
        Padding(
          padding: rowPadding,
          child: SliderHoldScope(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.reverbTitle,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: widget.enabled ? null : theme.disabledColor,
                  ),
                ),
                SizedBox(height: tokens.gapSm),
                SettingsSegmentedChoice<ReverbPreset>(
                  selected: preset,
                  enabled: widget.enabled,
                  semanticLabel: l10n.reverbTitle,
                  onChanged: ref.read(settingsProvider.notifier).setReverb,
                  options: [
                    for (final value in ReverbPreset.values)
                      SettingsSegmentOption(
                        value: value,
                        label: switch (value) {
                          ReverbPreset.off => l10n.reverbOff,
                          ReverbPreset.room => l10n.reverbRoom,
                          ReverbPreset.hall => l10n.reverbHall,
                          ReverbPreset.custom => l10n.reverbCustom,
                        },
                      ),
                  ],
                ),
                if (preset == ReverbPreset.custom) ...[
                  SizedBox(height: tokens.gapLg),
                  slider(
                    'mix',
                    l10n.reverbMix,
                    room.mix,
                    (value) => ReverbRoom(
                      mix: value,
                      size: room.size,
                      damping: room.damping,
                    ),
                  ),
                  slider(
                    'size',
                    l10n.reverbSize,
                    room.size,
                    (value) => ReverbRoom(
                      mix: room.mix,
                      size: value,
                      damping: room.damping,
                    ),
                  ),
                  slider(
                    'damping',
                    l10n.reverbDamping,
                    room.damping,
                    (value) => ReverbRoom(
                      mix: room.mix,
                      size: room.size,
                      damping: value,
                    ),
                  ),
                ],
                if (preset != ReverbPreset.off)
                  ValueListenableBuilder(
                    valueListenable: playbackReverbRefused,
                    builder: (context, refused, _) => refused
                        ? Padding(
                            padding: EdgeInsets.only(top: tokens.gapSm),
                            child: Text(
                              l10n.reverbRefused,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
