import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/services/bundled_extensions.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/settings_group.dart';

/// The extensions that come with the app and are not installed.
final _missingProvider = FutureProvider.autoDispose<List<BundledExtension>>((
  ref,
) async {
  final bundled = ref.watch(bundledExtensionsProvider);
  if (bundled == null ||
      !ref.watch(extensionProvider.select((state) => state.isInitialized))) {
    return const [];
  }
  final extensions = ref.watch(
    extensionProvider.select((state) => state.extensions),
  );
  return [
    for (final extension in await bundled.list())
      if (!extensions.any((installed) => installed.id == extension.id))
        extension,
  ];
});

/// Brings back an extension that came with the app after it was removed.
/// Nothing shows while all of them are installed.
class IncludedExtensions extends ConsumerStatefulWidget {
  const IncludedExtensions({super.key});

  @override
  ConsumerState<IncludedExtensions> createState() => _IncludedExtensionsState();
}

class _IncludedExtensionsState extends ConsumerState<IncludedExtensions> {
  String? _busy;

  Future<void> _install(BundledExtension extension) async {
    setState(() => _busy = extension.id);
    final l10n = context.l10n;
    try {
      await ref.read(bundledExtensionsProvider)!.restore(extension);
      await ref.read(extensionProvider.notifier).refreshExtensions();
      if (mounted) {
        showAppSnackBar(
          context,
          content: Text(l10n.extensionsInstalledSuccess),
        );
      }
    } catch (error) {
      if (mounted) {
        showAppSnackBar(context, content: Text(context.friendlyError(error)));
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final missing = ref.watch(_missingProvider).value ?? const [];
    if (missing.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionHeader(title: context.l10n.extensionsIncludedSection),
        SettingsGroup(
          connected: true,
          children: [
            for (final (index, extension) in missing.indexed)
              SettingsItem(
                icon: Icons.extension_outlined,
                title: extension.name,
                subtitle: context.l10n.extensionsIncludedSubtitle,
                showChevron: false,
                busy: _busy == extension.id,
                showDivider: index < missing.length - 1,
                onTap: _busy == null ? () => _install(extension) : null,
              ),
          ],
        ),
      ],
    );
  }
}
