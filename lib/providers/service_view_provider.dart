import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/utils/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _log = AppLogger('ServiceView');

/// The three parts of what a person keeps at a music service.
enum ServiceSection {
  playlists([
    ServiceSort.own,
    ServiceSort.nameAsc,
    ServiceSort.nameDesc,
    ServiceSort.mostSongs,
  ]),
  albums([
    ServiceSort.own,
    ServiceSort.nameAsc,
    ServiceSort.nameDesc,
    ServiceSort.artist,
    ServiceSort.newest,
    ServiceSort.oldest,
  ]),
  artists([ServiceSort.own, ServiceSort.nameAsc, ServiceSort.nameDesc]);

  const ServiceSection(this.sorts);

  /// The orders that make sense for it.
  final List<ServiceSort> sorts;
}

enum ServiceSort {
  /// What was added last first where the service tells, else the order it
  /// lists them in.
  own,
  nameAsc,
  nameDesc,
  artist,
  newest,
  oldest,
  mostSongs,
}

/// How the page of one section shows it.
@immutable
class ServiceView {
  const ServiceView({required this.grid, this.sort = ServiceSort.own});

  /// Playlists start as lines, which tell how many songs they have; albums
  /// and artists as covers.
  factory ServiceView.first(ServiceSection section) =>
      ServiceView(grid: section != ServiceSection.playlists);

  final bool grid;
  final ServiceSort sort;

  @override
  bool operator ==(Object other) =>
      other is ServiceView && other.grid == grid && other.sort == sort;

  @override
  int get hashCode => Object.hash(grid, sort);
}

/// Kept for each section of each service by itself.
final serviceViewProvider =
    NotifierProvider.family<
      ServiceViewNotifier,
      ServiceView,
      (LibraryService, ServiceSection)
    >(ServiceViewNotifier.new);

class ServiceViewNotifier extends Notifier<ServiceView> {
  ServiceViewNotifier(this.of);

  final (LibraryService, ServiceSection) of;
  Future<void>? _loading;

  String get _key => 'service_view_${of.$1.name}_${of.$2.name}';

  @override
  ServiceView build() {
    _loading = _load();
    return ServiceView.first(of.$2);
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_key)?.split(' ');
      if (saved == null || saved.length != 2 || !ref.mounted) return;
      final sort = ServiceSort.values.asNameMap()[saved.last];
      state = ServiceView(
        grid: saved.first == 'grid',
        sort: of.$2.sorts.contains(sort) ? sort! : ServiceSort.own,
      );
    } catch (error) {
      _log.w('Ignoring the saved view: ${error.runtimeType}');
    }
  }

  Future<void> set({bool? grid, ServiceSort? sort}) async {
    await _loading;
    if (!ref.mounted) return;
    state = ServiceView(grid: grid ?? state.grid, sort: sort ?? state.sort);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        '${state.grid ? 'grid' : 'list'} ${state.sort.name}',
      );
    } catch (error) {
      _log.w('Could not save the view: ${error.runtimeType}');
    }
  }
}

int _byName(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());

/// [rows] by [compare]; equal ones stay in the order they came in.
List<T> _sorted<T>(List<T> rows, int Function(T a, T b) compare) {
  final places = [for (final (index, row) in rows.indexed) (index, row)]
    ..sort((a, b) {
      final order = compare(a.$2, b.$2);
      return order != 0 ? order : a.$1.compareTo(b.$1);
    });
  return [for (final (_, row) in places) row];
}

/// What was added last first. What has no date comes after, as it came.
int _byAdded(DateTime? a, DateTime? b) => switch ((a, b)) {
  (null, null) => 0,
  (null, _) => 1,
  (_, null) => -1,
  (final a?, final b?) => b.compareTo(a),
};

List<ServicePlaylist> sortServicePlaylists(
  List<ServicePlaylist> rows,
  ServiceSort sort,
) => _sorted(
  rows,
  (a, b) => switch (sort) {
    ServiceSort.nameAsc => _byName(a.name, b.name),
    ServiceSort.nameDesc => _byName(b.name, a.name),
    ServiceSort.mostSongs => b.songs.compareTo(a.songs),
    _ => _byAdded(a.added, b.added),
  },
);

List<ServiceAlbum> sortServiceAlbums(
  List<ServiceAlbum> rows,
  ServiceSort sort,
) => _sorted(rows, (a, b) {
  final name = _byName(a.name, b.name);
  // An album without a year comes last either way.
  int year(int order) =>
      a.year.isEmpty || b.year.isEmpty ? b.year.compareTo(a.year).sign : order;
  int then(int order) => order != 0 ? order : name;
  return switch (sort) {
    ServiceSort.nameAsc => name,
    ServiceSort.nameDesc => -name,
    ServiceSort.artist => then(_byName(a.artist, b.artist)),
    ServiceSort.newest => then(year(b.year.compareTo(a.year))),
    ServiceSort.oldest => then(year(a.year.compareTo(b.year))),
    _ => _byAdded(a.added, b.added),
  };
});

List<ServiceArtist> sortServiceArtists(
  List<ServiceArtist> rows,
  ServiceSort sort,
) => _sorted(
  rows,
  (a, b) => switch (sort) {
    ServiceSort.nameAsc => _byName(a.name, b.name),
    ServiceSort.nameDesc => _byName(b.name, a.name),
    _ => _byAdded(a.added, b.added),
  },
);
