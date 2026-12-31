import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/theme/corners.dart';
import 'package:mornye/utils/spotify_address.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/app_loading_indicator.dart';
import 'package:mornye/widgets/cross_extension_share_sheet.dart'
    show shareOriginOf;
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/service_library_settings.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// The row of a menu that shows the Spotify Code of the thing at [address];
/// null when Spotify has no such thing.
ContextMenuAction? spotifyScanAction(
  BuildContext context, {
  required String? address,
  required String name,
}) {
  final uri = spotifyUriIn(address);
  if (uri == null) return null;
  final root = Navigator.of(context, rootNavigator: true).context;
  return ContextMenuAction(
    icon: Icons.qr_code_scanner,
    label: context.l10n.spotifyScan,
    kind: MenuKind.asks,
    onSelected: () => unawaited(showSpotifyScan(root, uri: uri, name: name)),
  );
}

/// Shows the picture that opens [uri] for whoever scans it in Spotify.
Future<void> showSpotifyScan(
  BuildContext context, {
  required String uri,
  required String name,
}) => showAppBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  title: context.l10n.spotifyScan,
  subtitle: name,
  builder: (_) => _SpotifyScan(uri: uri, name: name),
);

class _SpotifyScan extends ConsumerStatefulWidget {
  const _SpotifyScan({required this.uri, required this.name});

  final String uri;
  final String name;

  @override
  ConsumerState<_SpotifyScan> createState() => _SpotifyScanState();
}

class _SpotifyScanState extends ConsumerState<_SpotifyScan> {
  late Future<Uint8List> _picture = _read();

  /// Spotify draws it for anyone, white on black here.
  Future<Uint8List> _read() async {
    final web = ref.read(serviceHttpProvider)();
    try {
      final response = await web.send(
        () => http.Request(
          'GET',
          Uri.https(
            'scannables.scdn.co',
            '/uri/plain/png/000000/white/640/${widget.uri}',
          ),
        ),
        attempts: 2,
      );
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
        throw ServiceException(ServiceProblem.unexpected, response.statusCode);
      }
      return response.bodyBytes;
    } finally {
      web.close();
    }
  }

  Future<void> _share(Uint8List picture) async {
    final origin = shareOriginOf(context);
    final folder = await getTemporaryDirectory();
    final file = File(
      p.join(folder.path, 'spotify_code_${widget.uri.split(':').last}.png'),
    );
    await file.writeAsBytes(picture);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'image/png')],
        text: widget.name,
        sharePositionOrigin: origin,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, tokens = context.tokens;
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        tokens.gapLg,
        tokens.gapSm,
        tokens.gapLg,
        tokens.gapXl,
      ),
      child: FutureBuilder(
        future: _picture,
        builder: (context, read) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 4,
              child: ClipRRect(
                borderRadius: Corners.circular(12),
                child: ColoredBox(
                  color: Colors.black,
                  child: switch (read) {
                    AsyncSnapshot(:final data?) => Image.memory(
                      data,
                      fit: BoxFit.contain,
                      semanticLabel: '${l10n.spotifyScan}: ${widget.name}',
                    ),
                    AsyncSnapshot(hasError: true) => IconButton(
                      tooltip: l10n.dialogRetry,
                      color: Colors.white,
                      icon: const Icon(Icons.refresh),
                      onPressed: () => setState(() {
                        _picture = _read();
                      }),
                    ),
                    _ => const Center(child: AppLoadingIndicator()),
                  },
                ),
              ),
            ),
            SizedBox(height: tokens.gapMd),
            Text(
              switch (read.error) {
                null => l10n.spotifyScanAbout,
                ServiceException(:final problem) => serviceProblemText(
                  l10n,
                  LibraryService.spotify,
                  problem,
                ),
                _ => serviceProblemText(
                  l10n,
                  LibraryService.spotify,
                  ServiceProblem.unexpected,
                ),
              },
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            SizedBox(height: tokens.gapLg),
            FilledButton(
              onPressed: read.data == null ? null : () => _share(read.data!),
              child: Text(l10n.spotifyScanShare),
            ),
          ],
        ),
      ),
    );
  }
}
