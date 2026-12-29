import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/button_name_feedback.dart';
import 'package:mornye/widgets/settings_group.dart';

/// The rows for what this device does as a held button shows its name.
List<Widget> buttonNameSwitches() => [
  if (ButtonNameFeedback.hasSound) const _SoundSwitch(),
  if (ButtonNameFeedback.hasVibration) const _VibrationSwitch(),
];

class _SoundSwitch extends ConsumerWidget {
  const _SoundSwitch();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsSwitchItem(
    icon: Icons.touch_app_outlined,
    title: context.l10n.appearanceButtonNameSound,
    subtitle: context.l10n.appearanceButtonNameSoundSubtitle,
    value: ref.watch(settingsProvider.select((s) => s.buttonNameSound)),
    onChanged: ref.read(settingsProvider.notifier).setButtonNameSound,
  );
}

class _VibrationSwitch extends ConsumerWidget {
  const _VibrationSwitch();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsSwitchItem(
    icon: Icons.vibration,
    title: context.l10n.appearanceButtonNameVibration,
    subtitle: context.l10n.appearanceButtonNameVibrationSubtitle,
    value: ref.watch(settingsProvider.select((s) => s.buttonNameVibration)),
    onChanged: ref.read(settingsProvider.notifier).setButtonNameVibration,
  );
}
