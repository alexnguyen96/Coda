import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/service_library_covers.dart';
import 'package:mornye/services/player_page/player_page.dart';
import 'package:mornye/services/playlist_cover_art.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/youtube_music_client.dart';
import 'package:url_launcher/url_launcher.dart';

/// Makes the connection for one sign-in or one sync.
final serviceHttpProvider = Provider<ServiceHttp Function()>(
  (_) => ServiceHttp.new,
);

/// Draws the covers of playlists that have none at their service.
final servicePlaylistCoverProvider = Provider<DrawPlaylistCover>(
  (_) => drawPlaylistCover,
);

/// The page people sign in to YouTube Music on.
final youTubeMusicSignInProvider = Provider<YouTubeMusicSignIn>(
  (_) => YouTubeMusicSignIn(PlayerPage.instance),
);

/// The services an account can be linked at on this device.
final offeredServicesProvider = Provider<List<LibraryService>>(
  (ref) => [
    for (final service in LibraryService.values)
      if (service != LibraryService.youtubeMusic ||
          ref.watch(youTubeMusicSignInProvider).offered)
        service,
  ],
);

/// Opens Spotify's sign-in page.
final serviceBrowserProvider = Provider<Future<bool> Function(Uri page)>(
  (_) =>
      (page) => launchUrl(
        page,
        // Over the app on a phone, which has to stay awake for the answer.
        mode: Platform.isIOS || Platform.isAndroid
            ? LaunchMode.inAppBrowserView
            : LaunchMode.externalApplication,
      ),
);

/// Lets time pass, as between two looks at whether the person has said yes.
final serviceWaitProvider = Provider<Future<void> Function(Duration time)>(
  (_) => Future<void>.delayed,
);
