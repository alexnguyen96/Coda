import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/explore_provider.dart';
import 'package:mornye/widgets/search_sleeves/sleeve_button.dart'
    show SleeveAction;

/// Where a song of a home extension stands: not here yet, on its way, or in
/// the library.
@immutable
class FeedSong {
  const FeedSong({
    required this.action,
    required this.owned,
    required this.current,
    required this.playing,
    required this.press,
    this.play,
    this.tapPlays = false,
  });

  /// How its download stands, and what [press] does about it.
  final SleeveAction action;
  final bool owned;

  /// The player is on it.
  final bool current;
  final bool playing;
  final VoidCallback press;

  /// Plays or pauses a song that is not here yet over the internet; null
  /// where it cannot, and for one that is here.
  final VoidCallback? play;

  /// Whether a press on the song does [play], and its download is left to its
  /// menu; else a press downloads it and its button does [play].
  final bool tapPlays;

  bool get _taps => tapPlays && play != null;

  /// A press on the song itself; null while it comes in, when only its menu
  /// is left.
  VoidCallback? get tap => _taps
      ? play
      : action.busy
      ? null
      : press;

  FeedSongButton get _playButton =>
      (action: playing ? SleeveAction.pause : SleeveAction.play, press: play!);

  /// The button beside the song: what a press on the song does not do. A
  /// download under way can always be stopped there, or tried again. Null
  /// when there is none.
  FeedSongButton? get button => action != SleeveAction.get || play == null
      ? (action: action, press: press)
      : _taps
      ? null
      : _playButton;

  /// The one large button of a picture.
  FeedSongButton get main =>
      _taps ? _playButton : button ?? (action: action, press: press);
}

/// What a button of a song shows and does.
typedef FeedSongButton = ({SleeveAction action, VoidCallback press});

/// What the pieces of the page ask of the screen that shows them.
abstract interface class FeedHost {
  /// [coverSide] is how large its cover was drawn, for the page it opens.
  void open(BuildContext context, ExploreItem item, {double? coverSide});

  void menu(BuildContext context, ExploreItem item, {Offset? position});

  /// The whole of [section] on a page of its own.
  void openAll(BuildContext context, ExploreSection section);

  /// The page behind [mood], in the [color] its tile has.
  void openMood(BuildContext context, ExploreItem mood, {Color? color});

  /// Plays [songs] from the first, over the internet if need be. The pages
  /// offer it in the place of [takeAll] while songs stream as they are
  /// tapped.
  void playAll(BuildContext context, WidgetRef ref, List<ExploreItem> songs);

  /// Downloads those of [songs] that are not here yet, once asked. [title] is
  /// what the list is called.
  void takeAll(
    BuildContext context,
    WidgetRef ref,
    List<ExploreItem> songs, {
    required String title,
  });

  /// Follows [song], one of [among] that are looked up together.
  FeedSong watchSong(
    BuildContext context,
    WidgetRef ref,
    ExploreItem song,
    List<ExploreItem> among,
  );

  /// How far the download of [song] is, from 0 to 1.
  double watchProgress(WidgetRef ref, ExploreItem song);
}

/// What a press on the button of a song does, for people who hear it.
String feedActionLabel(BuildContext context, SleeveAction action) {
  final l10n = context.l10n;
  return switch (action) {
    SleeveAction.get => l10n.dialogDownload,
    SleeveAction.waiting || SleeveAction.loading => l10n.desktopDownloadsCancel,
    SleeveAction.retry => l10n.dialogRetry,
    SleeveAction.pause => l10n.actionPause,
    SleeveAction.play => l10n.tooltipPlay,
    SleeveAction.open => l10n.desktopMenuOpen,
  };
}

/// Marks the cover of [item] in [section], so that it travels when the whole
/// section opens.
Object feedCoverTag(ExploreSection section, ExploreItem item) =>
    ('home-feed', section, item.type, item.id);
