import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/song_meaning_provider.dart';
import 'package:mornye/services/genius.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/widgets/account_keys_sheet.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/app_loading_indicator.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:url_launcher/url_launcher.dart';

/// Asks for the listener's own Genius key. Nothing typed forgets the kept
/// one.
Future<void> editGeniusKey(BuildContext context, WidgetRef ref) async {
  final l10n = context.l10n;
  final current = ref.read(geniusKeyProvider).value ?? '';
  final values = await showAccountKeysSheet(
    context,
    title: l10n.geniusKeyTitle,
    help: l10n.geniusKeyHelp,
    page: Genius.keyPage,
    pageLabel: l10n.geniusKeyCreate,
    fields: [
      AccountKeyField(
        label: l10n.geniusKeyLabel,
        value: current,
        secret: true,
        required: current.isEmpty,
      ),
    ],
  );
  if (values == null || !context.mounted) return;
  try {
    await saveGeniusKey(ref, values.single.trim());
  } catch (error) {
    if (!context.mounted) return;
    showAppSnackBar(
      context,
      content: Text(l10n.snackbarError(context.friendlyError(error))),
    );
  }
}

/// Shows what [song] and its lines are about. [note] is the one on the line
/// that was held, which [onShare] shares.
Future<void> showSongMeaning(
  BuildContext context,
  NamedSong song, {
  MeaningNote? note,
  VoidCallback? onShare,
}) => showAppScrollableBottomSheet<void>(
  context: context,
  title: context.l10n.songMeaning,
  subtitle: [
    song.title,
    song.artist,
  ].where((part) => part.isNotEmpty).join(' · '),
  builder: (sheet, controller) => _SongMeaningList(
    song: song,
    note: note,
    controller: controller,
    onShare: onShare == null
        ? null
        : () {
            Navigator.of(sheet).pop();
            onShare();
          },
  ),
);

class _SongMeaningList extends ConsumerStatefulWidget {
  const _SongMeaningList({
    required this.song,
    required this.note,
    required this.controller,
    required this.onShare,
  });

  final NamedSong song;
  final MeaningNote? note;
  final ScrollController controller;
  final VoidCallback? onShare;

  @override
  ConsumerState<_SongMeaningList> createState() => _SongMeaningListState();
}

class _SongMeaningListState extends ConsumerState<_SongMeaningList> {
  bool _translated = false;

  void _open(Uri page) =>
      unawaited(launchUrl(page, mode: LaunchMode.externalApplication));

  /// Lines of buttons, side by side while they fit.
  Widget _buttons(List<Widget> buttons) => Padding(
    padding: EdgeInsets.symmetric(horizontal: context.tokens.gapLg),
    child: Wrap(
      alignment: WrapAlignment.center,
      spacing: context.tokens.gapSm,
      children: buttons,
    ),
  );

  Widget _button(String label, VoidCallback onPressed) =>
      TextButton(onPressed: onPressed, child: Text(label));

  Widget _hint(String text) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: context.tokens.gapXl,
        vertical: context.tokens.gapMd,
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _text(String text) => Padding(
    padding: EdgeInsets.fromLTRB(
      context.tokens.gapXl,
      0,
      context.tokens.gapXl,
      context.tokens.gapLg,
    ),
    child: SelectableText(text, style: Theme.of(context).textTheme.bodyMedium),
  );

  Widget _words(MeaningNote note) {
    final tokens = context.tokens;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.gapXl,
        tokens.gapSm,
        tokens.gapXl,
        tokens.gapXs,
      ),
      child: Text(
        note.words,
        style: Theme.of(
          context,
        ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
      ),
    );
  }

  Widget _searchButton() => _button(
    context.l10n.songMeaningOpen,
    () => _open(Genius.searchPage(widget.song.title, widget.song.artist)),
  );

  List<Widget> _failure(Object? error) {
    final l10n = context.l10n;
    final refused =
        error is GeniusException && error.failure == GeniusFailure.key;
    return [
      _hint(refused ? l10n.songMeaningKeyRefused : l10n.songMeaningFailed),
      _buttons([
        if (refused)
          _button(l10n.geniusKeyTitle, () => editGeniusKey(context, ref))
        else
          _button(
            l10n.dialogRetry,
            () => ref.invalidate(songMeaningProvider(widget.song)),
          ),
      ]),
    ];
  }

  List<Widget> _found(SongMeaning meaning) {
    final l10n = context.l10n;
    if (meaning.isEmpty) {
      return [
        _hint(l10n.songMeaningNone),
        _buttons([_searchButton()]),
      ];
    }
    final offered = _translated || meaningNeedsTranslation(ref, meaning);
    final translation = _translated
        ? ref.watch(meaningTranslationProvider(meaning))
        : null;
    final words = translation?.value;
    String told(String text) => words?.of(text) ?? text;
    final first = widget.note;
    return [
      if (offered)
        _buttons([
          _button(
            _translated
                ? l10n.songMeaningShowOriginal
                : l10n.songMeaningTranslate,
            () => setState(() => _translated = !_translated),
          ),
        ]),
      if (translation?.isLoading ?? false)
        const Center(child: AppLoadingIndicator())
      else if (translation?.hasError ?? false)
        _hint(l10n.songMeaningNotTranslated),
      if (first != null) ...[
        _words(first),
        _text(told(first.text)),
        _buttons([
          if (widget.onShare case final share?)
            _button(l10n.lyricsShareTitle, share),
        ]),
      ],
      if (meaning.about.isNotEmpty) ...[
        SettingsSectionHeader(title: l10n.songMeaningAbout),
        _text(told(meaning.about)),
      ],
      if (meaning.notes.any((note) => note != first)) ...[
        SettingsSectionHeader(title: l10n.songMeaningLines),
        for (final note in meaning.notes)
          if (note != first) ...[_words(note), _text(told(note.text))],
        _hint(l10n.songMeaningHoldHint),
      ],
      _buttons([
        if (meaning.page case final page?)
          _button(l10n.songMeaningOpen, () => _open(page)),
      ]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final key = ref.watch(geniusKeyProvider);
    final meaning = ref.watch(songMeaningProvider(widget.song));
    return ListView(
      controller: widget.controller,
      padding: EdgeInsets.only(bottom: context.tokens.gapXl),
      children: [
        if (key.isLoading || meaning.isLoading)
          Padding(
            padding: EdgeInsets.all(context.tokens.gapXl),
            child: const Center(child: AppLoadingIndicator()),
          )
        else if ((key.value ?? '').isEmpty) ...[
          _hint(l10n.songMeaningNeedsKey),
          _buttons([
            _button(l10n.geniusKeyTitle, () => editGeniusKey(context, ref)),
            _searchButton(),
          ]),
        ] else if (meaning.value case final found?)
          ..._found(found)
        else
          ..._failure(meaning.error),
      ],
    );
  }
}
