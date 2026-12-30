import 'package:material_ui/material_ui.dart';
import 'package:mornye/utils/adaptive_layout.dart' show PageColumn;
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/widgets/collection_hero/hero_scope.dart';

/// How wide a tablet's collection page draws its songs, or null where the
/// rows keep to their title: on a phone, in other lists and in a computer's
/// table.
double? songColumnsWidth(BuildContext context) {
  if (isDesktopPlatform || !PageColumn.within(context)) return null;
  final width = MediaQuery.widthOf(context);
  return switch (collectionFormOf(context)) {
    CollectionForm.side => width - 2 * CollectionColumns.marginOf(context),
    CollectionForm.pane => () {
      final columns = CollectionColumns.of(context);
      return width - columns.songs - columns.end;
    }(),
    CollectionForm.over || null => null,
  };
}

/// What a song's row on a tablet says between its title and its length: its
/// album, or its quality on an album's page.
class SongColumns extends StatelessWidget {
  const SongColumns._({required this.detail, required this.detailWidth});

  /// Null where the rows have no columns; see [songColumnsWidth].
  static Widget? of(BuildContext context, {String? album, String? quality}) {
    final width = songColumnsWidth(context);
    final detail = album ?? quality;
    if (width == null || detail == null || width < _detailFrom) return null;
    return SongColumns._(
      detail: detail,
      detailWidth: album == null ? 104 : width * 0.26,
    );
  }

  /// The narrowest list whose titles have room beside a second column.
  static const _detailFrom = 500.0;

  final String detail;
  final double detailWidth;

  @override
  Widget build(BuildContext context) =>
      SizedBox(width: detailWidth, child: Text(detail));
}
