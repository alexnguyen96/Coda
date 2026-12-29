import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/home_first_provider.dart';
import 'package:mornye/screens/onboarding/onboarding_step.dart';
import 'package:mornye/screens/onboarding/steps/language_step.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/mornye_icons.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/expressive_button.dart';

/// Coda's first run on a phone or tablet, in the manner of iOS 9's setup:
/// plain pages with a thin title, a list and one button. It asks for what
/// the animated first run asks for, through the same [OnboardingSetup], and
/// tells the same tour on its last page.
class CodaOnboarding extends ConsumerStatefulWidget {
  const CodaOnboarding({
    super.key,
    this.setup,
    this.firstPage,
    required this.onDone,
  });

  /// Without it only the tour is shown.
  final OnboardingSetup? setup;

  /// Where an interrupted run goes on.
  final OnboardingPage? firstPage;

  /// Leaves for the app. False when that failed.
  final Future<bool> Function() onDone;

  @override
  ConsumerState<CodaOnboarding> createState() => _CodaOnboardingState();
}

class _CodaOnboardingState extends ConsumerState<CodaOnboarding> {
  static const _turn = Duration(milliseconds: 350);

  late OnboardingPage _page;
  late final PageController _controller;

  /// Set while the system or a picker has the person's attention.
  bool _busy = false;

  /// The pages in order. Someone who restored a backup knows the app
  /// already, so the tour is left out.
  List<OnboardingPage> get _pages {
    final setup = widget.setup;
    return [
      if (setup != null) ...[
        OnboardingPage.welcome,
        OnboardingPage.language,
        if (setup.tickets.isNotEmpty) OnboardingPage.permissions,
        OnboardingPage.folder,
      ],
      if (setup == null || !setup.backupRestored) OnboardingPage.ready,
    ];
  }

  int get _index => math.max(0, _pages.indexOf(_page));
  bool get _isLast => _index == _pages.length - 1;

  @override
  void initState() {
    super.initState();
    final pages = _pages;
    final first = widget.firstPage;
    // The tour is one page here, whichever of its steps a run stopped at.
    _page = first == null
        ? pages.first
        : first.isTour
        ? pages.last
        : pages.contains(first)
        ? first
        : pages.first;
    _controller = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool _isDone(OnboardingPage page) {
    final setup = widget.setup;
    if (setup == null) return true;
    return switch (page) {
      // Songs cannot be kept without storage.
      OnboardingPage.permissions =>
        !setup.tickets.contains(SetupTicket.storage) ||
            setup.isAllowed(SetupTicket.storage),
      OnboardingPage.folder => setup.folder != null,
      _ => true,
    };
  }

  Future<void> _ask(Future<void> Function() ask) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ask();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _goTo(OnboardingPage page) {
    if (page == _page) return;
    setState(() => _page = page);
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.jumpToPage(_index);
    } else {
      unawaited(
        _controller.animateToPage(
          _index,
          duration: _turn,
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _next() {
    if (_busy) return;
    final setup = widget.setup;
    final page = _page;
    if (setup != null && !_isDone(page)) {
      unawaited(
        _ask(
          page == OnboardingPage.permissions
              ? () => setup.allow(SetupTicket.storage)
              : setup.chooseFolder,
        ),
      );
      return;
    }
    if (_isLast) {
      unawaited(_ask(_finish));
      return;
    }
    final next = _pages[_index + 1];
    _goTo(next);
    if (setup == null) return;
    unawaited(setup.rememberPage(next));
    if (page == OnboardingPage.folder) unawaited(_save(setup));
  }

  /// Setup is stored as soon as it is complete. If that fails its last page
  /// comes back.
  Future<void> _save(OnboardingSetup setup) async {
    if (await setup.save() || !mounted) return;
    _goTo(OnboardingPage.folder);
  }

  void _back() {
    if (_busy || _index == 0) return;
    final page = _pages[_index - 1];
    _goTo(page);
    unawaited(widget.setup?.rememberPage(page));
  }

  Future<void> _finish() async {
    final setup = widget.setup;
    // A restored backup ends on the folder, which is not stored yet.
    if (_page == OnboardingPage.folder &&
        setup != null &&
        !await setup.save()) {
      return;
    }
    if (!mounted) return;
    // Home greets a new person with what the setup brought.
    final home = setup == null ? null : ref.read(homeFirstRunProvider.notifier);
    home?.cover();
    await widget.onDone() ? home?.open() : home?.clear();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final setup = widget.setup;
    final pages = _pages;
    final dark = theme.brightness == Brightness.dark;
    final waits = _busy || (setup?.restoringBackup ?? false);
    final action = _page == OnboardingPage.welcome
        ? l10n.setupGetStarted
        : _isLast
        ? l10n.onboardingOpenApp
        : l10n.setupNext;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
          .copyWith(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
            systemNavigationBarContrastEnforced: false,
          ),
      child: PopScope(
        canPop: _index == 0,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _back();
        },
        child: Scaffold(
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 540),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: CodaTheme.navBarHeight,
                      child: _index == 0
                          ? null
                          : Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: IconButton(
                                tooltip: MaterialLocalizations.of(
                                  context,
                                ).backButtonTooltip,
                                onPressed: _busy ? null : _back,
                                icon: Icon(mornyeIconFor(Icons.arrow_back)),
                                color: theme.colorScheme.primary,
                              ),
                            ),
                    ),
                    Expanded(
                      child: GestureDetector(
                        onHorizontalDragEnd: _swiped,
                        child: PageView(
                          controller: _controller,
                          physics: const NeverScrollableScrollPhysics(),
                          children: [
                            for (final page in pages)
                              KeyedSubtree(
                                key: ValueKey(page),
                                child: _pageOf(page),
                              ),
                          ],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                      child: _buttons(action, waits ? null : _next),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _swiped(DragEndDetails details) {
    final speed = details.primaryVelocity ?? 0;
    if (speed.abs() < 300) return;
    final forward = Directionality.of(context) == TextDirection.ltr
        ? speed < 0
        : speed > 0;
    if (!forward) {
      _back();
    } else if (!_isLast && _isDone(_page)) {
      _next();
    }
  }

  /// What leads on, and on the first page the way in for a backup: two pills
  /// as on Apple Music's own first page, the filled one over the outlined
  /// one. On paper the button is as wide as the page, below the other.
  Widget _buttons(String action, VoidCallback? onPressed) {
    final setup = widget.setup;
    final restore = setup != null && _page == OnboardingPage.welcome
        ? _restore(setup)
        : null;
    final label = Text(action, textAlign: TextAlign.center);
    if (context.isPaper) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?restore,
          ExpressiveButton(onPressed: onPressed, child: label),
        ],
      );
    }
    final below = SizedBox(width: double.infinity, child: restore);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ExpressiveButton(
          pill: true,
          style: const ButtonStyle(
            minimumSize: WidgetStatePropertyAll(Size(230, 44)),
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 28, vertical: 12),
            ),
          ),
          onPressed: onPressed,
          child: label,
        ),
        // The filled one glides down as the page with the other leaves.
        if (MediaQuery.disableAnimationsOf(context))
          below
        else
          AnimatedSize(
            duration: _turn,
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: below,
          ),
      ],
    );
  }

  Widget _restore(OnboardingSetup setup) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final paper = context.isPaper;
    if (setup.backupRestored) {
      return Padding(
        padding: paper
            ? const EdgeInsets.only(bottom: 14)
            : const EdgeInsets.only(top: 14),
        child: Semantics(
          liveRegion: true,
          child: Text(
            l10n.setupBackupRestored,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
        ),
      );
    }
    final onPressed = setup.restoringBackup || _busy
        ? null
        : () => unawaited(setup.restoreBackup());
    final label = Text(l10n.setupRestoreBackup, textAlign: TextAlign.center);
    if (paper) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: ExpressiveButton(text: true, onPressed: onPressed, child: label),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Center(
        heightFactor: 1,
        child: ExpressiveButton(
          pill: true,
          outlined: true,
          style: ButtonStyle(
            side: WidgetStatePropertyAll(
              BorderSide(
                color: onPressed == null
                    ? theme.colorScheme.outlineVariant
                    : theme.colorScheme.primary,
              ),
            ),
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 22, vertical: 12),
            ),
            textStyle: WidgetStatePropertyAll(theme.textTheme.labelMedium),
          ),
          onPressed: onPressed,
          child: label,
        ),
      ),
    );
  }

  Widget _pageOf(OnboardingPage page) {
    final setup = widget.setup;
    return switch (page) {
      OnboardingPage.welcome => const _Welcome(),
      OnboardingPage.language => _Languages(setup: setup!),
      OnboardingPage.permissions => _permissions(setup!),
      OnboardingPage.folder => _folder(setup!),
      _ => const _Tour(),
    };
  }

  Widget _permissions(OnboardingSetup setup) {
    final l10n = context.l10n;
    return _SetupPage(
      title: l10n.onboardingPermissionsTitle(setup.tickets.length),
      children: [
        for (final ticket in setup.tickets)
          _SetupRow(
            icon: switch (ticket) {
              SetupTicket.storage => Icons.folder_outlined,
              SetupTicket.notifications => Icons.notifications_outlined,
              SetupTicket.nearby => Icons.devices_outlined,
            },
            title: switch (ticket) {
              SetupTicket.storage => l10n.permissionStorage,
              SetupTicket.notifications => l10n.onboardingTicketNotifications,
              SetupTicket.nearby => l10n.permissionNearbyDevices,
            },
            note: switch (ticket) {
              SetupTicket.storage => l10n.onboardingTicketStorageNote,
              SetupTicket.notifications =>
                l10n.onboardingTicketNotificationsNote,
              SetupTicket.nearby => l10n.onboardingTicketNearbyNote,
            },
            value: setup.isAllowed(ticket)
                ? l10n.onboardingTicketAllowed
                : l10n.codaSetupAllow,
            chosen: setup.isAllowed(ticket),
            onTap: _busy || setup.isAllowed(ticket)
                ? null
                : () => unawaited(_ask(() => setup.allow(ticket))),
          ),
      ],
    );
  }

  Widget _folder(OnboardingSetup setup) {
    final l10n = context.l10n;
    final folder = setup.folder;
    final own = folder != null && setup.folderIsOwnChoice;
    return _SetupPage(
      title: l10n.onboardingFolderTitle,
      message: l10n.onboardingFolderMessage,
      children: [
        _SetupRow(
          icon: Icons.download_outlined,
          title: l10n.setupUseDefault,
          note: folder != null && !own ? folderName(folder) : null,
          chosen: folder != null && !own,
          onTap: _busy ? null : () => unawaited(_ask(setup.useDefaultFolder)),
        ),
        _SetupRow(
          icon: Icons.folder_outlined,
          title: l10n.setupSelectFolder,
          note: own ? folderName(folder) : null,
          chosen: own,
          onTap: _busy ? null : () => unawaited(_ask(setup.chooseFolder)),
        ),
      ],
    );
  }

  /// The last part of a path or of an address the picker gave.
  @visibleForTesting
  static String folderName(String folder) =>
      (folder.startsWith('content:') ? Uri.decodeComponent(folder) : folder)
          .split(RegExp('[/:]'))
          .where((part) => part.isNotEmpty)
          .lastOrNull ??
      folder;
}

class _Welcome extends StatelessWidget {
  const _Welcome();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const _AppMark(),
              const SizedBox(height: 24),
              _SetupTitle(
                title: l10n.onboardingWelcomeTitle,
                message: l10n.onboardingWelcomeMessage,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The app's icon with the corners a home screen gives it.
class _AppMark extends StatelessWidget {
  const _AppMark();

  static const double _size = 120;

  @override
  Widget build(BuildContext context) => ClipRSuperellipse(
    borderRadius: BorderRadius.circular(_size * 0.225),
    child: Image.asset(
      'assets/images/app_icon_coda.png',
      width: _size,
      height: _size,
      excludeFromSemantics: true,
    ),
  );
}

/// All languages of the app, each under its own name.
class _Languages extends StatelessWidget {
  const _Languages({required this.setup});

  final OnboardingSetup setup;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    void choose(String code) {
      HapticFeedback.selectionClick();
      setup.chooseLocale(code);
    }

    final chosen = setup.locale;
    return _SetupPage(
      title: l10n.onboardingLanguageTitle,
      message: l10n.onboardingLanguageMessage,
      children: [
        _SetupRow(
          title: l10n.setupLanguageSystemDefault,
          chosen: chosen == 'system',
          onTap: () => choose('system'),
        ),
        for (final language in LanguageStep.languages)
          _SetupRow(
            title: language.name,
            chosen: chosen == language.code,
            onTap: () => choose(language.code),
          ),
      ],
    );
  }
}

/// What the app does, in the words of the animated tour.
class _Tour extends StatelessWidget {
  const _Tour();

  /// The tour breaks its titles over two lines.
  static String _line(String title) => title.replaceAll('\n', ' ');

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _SetupPage(
      title: l10n.onboardingReadyTitle,
      children: [
        _SetupRow(
          icon: Icons.extension_outlined,
          title: _line(l10n.onboardingExtensionsTitle),
          note: l10n.onboardingExtensionsMessage(
            '${l10n.settingsTitle} › ${l10n.settingsExtensions}',
          ),
        ),
        _SetupRow(
          icon: Icons.person_outline,
          title: l10n.codaSetupAccounts,
          note: l10n.codaSetupAccountsNote,
        ),
        _SetupRow(
          icon: Icons.search,
          title: _line(l10n.onboardingFindTitle),
          note: l10n.onboardingFindMessage,
        ),
        _SetupRow(
          icon: Icons.download_outlined,
          title: _line(l10n.onboardingSaveTitle),
          note: l10n.onboardingSaveMessage,
        ),
        _SetupRow(
          icon: Icons.library_music_outlined,
          title: _line(l10n.onboardingLibraryTitle),
          note: l10n.onboardingLibraryMessage,
        ),
      ],
    );
  }
}

/// iOS 9's thin setup title over a gray line.
class _SetupTitle extends StatelessWidget {
  const _SetupTitle({required this.title, this.message});

  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        children: [
          Semantics(
            header: true,
            child: Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineMedium?.copyWith(
                fontSize: 30,
                height: 1.2,
                letterSpacing: 0,
                // A thin stroke breaks up on e-ink.
                fontWeight: context.isPaper ? FontWeight.w500 : FontWeight.w300,
              ),
            ),
          ),
          if (message case final message?) ...[
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge?.copyWith(
                fontSize: 16,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A page with its title and rows, which hairlines part.
class _SetupPage extends StatelessWidget {
  const _SetupPage({required this.title, this.message, required this.children});

  final String title;
  final String? message;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    const line = Divider(height: 1, indent: CodaTheme.pageInset);
    return ListView(
      padding: const EdgeInsets.only(top: 4, bottom: 12),
      children: [
        _SetupTitle(title: title, message: message),
        const SizedBox(height: 24),
        line,
        for (final child in children) ...[child, line],
      ],
    );
  }
}

/// One line of a page: something to choose, to allow or to read.
class _SetupRow extends StatelessWidget {
  const _SetupRow({
    this.icon,
    required this.title,
    this.note,
    this.value,
    this.chosen = false,
    this.onTap,
  });

  final IconData? icon;
  final String title;
  final String? note;

  /// A word at the end of the row in place of the tick.
  final String? value;
  final bool chosen;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      selected: chosen,
      button: onTap != null,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 50),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: CodaTheme.pageInset,
              vertical: 9,
            ),
            child: Row(
              children: [
                if (icon case final icon?) ...[
                  Icon(mornyeIconFor(icon), size: 26, color: scheme.primary),
                  const SizedBox(width: 15),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontSize: 17,
                          color: scheme.onSurface,
                        ),
                      ),
                      if (note case final note?)
                        Text(
                          note,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: 14,
                            height: 1.3,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (value case final value?) ...[
                  const SizedBox(width: 12),
                  Text(
                    value,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontSize: 17,
                      color: chosen ? scheme.onSurfaceVariant : scheme.primary,
                    ),
                  ),
                ] else if (chosen) ...[
                  const SizedBox(width: 12),
                  Icon(
                    mornyeIconFor(Icons.check),
                    size: 22,
                    color: scheme.primary,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
