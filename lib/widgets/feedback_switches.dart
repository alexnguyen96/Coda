import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/app_feedback.dart';
import 'package:mornye/widgets/settings_group.dart';

/// The rows for the sounds and vibrations this device answers a touch with.
List<Widget> feedbackSwitches() => [
  if (AppFeedback.hasSounds) const _SoundsSwitch(),
  if (AppFeedback.hasHaptics) const _HapticsSwitch(),
];

class _SoundsSwitch extends ConsumerWidget {
  const _SoundsSwitch();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsSwitchItem(
    icon: Icons.touch_app_outlined,
    title: context.l10n.appearanceFeedbackSounds,
    subtitle: context.l10n.appearanceFeedbackSoundsSubtitle,
    value: ref.watch(settingsProvider.select((s) => s.feedbackSounds)),
    onChanged: ref.read(settingsProvider.notifier).setFeedbackSounds,
  );
}

class _HapticsSwitch extends ConsumerWidget {
  const _HapticsSwitch();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsSwitchItem(
    icon: Icons.vibration,
    title: context.l10n.appearanceFeedbackHaptics,
    subtitle: context.l10n.appearanceFeedbackHapticsSubtitle,
    value: ref.watch(settingsProvider.select((s) => s.feedbackHaptics)),
    onChanged: ref.read(settingsProvider.notifier).setFeedbackHaptics,
  );
}
