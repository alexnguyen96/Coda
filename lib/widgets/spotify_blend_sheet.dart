import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/clickable_metadata.dart' show pushPage;
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/spotify_blend.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/screens/playlist_screen.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/app_loading_indicator.dart';
import 'package:mornye/widgets/cross_extension_share_sheet.dart'
    show shareOriginOf;
import 'package:mornye/widgets/player_artwork.dart';
import 'package:mornye/widgets/service_library_settings.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:share_plus/share_plus.dart';

/// Invites someone to a Blend, or opens an [invitation] the person got.
Future<void> showSpotifyBlend(BuildContext context, {String? invitation}) =>
    showAppScrollableBottomSheet<void>(
      context: context,
      title: context.l10n.blendTitle,
      subtitle: context.l10n.blendAbout,
      builder: (_, controller) =>
          _Blend(controller: controller, invitation: invitation),
    );

/// Shows who is in the Blend [playlist], and lets the person invite others
/// or leave.
Future<void> showBlendMembers(
  BuildContext context, {
  required String playlist,
  required String name,
}) => showAppScrollableBottomSheet<void>(
  context: context,
  title: name,
  subtitle: context.l10n.blendAbout,
  builder: (_, controller) =>
      _BlendGroup(controller: controller, playlist: playlist),
);

/// Asks Spotify for something about Blends, and tells why it did not work.
mixin _AsksSpotify<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  bool _busy = false;
  ServiceProblem? _problem;

  ServiceLibraryNotifier get _account =>
      ref.read(serviceLibraryProvider(LibraryService.spotify).notifier);

  /// Null when it did not work, or the sheet is gone.
  Future<R?> _ask<R extends Object>(
    Future<R> Function(SpotifyBlends blends) use,
  ) async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    R? answer;
    ServiceProblem? problem;
    try {
      answer = await _account.talk(
        (client) => client is SpotifyLibraryClient
            ? use(client.blends)
            : throw const ServiceException(ServiceProblem.refused),
      );
    } on ServiceException catch (error) {
      problem = error.problem;
    }
    if (!mounted) return null;
    setState(() {
      _busy = false;
      _problem = problem;
    });
    return answer;
  }

  Future<void> _share(Uri link) => SharePlus.instance.share(
    ShareParams(text: '$link', sharePositionOrigin: shareOriginOf(context)),
  );

  Widget _trouble(ServiceProblem problem) =>
      _Note(serviceProblemText(context.l10n, LibraryService.spotify, problem));
}

class _Blend extends ConsumerStatefulWidget {
  const _Blend({required this.controller, required this.invitation});

  final ScrollController controller;
  final String? invitation;

  @override
  ConsumerState<_Blend> createState() => _BlendState();
}

class _BlendState extends ConsumerState<_Blend> with _AsksSpotify {
  late final _link = TextEditingController(
    text: widget.invitation == null
        ? null
        : 'https://open.spotify.com/blend/invitation/${widget.invitation}',
  );

  /// The invitation in sight, and what it is called at Spotify.
  BlendInvitation? _invitation;
  String _id = '';
  bool _wrong = false;

  @override
  void initState() {
    super.initState();
    if (widget.invitation != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_open());
      });
    }
  }

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _invite() async {
    final link = await _ask((blends) => blends.invite());
    if (link != null) await _share(link);
  }

  Future<void> _open() async {
    final id = blendInvitationIn(_link.text);
    setState(() {
      _wrong = id == null;
      _invitation = null;
    });
    if (id == null) return;
    FocusScope.of(context).unfocus();
    final invitation = await _ask((blends) => blends.invitation(id));
    if (invitation == null) return;
    setState(() {
      _id = id;
      _invitation = invitation;
    });
  }

  Future<void> _join() async {
    final playlist = await _ask((blends) => blends.join(_id));
    if (playlist == null) return;
    // It is in the library there now.
    unawaited(_account.sync());
    _show(playlist);
  }

  void _show(String playlist) {
    final navigator = Navigator.of(context);
    final title = _invitation?.title ?? '';
    final root = navigator.context;
    navigator.pop();
    unawaited(
      pushPage<void>(
        root,
        (page) => PlaylistScreen(
          playlistName: title.isEmpty ? page.l10n.blendTitle : title,
          tracks: const [],
          playlistId: '${LibraryService.spotify.scheme}:playlist:$playlist',
        ),
      ),
    );
  }

  Widget _found(BlendInvitation invitation) {
    final l10n = context.l10n;
    final playlist = invitation.playlist;
    final joined = invitation.standing == BlendStanding.joined;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (invitation.title.isNotEmpty)
          SettingsSectionHeader(title: invitation.title),
        if (invitation.about.isNotEmpty) _Note(invitation.about),
        _Members(invitation.members),
        if (switch (invitation.standing) {
              BlendStanding.waiting => l10n.blendWaiting,
              BlendStanding.full => l10n.blendFull,
              BlendStanding.joined => l10n.blendJoined,
              BlendStanding.ended => l10n.blendEnded,
              BlendStanding.open => null,
            }
            case final standing?)
          _Note(standing),
        if (invitation.standing == BlendStanding.open)
          _Action(label: l10n.blendJoin, onPressed: _busy ? null : _join),
        if (joined && playlist != null)
          _Action(label: l10n.blendOpen, onPressed: () => _show(playlist)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, tokens = context.tokens;
    return ListView(
      controller: widget.controller,
      padding: EdgeInsets.only(bottom: tokens.gapXl),
      children: [
        SettingsGroup(
          children: [
            SettingsItem(
              icon: Icons.person_add_outlined,
              title: l10n.blendInvite,
              showChevron: false,
              showDivider: false,
              onTap: _busy ? null : _invite,
            ),
          ],
        ),
        SettingsSectionHeader(title: l10n.blendEnter),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.gapLg),
          child: TextField(
            controller: _link,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            autocorrect: false,
            decoration: InputDecoration(
              hintText: l10n.blendLinkHint,
              errorText: _wrong ? l10n.blendLinkWrong : null,
              suffixIcon: IconButton(
                tooltip: l10n.blendEnter,
                icon: const Icon(Icons.arrow_forward),
                onPressed: _busy ? null : _open,
              ),
            ),
            onSubmitted: (_) => unawaited(_open()),
          ),
        ),
        if (_problem case final problem?) _trouble(problem),
        if (_busy) const _Waiting(),
        if (_invitation case final invitation?) _found(invitation),
      ],
    );
  }
}

class _BlendGroup extends ConsumerStatefulWidget {
  const _BlendGroup({required this.controller, required this.playlist});

  final ScrollController controller;
  final String playlist;

  @override
  ConsumerState<_BlendGroup> createState() => _BlendGroupState();
}

class _BlendGroupState extends ConsumerState<_BlendGroup> with _AsksSpotify {
  BlendGroup? _group;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_read());
    });
  }

  Future<void> _read() async {
    final group = await _ask((blends) => blends.group(widget.playlist));
    if (group != null) setState(() => _group = group);
  }

  Future<void> _leave() async {
    final l10n = context.l10n;
    final sure = await showAppConfirmDialog(
      context,
      title: l10n.blendLeave,
      message: l10n.blendLeaveMessage,
      confirmLabel: l10n.blendLeave,
      destructive: true,
      errorConfirm: true,
    );
    if (!sure || !mounted) return;
    final left = await _ask((blends) async {
      await blends.leave(widget.playlist);
      return true;
    });
    if (left == null) return;
    unawaited(_account.sync());
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final group = _group;
    final link = group?.link;
    return ListView(
      controller: widget.controller,
      padding: EdgeInsets.only(bottom: context.tokens.gapXl),
      children: [
        if (group != null) ...[
          if (group.match.isNotEmpty) _Note(group.match),
          _Members(group.members),
        ],
        if (_problem case final problem?) _trouble(problem),
        if (_busy) const _Waiting(),
        if (group != null) ...[
          if (link != null)
            _Action(label: l10n.blendInvite, onPressed: () => _share(link)),
          TextButton(
            onPressed: _busy ? null : _leave,
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: Text(l10n.blendLeave),
          ),
        ],
      ],
    );
  }
}

class _Members extends StatelessWidget {
  const _Members(this.members);

  final List<BlendMember> members;

  static const _side = 40.0;

  @override
  Widget build(BuildContext context) => members.isEmpty
      ? const SizedBox.shrink()
      : Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingsSectionHeader(title: context.l10n.blendMembers),
            SettingsGroup(
              children: [
                for (final (index, member) in members.indexed)
                  SettingsItem(
                    leading: ClipOval(
                      child: SizedBox.square(
                        dimension: _side,
                        child: PlayerArtwork(
                          artUri: member.picture,
                          colorScheme: Theme.of(context).colorScheme,
                          cacheWidth:
                              (_side * MediaQuery.devicePixelRatioOf(context))
                                  .round(),
                          iconSize: _side / 2,
                        ),
                      ),
                    ),
                    title: member.name,
                    showDivider: index < members.length - 1,
                  ),
              ],
            ),
          ],
        );
}

class _Action extends StatelessWidget {
  const _Action({required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.all(context.tokens.gapLg),
    child: FilledButton(onPressed: onPressed, child: Text(label)),
  );
}

class _Waiting extends StatelessWidget {
  const _Waiting();

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.all(context.tokens.gapLg),
    child: const Center(child: AppLoadingIndicator()),
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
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
}
