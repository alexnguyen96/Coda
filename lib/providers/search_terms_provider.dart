import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The words searched for before, the latest first. They stay on the device.
final searchTermsProvider = NotifierProvider<SearchTermsNotifier, List<String>>(
  SearchTermsNotifier.new,
);

class SearchTermsNotifier extends Notifier<List<String>> {
  static const _key = 'search_terms_v1';
  static const maxTerms = 30;

  /// The term a search that runs while typing has left. The next one of the
  /// same typing takes its place.
  String? _typed;
  Future<void> _ready = Future<void>.value();

  @override
  List<String> build() {
    _ready = _load();
    return const [];
  }

  Future<void> _load() async {
    final stored = (await SharedPreferences.getInstance()).getStringList(_key);
    if (!ref.mounted || stored == null) return;
    // Terms added while this read come first.
    state = _joined(state, stored);
  }

  static List<String> _joined(Iterable<String> first, Iterable<String> then) {
    final seen = <String>{};
    return [
      for (final term in first.followedBy(then))
        if (seen.add(term.toLowerCase())) term,
    ].take(maxTerms).toList(growable: false);
  }

  /// Remembers [term]. A search that ran by itself while typing is not
  /// [submitted]: "tay", "taylor" and "taylor swift" then leave one entry,
  /// and going back to correct a letter does not cut it short.
  void add(String term, {bool submitted = false}) {
    final next = term.trim();
    if (next.isEmpty || !submitted && next == state.firstOrNull) return;
    final typed = _typed;
    final latest = state.firstOrNull;
    var rest = state;
    if (typed != null && latest == typed) {
      final low = next.toLowerCase();
      final was = typed.toLowerCase();
      if (!submitted && was.startsWith(low)) return;
      if (low.startsWith(was)) rest = state.sublist(1);
    }
    _typed = submitted ? null : next;
    state = _joined([next], rest);
    unawaited(_save());
  }

  void remove(String term) {
    state = [
      for (final kept in state)
        if (kept != term) kept,
    ];
    unawaited(_save());
  }

  void clear() {
    _typed = null;
    state = const [];
    unawaited(_save());
  }

  Future<void> _save() async {
    await _ready;
    final preferences = await SharedPreferences.getInstance();
    if (!ref.mounted) return;
    await preferences.setStringList(_key, state);
  }
}
