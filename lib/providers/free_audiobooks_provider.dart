import 'dart:ui' show PlatformDispatcher;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/services/audiobooks/free_audiobooks.dart';
import 'package:mornye/utils/page_choices.dart';

final freeAudiobooksProvider = Provider<FreeAudiobooks>(
  (ref) => FreeAudiobooks.instance,
);

/// The language of the free audiobooks, a key of [freeAudiobookLanguages];
/// empty shows every language. Starts with the device's.
class FreeAudiobookLanguage extends Notifier<String> {
  @override
  String build() {
    final kept = PageChoices.freeAudiobookLanguage;
    if (kept != null &&
        (kept.isEmpty || freeAudiobookLanguages.containsKey(kept))) {
      return kept;
    }
    final own = PlatformDispatcher.instance.locale.languageCode;
    return freeAudiobookLanguages.containsKey(own) ? own : '';
  }

  void choose(String code) {
    state = code;
    PageChoices.freeAudiobookLanguage = code;
  }
}

final freeAudiobookLanguageProvider =
    NotifierProvider<FreeAudiobookLanguage, String>(FreeAudiobookLanguage.new);

/// The most played free audiobooks of a language, or those that match a term.
final freeAudiobookListProvider = FutureProvider.autoDispose
    .family<List<FreeAudiobook>, ({String term, String language})>(
      (ref, request) => ref
          .watch(freeAudiobooksProvider)
          .find(
            term: request.term,
            language: request.language.isEmpty ? null : request.language,
          ),
    );
