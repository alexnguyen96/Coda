import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/clickable_metadata.dart' show pushPage;
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/library_copy.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/library_copy_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/services/service_library/library_copier.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/library_view_toggle.dart';
import 'package:mornye/widgets/service_library_settings.dart';
import 'package:mornye/widgets/settings_group.dart';

/// Copies the library a person keeps at one music service to another.
class LibraryCopyPage extends ConsumerStatefulWidget {
  const LibraryCopyPage({super.key});

  @override
  ConsumerState<LibraryCopyPage> createState() => _LibraryCopyPageState();
}

class _LibraryCopyPageState extends ConsumerState<LibraryCopyPage> {
  LibraryCopyRoute? _chosen;

  void _choose({required LibraryService from, required LibraryService to}) =>
      setState(() => _chosen = (from: from, to: to));

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final copies = ref.watch(libraryCopyProvider);
    final routes = ref.watch(openCopyRoutesProvider);
    final route =
        [_chosen, copies.running].where(routes.contains).firstOrNull ??
        routes.firstOrNull;
    final from = {for (final route in routes) route.from}.toList();
    final to = [
      for (final other in routes)
        if (other.from == route?.from) other.to,
    ];
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          AppSliverHeader.page(title: l10n.libraryCopy),
          SliverToBoxAdapter(
            child: SettingsInfoCard(
              icon: Icons.info_outline,
              message: route != null
                  ? l10n.libraryCopyDescription
                  : l10n.libraryCopyNeedsTwo,
              margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            ),
          ),
          if (route != null && copies.loaded) ...[
            _Services(
              title: l10n.libraryCopyFrom,
              services: from,
              selected: route.from,
              // The other end stays where it can.
              onChanged: (service) => _choose(
                from: service,
                to: route.to == service ? route.from : route.to,
              ),
            ),
            // Between two services there is nothing else to choose.
            if (to.length > 1)
              _Services(
                title: l10n.libraryCopyTo,
                services: to,
                selected: route.to,
                onChanged: (service) => _choose(from: route.from, to: service),
              ),
            SliverToBoxAdapter(
              child: _Copy(key: ValueKey(route), route: route),
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 32)),
          const NavBarSliverSpacer(),
        ],
      ),
    );
  }
}

/// One end of a copy.
class _Services extends StatelessWidget {
  const _Services({
    required this.title,
    required this.services,
    required this.selected,
    required this.onChanged,
  });

  final String title;
  final List<LibraryService> services;
  final LibraryService selected;
  final ValueChanged<LibraryService> onChanged;

  @override
  Widget build(BuildContext context) => SliverToBoxAdapter(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsSectionHeader(title: title),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: LibraryViewToggle(
            labels: [for (final service in services) service.label],
            selected: services.indexOf(selected),
            onChanged: (index) => onChanged(services[index]),
          ),
        ),
      ],
    ),
  );
}

class _Copy extends ConsumerWidget {
  const _Copy({super.key, required this.route});

  final LibraryCopyRoute route;

  String _progress(AppLocalizations l10n, LibraryCopyProgress? progress) {
    if (progress == null) return l10n.libraryCopyReading;
    final (:kind, :playlist, :done, :total) = progress;
    return switch (kind) {
      LibraryCopyKind.favorites => l10n.libraryCopyProgressFavorites(
        done,
        total,
      ),
      LibraryCopyKind.albums => l10n.libraryCopyProgressAlbums(done, total),
      LibraryCopyKind.artists => l10n.libraryCopyProgressArtists(done, total),
      LibraryCopyKind.playlists when playlist.isNotEmpty =>
        l10n.libraryCopyProgressPlaylist(playlist, done, total),
      LibraryCopyKind.playlists => l10n.libraryCopyProgressPlaylists(
        done,
        total,
      ),
    };
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final copies = ref.watch(libraryCopyProvider);
    final copier = ref.read(libraryCopyProvider.notifier);
    final choice = copies.choice(route);
    final result = copies.result(route);
    final running = copies.running == route;
    final failure = copies.failed == route ? copies.failure : null;
    final target = route.to.label;
    // What is chosen while it runs would only count the next time.
    final still = !running;

    void choose(LibraryCopyChoice next) =>
        unawaited(copier.choose(route, next));

    Widget kind(LibraryCopyKind kind, String title, {String? subtitle}) =>
        SettingsSwitchItem(
          title: title,
          subtitle: subtitle,
          value: choice.kinds.contains(kind),
          enabled: still,
          onChanged: (on) => choose(
            choice.copyWith(
              kinds: on
                  ? {...choice.kinds, kind}
                  : choice.kinds.difference({kind}),
            ),
          ),
        );

    final chosen = choice.playlists;
    final playlists = !choice.kinds.contains(LibraryCopyKind.playlists)
        ? l10n.libraryCopyNone
        : chosen == null
        ? l10n.libraryCopyAll
        : chosen.isEmpty
        ? l10n.libraryCopyNone
        : l10n.libraryCopyChosen(chosen.length);
    final last = result.finishedAt;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final status = failure != null
        ? serviceProblemText(
            l10n,
            failure.service,
            failure.cause.problem,
            status: failure.cause.status,
          )
        : result.open && !running
        ? l10n.libraryCopyBrokeOff
        : last == null
        ? null
        : l10n.libraryCopyResult(
            DateFormat.yMMMd(locale).add_jm().format(last),
            result.copied,
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsSectionHeader(title: l10n.libraryCopyWhat),
        SettingsGroup(
          children: [
            kind(LibraryCopyKind.favorites, l10n.libraryCopyFavorites),
            kind(LibraryCopyKind.albums, l10n.libraryCopyAlbums),
            kind(
              LibraryCopyKind.artists,
              l10n.libraryCopyArtists,
              subtitle: route.to == LibraryService.appleMusic
                  ? l10n.libraryCopyArtistsMarked
                  : null,
            ),
            SettingsItem(
              title: l10n.libraryCopyPlaylists,
              subtitle: playlists,
              showDivider: false,
              onTap: still
                  ? () => unawaited(
                      pushPage<void>(
                        context,
                        (_) => LibraryCopyPlaylistsPage(route: route),
                      ),
                    )
                  : null,
            ),
          ],
        ),
        const SizedBox(height: 16),
        SettingsGroup(
          children: [
            SettingsSwitchItem(
              title: l10n.libraryCopyDaily,
              subtitle: l10n.libraryCopyDailyHint,
              value: choice.daily,
              onChanged: (on) => choose(choice.copyWith(daily: on)),
            ),
            SettingsSwitchItem(
              title: l10n.libraryCopyWifiOnly,
              value: copies.wifiOnly,
              onChanged: (on) => unawaited(copier.setWifiOnly(on)),
              showDivider: false,
            ),
          ],
        ),
        const SizedBox(height: 16),
        SettingsGroup(
          children: [
            if (running)
              SettingsItem(
                icon: Icons.stop_circle_outlined,
                title: l10n.libraryCopyStop,
                subtitle: _progress(l10n, copies.progress),
                showChevron: false,
                showDivider: false,
                onTap: () => unawaited(copier.stop()),
              )
            else
              SettingsItem(
                icon: Icons.sync,
                title: l10n.libraryCopyNow(target),
                subtitle: status,
                showChevron: false,
                showDivider: result.missing.isNotEmpty,
                onTap: choice.isEmpty || copies.running != null
                    ? null
                    : () => unawaited(copier.copy(route)),
              ),
            if (!running && result.missing.isNotEmpty)
              SettingsItem(
                icon: Icons.search_off,
                title: l10n.libraryCopyMissing(target),
                subtitle: l10n.libraryCopyMissingCount(result.missing.length),
                showDivider: false,
                onTap: () => unawaited(
                  pushPage<void>(
                    context,
                    (_) => LibraryCopyMissingPage(route: route),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Which playlists are copied.
class LibraryCopyPlaylistsPage extends ConsumerWidget {
  const LibraryCopyPlaylistsPage({super.key, required this.route});

  final LibraryCopyRoute route;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final copies = ref.watch(libraryCopyProvider);
    final copier = ref.read(libraryCopyProvider.notifier);
    final choice = copies.choice(route);
    final playlists = LibraryCopier.playlistsOf(
      ref.watch(
        serviceLibraryProvider(route.from).select((state) => state.library),
      ),
    );
    final on = choice.kinds.contains(LibraryCopyKind.playlists);
    final all = on && choice.playlists == null;
    final ids = {for (final playlist in playlists) playlist.id};
    final chosen = !on ? const <String>{} : choice.playlists ?? ids;

    void choose(Set<String>? playlists) => unawaited(
      copier.choose(
        route,
        choice.copyWith(
          kinds: playlists != null && playlists.isEmpty
              ? choice.kinds.difference({LibraryCopyKind.playlists})
              : {...choice.kinds, LibraryCopyKind.playlists},
          playlists: () => playlists,
        ),
      ),
    );

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          AppSliverHeader.page(title: l10n.libraryCopyPlaylists),
          SliverToBoxAdapter(
            child: SettingsGroup(
              children: [
                SettingsSwitchItem(
                  title: l10n.libraryCopyAllPlaylists,
                  subtitle: l10n.libraryCopyAllPlaylistsHint,
                  value: all,
                  showDivider: false,
                  onChanged: (on) => choose(on ? null : const {}),
                ),
              ],
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 16)),
          SliverSettingsGroup(
            margin: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: playlists.length,
            itemBuilder: (context, index) {
              final playlist = playlists[index];
              final selected = chosen.contains(playlist.id);
              return SettingsItem.choice(
                title: playlist.name,
                subtitle: playlist.owner.isEmpty ? null : playlist.owner,
                selected: selected,
                showDivider: index < playlists.length - 1,
                onTap: () => choose(
                  selected
                      ? chosen.difference({playlist.id})
                      : {...chosen, playlist.id},
                ),
              );
            },
          ),
          const NavBarSliverSpacer(),
        ],
      ),
    );
  }
}

/// What the other service does not have.
class LibraryCopyMissingPage extends ConsumerWidget {
  const LibraryCopyMissingPage({super.key, required this.route});

  final LibraryCopyRoute route;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final copies = ref.watch(libraryCopyProvider);
    final missing = copies.result(route).missing;
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          AppSliverHeader.page(title: l10n.libraryCopyMissing(route.to.label)),
          SliverToBoxAdapter(
            child: SettingsGroup(
              children: [
                SettingsItem(
                  icon: Icons.refresh,
                  title: l10n.libraryCopyLookAgain,
                  subtitle: l10n.libraryCopyMissingHint,
                  showChevron: false,
                  showDivider: false,
                  busy: copies.running == route,
                  onTap: copies.running != null
                      ? null
                      : () => unawaited(
                          ref
                              .read(libraryCopyProvider.notifier)
                              .lookAgain(route),
                        ),
                ),
              ],
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 16)),
          SliverSettingsGroup(
            margin: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: missing.length,
            itemBuilder: (context, index) {
              final item = missing[index];
              final about = [
                if (item.artist.isNotEmpty) item.artist,
                switch (item.kind) {
                  LibraryCopyKind.favorites => l10n.libraryCopyFavorites,
                  LibraryCopyKind.albums => l10n.libraryCopyAlbums,
                  LibraryCopyKind.artists => l10n.libraryCopyArtists,
                  LibraryCopyKind.playlists => item.playlist,
                },
              ].join(' · ');
              return SettingsItem(
                title: item.name,
                subtitle: about,
                showChevron: false,
                showDivider: index < missing.length - 1,
              );
            },
          ),
          const NavBarSliverSpacer(),
        ],
      ),
    );
  }
}
