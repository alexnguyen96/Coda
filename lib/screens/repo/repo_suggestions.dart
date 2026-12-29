import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/repo_provider.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';

/// Addresses offered where a repository is added. All of them lead to
/// Mornye's own one: its page, its registry, and the page of that file.
const suggestedRepositories = [
  'https://github.com/mornyeapp/Mornye-Extension',
  'https://raw.githubusercontent.com/mornyeapp/Mornye-Extension/main/registry.json',
  'https://github.com/mornyeapp/Mornye-Extension/blob/main/registry.json',
];

/// The repository an address on GitHub belongs to, as `owner/name`.
String? _repositoryOf(String url) {
  final segments = Uri.tryParse(url)?.pathSegments;
  if (segments == null || segments.length < 2) return null;
  return '${segments[0]}/${segments[1]}'.toLowerCase();
}

/// [suggestedRepositories] to put into the field with one tap; adding stays
/// with the button beside it. None is offered while its repository is in the
/// list, and all are again once it is removed.
class RepoSuggestions extends ConsumerWidget {
  const RepoSuggestions({super.key, required this.field, this.onFilled});

  /// Takes the address.
  final TextEditingController field;

  /// The address in the field is another one now.
  final VoidCallback? onFilled;

  void _fill(String url) {
    field.value = TextEditingValue(
      text: url,
      selection: TextSelection.collapsed(offset: url.length),
    );
    onFilled?.call();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final added = {
      for (final url in ref.watch(repoProvider.select((s) => s.registryUrls)))
        _repositoryOf(url),
    };
    final adding = ref.watch(repoProvider.select((s) => s.isAddingRepository));
    final urls = [
      for (final url in suggestedRepositories)
        if (!added.contains(_repositoryOf(url))) url,
    ];
    if (urls.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final size = isDesktopPlatform ? 13.0 : 15.0;
    final paper = context.isPaper;
    final line = BorderSide(
      color: paper ? CodaTheme.paperInk : scheme.outlineVariant,
      width: paper ? 1 : 0.5,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              context.l10n.storeRepoSuggested,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 13,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 4),
          for (final url in urls)
            DecoratedBox(
              decoration: BoxDecoration(border: Border(top: line)),
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  key: ValueKey('repository-suggested:$url'),
                  onTap: adding ? null : () => _fill(url),
                  child: Semantics(
                    button: true,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: isDesktopPlatform ? 32 : 44,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          widthFactor: 1,
                          heightFactor: 1,
                          child: Text(
                            url.replaceFirst('https://', ''),
                            textDirection: TextDirection.ltr,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontSize: size,
                              height: 1.3,
                              color: scheme.primary.withValues(
                                alpha: adding && !paper ? 0.4 : 1,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
