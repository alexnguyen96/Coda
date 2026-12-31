import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mornye/services/cast_access_store.dart';
import 'package:mornye/services/cast_bonjour.dart';
import 'package:mornye/services/cast_feed.dart';
import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/services/player_page/web_player_speakers.dart';
import 'package:mornye/services/song_speakers.dart';
import 'package:mornye/services/speaker_transport.dart';
import 'package:mornye/services/spotify_connect/spotify_connect.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('CastOutput');

/// The protocol a receiver speaks, as the platform names it in `kind`.
enum CastKind {
  cast('cast', 'Google Cast'),
  airplay('airplay', 'AirPlay'),
  dlna('dlna', 'DLNA'),
  fcast('fcast', 'FCast'),
  bluos('bluos', 'BluOS'),
  roku('roku', 'Roku'),

  /// A speaker of the linked account, which fetches the songs itself.
  spotify(SpotifyConnect.kind, 'Spotify Connect'),

  /// The web player of a service on this phone, which says itself whose.
  page(WebPlayerSpeakers.kind, null),

  /// A kind this build does not know; listed without a protocol name.
  other(null, null);

  const CastKind(this.wireName, this.label);

  final String? wireName;

  /// The protocol's own name, shown to people as it is.
  final String? label;

  /// Whether a receiver gets songs by name in place of a file or a stream.
  bool get playsByName => this == spotify || this == page;

  /// The kinds the app's text names, in this order. The only list to edit
  /// when the sender gains or drops a protocol. On iOS the system's own
  /// picker has AirPlay. Those that play by name are not always there.
  static List<CastKind> get named => [
    cast,
    if (defaultTargetPlatform != TargetPlatform.iOS) airplay,
    dlna,
    fcast,
    bluos,
  ];

  /// Every kind but Google Cast, which Android reaches through Google's SDK.
  static final Set<CastKind> others = Set.unmodifiable(
    values.where((kind) => kind != cast),
  );

  /// A missing kind is Google Cast, as older platforms sent no kind.
  static CastKind parse(Object? value) => value == null
      ? cast
      : values.firstWhere(
          (kind) => kind.wireName == value,
          orElse: () => other,
        );
}

@immutable
class CastDevice {
  const CastDevice({
    required this.id,
    required this.name,
    this.model = '',
    this.kind = CastKind.cast,
  });

  final String id;
  final String name;
  final String model;
  final CastKind kind;

  static CastDevice? fromMap(Object? value) {
    if (value is! Map) return null;
    final id = value['id'], name = value['name'];
    if (id is! String || id.isEmpty || name is! String) return null;
    return CastDevice(
      id: id,
      name: name,
      model: '${value['model'] ?? ''}',
      kind: CastKind.parse(value['kind']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CastDevice &&
      other.id == id &&
      other.name == name &&
      other.model == model &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(id, name, model, kind);
}

/// How [CastOutput] reaches the platform: Android's Google Cast plugin and
/// the iOS Rust sender answer on a MethodChannel; desktop calls the Rust
/// backend over dart:ffi. Events are session snapshots, `{"devices"}` when
/// the discovered list changes, or `{"castFeed"}` when a receiver needs a song
/// decoded.
abstract interface class CastTransport {
  Future<Object?> invoke(String method, [Map<String, Object?>? arguments]);

  Stream<Object?> events();
}

class MethodChannelCastTransport implements CastTransport {
  const MethodChannelCastTransport({
    this.channel = const MethodChannel('com.zarz.mornye/cast'),
    this.eventStream,
  });

  final MethodChannel channel;
  final Stream<Object?>? eventStream;

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? arguments]) =>
      channel.invokeMethod<Object?>(method, arguments);

  @override
  Stream<Object?> events() =>
      eventStream ??
      const EventChannel(
        'com.zarz.mornye/cast/events',
      ).receiveBroadcastStream();
}

class DesktopCastTransport implements CastTransport {
  const DesktopCastTransport();

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? arguments]) =>
      PlatformBridge.castCall(method, arguments);

  @override
  Stream<Object?> events() => PlatformBridge.castEvents();
}

/// The Cast session. On Android it survives Activity recreation with the
/// shared engine; elsewhere it lives in the Rust backend.
class CastOutput extends ChangeNotifier {
  CastOutput({
    MethodChannel channel = const MethodChannel('com.zarz.mornye/cast'),
    Stream<Object?>? events,
    CastTransport? transport,
    bool? nativePicker,
    BluosBonjour? bonjour,
    Future<void> Function(Map<Object?, Object?> wish) feed = feedCast,
    CastAccessStore access = const CastAccessStore(),
    List<SongSpeakers> speakers = const [],
  }) : _transport = _with(
         speakers,
         transport ??
             MethodChannelCastTransport(channel: channel, eventStream: events),
       ),
       _speakers = speakers,
       _nativePicker = nativePicker,
       _bonjour = bonjour,
       _access = access,
       _feed = feed;

  static CastTransport _with(
    List<SongSpeakers> speakers,
    CastTransport platform,
  ) => speakers.isEmpty ? platform : SpeakerTransport(platform, speakers);

  static final instance = CastOutput(
    transport: isDesktopPlatform ? const DesktopCastTransport() : null,
    speakers: [WebPlayerSpeakers.instance, SpotifyConnect.instance],
    bonjour: Platform.isIOS ? BluosBonjour() : null,
  );

  /// Android shows Google's own device dialog ([showPicker]) for Google
  /// Cast; every other kind, and every kind elsewhere, is listed in
  /// [devices] after [discover].
  bool get nativePicker =>
      _nativePicker ?? defaultTargetPlatform == TargetPlatform.android;
  final bool? _nativePicker;
  final CastTransport _transport;
  final List<SongSpeakers> _speakers;
  final BluosBonjour? _bonjour;

  /// The kinds the app's text names while the ones [kinds] are listed, every
  /// kind when null.
  List<CastKind> namedAmong(Set<CastKind>? kinds) => [
    for (final kind in [
      ...CastKind.named,
      for (final speakers in _speakers)
        if (speakers.offered)
          if (CastKind.parse(speakers.speakerKind) case final kind
              when kind.label != null)
            kind,
    ])
      if (kinds == null || kinds.contains(kind)) kind,
  ];
  final CastAccessStore _access;

  /// Decodes a song for a receiver that takes sound instead of a file.
  final Future<void> Function(Map<Object?, Object?> wish) _feed;
  int _discoveryGeneration = 0;
  final _updates = StreamController<Map<Object?, Object?>>.broadcast(
    sync: true,
  );
  StreamSubscription<Object?>? _subscription;
  Future<void>? _initializing;
  Map<Object?, Object?> _status = const {};
  List<CastDevice> _devices = const [];
  bool _disposed = false;

  bool get connected => _status['connected'] == true;
  String? get deviceId => _status['deviceId'] as String?;
  int get revision => (_status['revision'] as num?)?.toInt() ?? 0;
  String? get deviceName => _status['deviceName'] as String?;
  String? get host => _status['host'] as String?;
  double get volume => (_status['volume'] as num?)?.toDouble() ?? 0;

  /// Whether the receiver reports its volume; some only step it.
  bool get hasVolume => _status['volume'] is num;

  /// The service the receiver plays from by itself, else the protocol.
  String? get serviceName => _status['service'] as String? ?? kind.label;

  /// The protocol of the connected session.
  CastKind get kind => CastKind.parse(_status['kind']);
  Stream<Map<Object?, Object?>> get updates => _updates.stream;

  /// Receivers found since [discover] was turned on.
  List<CastDevice> get devices => _devices;

  Future<void> initialize() => _initializing ??= _initialize();

  Future<void> _initialize() async {
    _subscription = _transport.events().listen(
      _receive,
      onError: (Object _) => _receive(const {'connected': false}),
    );
    try {
      final state = await _transport.invoke('state');
      if (state is Map<Object?, Object?>) _receive(state);
    } on MissingPluginException {
      // Ordinary playback stays available on builds without Google Cast.
    } on PlatformException {
      // Google Play services can be unavailable on otherwise supported devices.
    }
  }

  void _receive(Object? event) {
    if (_disposed || event is! Map<Object?, Object?>) return;
    if (event['castLog'] case final Map<Object?, Object?> line) {
      final message = '${line['message']}';
      switch (line['level']) {
        case 'warn':
          _log.w(message);
        case 'debug':
          _log.d(message);
        default:
          _log.i(message);
      }
      return;
    }
    if (event['castFeed'] case final Map<Object?, Object?> wish) {
      unawaited(
        _feed(wish).catchError((Object error) {
          _log.w('Could not decode the song: $error');
        }),
      );
      return;
    }
    if (event['devices'] case final List<Object?> list) {
      final devices = list.map(CastDevice.fromMap).nonNulls.toList();
      if (!listEquals(devices, _devices)) {
        _devices = List.unmodifiable(devices);
        notifyListeners();
      }
      return;
    }
    final oldId = deviceId;
    final oldHost = host;
    final oldRevision = revision;
    final wasConnected = connected;
    final oldName = deviceName;
    final oldKind = kind;
    _status = event;
    if (wasConnected && !connected) {
      _log.i('Cast session ended: ${event['reason'] ?? 'no reason given'}');
    }
    _updates.add(event);
    if (oldId != deviceId ||
        oldHost != host ||
        oldRevision != revision ||
        wasConnected != connected ||
        oldName != deviceName ||
        oldKind != kind) {
      notifyListeners();
    }
  }

  /// Android only: Google's device dialog.
  Future<bool> showPicker() async {
    await initialize();
    return await _transport.invoke('show') as bool? ?? false;
  }

  /// Looks for receivers of [kinds] (every kind when null) while [on]; the
  /// list arrives in [devices].
  Future<void> discover(bool on, {Set<CastKind>? kinds}) async {
    final generation = ++_discoveryGeneration;
    _bonjour?.stop();
    await initialize();
    if (_disposed || generation != _discoveryGeneration) return;
    await _transport.invoke('discover', {
      'on': on,
      if (on && kinds != null)
        'kinds': [
          for (final kind in CastKind.values)
            if (kinds.contains(kind) &&
                kind.wireName != null &&
                (!kind.playsByName ||
                    _speakers.any((s) => s.speakerKind == kind.wireName)))
              kind.wireName,
        ],
    });
    if (_disposed || generation != _discoveryGeneration) return;
    if (on && (kinds == null || kinds.contains(CastKind.bluos))) {
      _bonjour?.start((event) => command('bluosBonjour', event));
    }
    if (!on && _devices.isNotEmpty) {
      _devices = const [];
      notifyListeners();
    }
  }

  /// An AirPlay receiver can want the [code] it shows or its [password]. What
  /// opened it once is kept and given along from then on.
  Future<void> connect(
    String deviceId, {
    String? code,
    String? password,
  }) async {
    await initialize();
    final kept = await _kept(deviceId);
    final result = await _transport
        .invoke('connect', {
          'deviceId': deviceId,
          'code': ?code,
          'password': ?(password ?? kept.password),
          'pairing': ?kept.pairing,
        })
        .timeout(const Duration(seconds: 45));
    final pairing = switch (result) {
      {'pairing': final String pairing} => pairing,
      _ => null,
    };
    if (pairing == null && password == null) return;
    try {
      await _access.write(deviceId, (pairing: pairing, password: password));
    } on Object catch (error) {
      // The session is there, it only has to be asked for again next time.
      _log.w('Could not keep the access to the receiver: $error');
    }
  }

  Future<CastAccess> _kept(String deviceId) async {
    if (!deviceId.startsWith('${CastKind.airplay.wireName}:')) {
      return CastAccessStore.none;
    }
    try {
      // A keyring that is locked can keep silent for good.
      return await _access.read(deviceId).timeout(const Duration(seconds: 5));
    } on Object catch (error) {
      _log.w('Could not read the access to the receiver: $error');
      return CastAccessStore.none;
    }
  }

  /// Backstops above the Rust sender's own limits (30 s for a command, 50 s
  /// for a load, 60 s for any call), so its error, which says why, comes first.
  static const commandTimeout = Duration(seconds: 35);
  static const loadTimeout = Duration(seconds: 65);

  Future<void> command(
    String name, [
    Map<String, Object?>? arguments,
    Duration timeout = commandTimeout,
  ]) => request<Object?>(name, arguments, timeout);

  Future<T?> request<T>(
    String name, [
    Map<String, Object?>? arguments,
    Duration timeout = commandTimeout,
  ]) async => await _transport.invoke(name, arguments).timeout(timeout) as T?;

  Future<Duration> position() async => Duration(
    milliseconds: (await _transport.invoke('position') as num?)?.toInt() ?? 0,
  );

  @override
  void dispose() {
    _disposed = true;
    _bonjour?.stop();
    unawaited(_subscription?.cancel());
    unawaited(_updates.close());
    super.dispose();
  }
}
