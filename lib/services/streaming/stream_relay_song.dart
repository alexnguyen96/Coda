part of 'stream_relay.dart';

/// Finds the address of a song again once the host refused [refused].
typedef SongStreamRenewal = Future<SongStream> Function(SongStream refused);

/// The statuses a host answers an address with that no longer works.
const _refusedStatuses = {
  HttpStatus.unauthorized,
  HttpStatus.forbidden,
  HttpStatus.notFound,
  HttpStatus.gone,
};

/// Songs streamed from extensions. An engine reads one as a file it can
/// seek in, however its host serves it: with request headers, a few bytes at
/// a time, from addresses that stop working while the song plays and over
/// connections that break off.
extension SongStreamRelay on StreamRelay {
  /// Starts a session for [stream] and returns the URL an engine opens. Two
  /// sessions of one song run side by side, as when it is queued again after
  /// itself; [StreamRelay.close] ends each by its URL. [renew] finds the
  /// song's address again. What is read also goes to [keep].
  Future<Uri> openSong(
    String mediaId,
    SongStream stream, {
    required SongStreamRenewal renew,
    SongCopyWriter? keep,
  }) => _openSong(
    _SongSession(mediaId, StreamRelay._token(), stream, renew, this)
      ..keep = keep,
  );

  /// Starts a session for a song kept whole.
  Future<Uri> openCopy(String mediaId, SongCopy copy) => _openSong(
    _SongSession(
      mediaId,
      StreamRelay._token(),
      copy.stream,
      (_) => throw const SongStreamException(SongStreamFailure.notFound),
      this,
    ).._copy = copy,
  );

  /// Reads [stream] whole into [keep] before an engine asks for the song.
  SongFetch fetchSong(
    String mediaId,
    SongStream stream, {
    required SongStreamRenewal renew,
    required SongCopyWriter keep,
  }) {
    final session = _SongSession(
      mediaId,
      StreamRelay._token(),
      stream,
      renew,
      this,
    )..keep = keep;
    return SongFetch._(session, _fetch(session));
  }

  /// Starts a session that goes on from what [fetch] read, which ends.
  Future<Uri> openFetched(SongFetch fetch) {
    for (final pipe in fetch._session.pipes.toList()) {
      pipe.end();
    }
    return _openSong(fetch._session);
  }

  Future<void> _fetch(_SongSession session) async {
    final pipe = _attach(session);
    try {
      await _pump(pipe, _SongFile(session), null, null, 0, null);
    } catch (_) {
      // The song is asked for again when it plays.
    } finally {
      session.pipes.remove(pipe);
      pipe.end();
      await pipe.upstream?.close();
    }
  }

  Future<Uri> _openSong(_SongSession session) {
    final stream = session.stream;
    if (stream.isHls) session.parts.register(stream.playlistUrl, true);
    _sessions[session.token] = session;
    return _local(
      session,
      stream.isHls
          ? StreamRelay._songPlaylistName
          : 'file.${stream.container ?? 'audio'}',
    );
  }

  _SongSession? _songAt(String url) {
    final uri = Uri.tryParse(url);
    final session = uri == null ? null : _sessions[StreamRelay._tokenIn(uri)];
    return session is _SongSession ? session : null;
  }

  /// What the session at [url] reads now.
  SongStream? songAt(String url) => _songAt(url)?.stream;

  /// The copy the session at [url] reads from, or made.
  SongCopy? copyAt(String url) => _songAt(url)?.copy;

  /// Whether the session at [url] never asked a host.
  bool isCopy(String url) => _songAt(url)?._copy != null;

  Future<void> _serveSong(
    HttpRequest request,
    _SongSession session,
    List<String> segments,
  ) async {
    if (session.copy case final copy?) return _serveCopy(request, copy);
    if (!session.stream.isHls) return _serveRemote(request, _SongFile(session));
    final name = segments.length < 2 ? '' : segments[1];
    final id = name == StreamRelay._songPlaylistName
        ? 0
        : int.tryParse(name.split('.').first);
    if (id == null || !session.parts.resources.containsKey(id)) {
      return StreamRelay._refuse(request.response, HttpStatus.notFound);
    }
    if (!session.parts.playlists.contains(id)) {
      return _serveRemote(request, _SongPart(session, id));
    }
    final out = request.response;
    try {
      final body = await _songPlaylist(session, id);
      session.listed[id] = StreamRelay._writePlaylist(
        request,
        session,
        session.parts,
        body,
      );
    } on OpenHttpException catch (error) {
      out.statusCode = error.statusCode ?? HttpStatus.badGateway;
    } finally {
      try {
        await out.close();
      } catch (_) {}
    }
  }

  static Future<void> _serveCopy(HttpRequest request, SongCopy copy) async {
    final out = request.response;
    try {
      final file = await copy.file.open();
      await file.close();
    } on FileSystemException {
      // The system cleared it; opening the song again streams it.
      return StreamRelay._refuse(out, HttpStatus.notFound);
    }
    final last = copy.size - 1;
    final range = _ByteRange.parse(
      request.headers.value(HttpHeaders.rangeHeader),
    );
    var from = range?.start ?? 0;
    if (from < 0) from = max(0, copy.size + from);
    if (from > last) {
      out.headers.set(HttpHeaders.contentRangeHeader, 'bytes */${copy.size}');
      return StreamRelay._refuse(out, HttpStatus.requestedRangeNotSatisfiable);
    }
    final to = min(range?.end ?? last, last);
    if (range != null) {
      out.statusCode = HttpStatus.partialContent;
      out.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $from-$to/${copy.size}',
      );
    }
    out.headers
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..set(
        HttpHeaders.contentTypeHeader,
        copy.stream.contentType ?? 'application/octet-stream',
      );
    out.contentLength = to - from + 1;
    if (request.method != 'HEAD') {
      await out.addStream(copy.file.openRead(from, to + 1));
    }
    await out.close();
  }

  /// Reads playlist [id], with the address found again when it is refused.
  Future<OpenHttpBody> _songPlaylist(_SongSession session, int id) async {
    // One that came with the answer asks no host. Its parts do, and have the
    // song found again when they are refused.
    if (id == 0 && session.stream.playlist != null) {
      return _SongSession._ownPlaylist(session.stream);
    }
    var renewed = false;
    if (session.stream.expires(_now())) {
      renewed = await session.renew(session.stream);
    }
    for (var attempt = 0; ;) {
      final used = session.stream;
      try {
        return await _http.fetch(
          session.parts.resources[id]!,
          headers: session.headersFor(session.parts.resources[id]!),
          maxBytes: StreamRelay._maxPlaylist,
          timeout: upstreamTimeout,
        );
      } on OpenHttpException catch (error) {
        if (error.kind == OpenHttpFailure.tooLarge || session.closed) {
          rethrow;
        }
        final status = error.statusCode;
        if (_refusedStatuses.contains(status)) {
          if (renewed || !await session.renew(used)) rethrow;
          renewed = true;
        } else if ((status == null || status >= 500) &&
            attempt < songRetryDelays.length) {
          await Future<void>.delayed(songRetryDelays[attempt++]);
        } else {
          rethrow;
        }
      }
    }
  }

  /// Answers one engine request with the bytes of [remote], from as many
  /// requests to its host as that takes.
  Future<void> _serveRemote(HttpRequest request, _SongRemote remote) async {
    final out = request.response;
    final pipe = _attach(remote.session);
    Socket? engine;
    try {
      final head = request.method == 'HEAD';
      var range = head
          ? null
          : _ByteRange.parse(request.headers.value(HttpHeaders.rangeHeader));
      // The end of a file can only be asked for once its length is known.
      if (range != null && range.start < 0 && remote.total == null) {
        await _open(pipe, remote, 0, 0);
        await pipe.upstream?.close();
        if (pipe.ended) return;
      }
      if (range != null && range.start < 0) {
        final total = remote.total;
        range = total == null
            ? null
            : _ByteRange(max(0, total + range.start), total - 1);
      }
      var from = range?.start ?? 0;
      final wantedEnd = range?.end;
      final known = remote.total;
      if (known != null && from >= known) {
        out.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$known');
        out.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        return;
      }
      // What was read before needs no host, neither for its head.
      final here = known != null && (head || remote.held(from) > 0);
      final first = here
          ? null
          : head
          ? await _open(pipe, remote, 0, 0)
          : await _open(pipe, remote, from, wantedEnd, ranged: range != null);
      if (first == null && !here) {
        if (!pipe.ended) out.statusCode = HttpStatus.badGateway;
        return;
      }
      if (first?.error case final status?) {
        out.statusCode = status;
        if (status == HttpStatus.requestedRangeNotSatisfiable) {
          final total = remote.total ?? '*';
          out.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
        }
        return;
      }
      final total = remote.total;
      // The last byte this answer ends with; null reads on to the end of a
      // body whose length the host does not tell.
      final int? end;
      out.headers.chunkedTransferEncoding = false;
      if (range != null && (total != null || first?.windowEnd != null)) {
        end = total == null
            ? first!.windowEnd!
            : min(wantedEnd ?? total - 1, total - 1);
        out.statusCode = HttpStatus.partialContent;
        out.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $from-$end/${total ?? '*'}',
        );
        out.contentLength = end - from + 1;
      } else {
        // Without any length there is no part to name: the file goes whole.
        from = 0;
        end = total == null ? null : total - 1;
        out.statusCode = HttpStatus.ok;
        if (total != null) out.contentLength = total;
      }
      if (total != null) {
        out.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      }
      out.headers.set(
        HttpHeaders.contentTypeHeader,
        remote.contentType ??
            first?.response.headers['content-type'] ??
            'application/octet-stream',
      );
      if (head) return;
      final target = engine = await StreamRelay._detach(out, pipe);
      if (target == null) return;
      await _pump(pipe, remote, first, target, from, end);
    } catch (_) {
      // The host broke off for good; the engine sees a short body.
    } finally {
      remote.session.pipes.remove(pipe);
      if (engine != null) {
        await StreamRelay._finishEngine(engine);
      } else {
        try {
          await out.close();
        } catch (_) {}
      }
      pipe.end();
      await pipe.upstream?.close();
    }
  }

  /// Sends [target] the bytes from [from] to [end], the first from [window]
  /// and the rest from what was read before or further windows. One that
  /// breaks off goes on where it stopped, in the same answer. Without a
  /// target the song is only read.
  Future<void> _pump(
    _Pipe pipe,
    _SongRemote remote,
    _Window? window,
    Socket? target,
    int from,
    int? end,
  ) async {
    var at = from;
    var failures = 0;
    var steady = 0;
    _Window? current = window;
    while (!pipe.ended && (end == null || at <= end)) {
      if (current == null) {
        final here = await remote.read(at, end);
        if (here != null) {
          if (target != null && !await StreamRelay._send(target, pipe, here)) {
            return;
          }
          at += here.length;
          if (at == remote.total) return;
          continue;
        }
      }
      final open = current ??= await _open(pipe, remote, at, end);
      if (open == null || open.error != null) return;
      current = null;
      var whole = true;
      var skip = at - open.start;
      try {
        await for (var bytes in open.response.body) {
          if (skip > 0) {
            final cut = min(skip, bytes.length);
            skip -= cut;
            bytes = bytes.sublist(cut);
          }
          if (end != null && bytes.length > end - at + 1) {
            bytes = bytes.sublist(0, end - at + 1);
          }
          if (bytes.isEmpty) {
            if (end != null && at > end) break;
            continue;
          }
          if (target != null && !await StreamRelay._send(target, pipe, bytes)) {
            return;
          }
          await remote.keep(at, bytes);
          if (target == null && (pipe.ended || !remote.keeps)) return;
          at += bytes.length;
          steady += bytes.length;
          if (steady >= steadyBytes) failures = 0;
        }
      } on OpenHttpException {
        whole = false;
      }
      await open.response.close();
      if (pipe.ended) return;
      final windowEnd = open.windowEnd;
      if (windowEnd == null) {
        // A body without a length ends where it ends.
        if (whole) return;
      } else if (at > windowEnd) {
        // A window that ends short of the file is its last when the host
        // does not say how long the file is.
        if (end == null && open.isLast) return;
        continue;
      }
      if (failures >= songRetryDelays.length) return;
      steady = 0;
      await pipe.wait(songRetryDelays[failures++]);
    }
  }

  static bool _isOfThisDevice(Uri url) =>
      InternetAddress.tryParse(url.host)?.isLoopback ?? false;

  /// Asks the host of [remote] for the bytes from [from], up to [to] or as
  /// many as it answers one request with. An address the host refuses, or
  /// known to have expired, is found again once. Null when nothing answered
  /// or the engine has gone.
  Future<_Window?> _open(
    _Pipe pipe,
    _SongRemote remote,
    int from,
    int? to, {
    bool ranged = true,
  }) async {
    final session = remote.session;
    var renewed = false;
    if (session.stream.expires(_now())) {
      renewed = await session.renew(session.stream);
    }
    for (var attempt = 0; !pipe.ended;) {
      final used = session.stream;
      final chunk = used.rangeBytes;
      final last = remote.total == null ? null : remote.total! - 1;
      final until = [
        ?to,
        ?last,
        if (chunk != null) from + chunk - 1,
      ].fold<int?>(null, (least, value) => min(least ?? value, value));
      final asks = ranged || from > 0 || chunk != null;
      OpenHttpResponse? response;
      try {
        response = await _http.get(
          remote.url,
          headers: {
            ...session.headersFor(remote.url),
            'Accept-Encoding': 'identity',
            if (asks) 'Range': 'bytes=$from-${until ?? ''}',
          },
          timeout: upstreamTimeout,
        );
      } on OpenHttpException {
        // Tried again below.
      }
      pipe.upstream = response;
      if (pipe.ended) {
        await response?.close();
        return null;
      }
      final status = response?.statusCode;
      if (response != null && (status == 200 || status == 206)) {
        final window = _Window.of(response, from);
        if (window == null || !remote.accepts(window.total)) {
          await response.close();
          return null;
        }
        return window;
      }
      await response?.close();
      if (response == null && !renewed && _isOfThisDevice(remote.url)) {
        // The system closes the ports of an app it suspends. Asking for the
        // song again opens them.
        renewed = true;
        if (await session.renew(used)) continue;
      }
      if (_refusedStatuses.contains(status)) {
        if (!renewed) {
          renewed = true;
          if (await session.renew(used)) continue;
        }
        return _Window.failed(response!, status!);
      }
      if (status != null && status < 500 && status != 429) {
        return _Window.failed(response!, status);
      }
      if (attempt < songRetryDelays.length) {
        await pipe.wait(songRetryDelays[attempt++]);
        continue;
      }
      return response == null ? null : _Window.failed(response, status!);
    }
    return null;
  }
}

/// The range an engine asks for. A negative [start] counts from the end.
class _ByteRange {
  const _ByteRange(this.start, this.end);

  final int start;

  /// The last byte wanted; null for the rest of the file.
  final int? end;

  static final _single = RegExp(r'^bytes=(\d*)-(\d*)$');

  /// Null for no range, and for one a server may ignore.
  static _ByteRange? parse(String? header) {
    final match = _single.firstMatch(header?.replaceAll(' ', '') ?? '');
    if (match == null) return null;
    final start = int.tryParse(match.group(1)!);
    final end = int.tryParse(match.group(2)!);
    if (start == null) {
      return end == null || end == 0 ? null : _ByteRange(-end, null);
    }
    return end != null && end < start ? null : _ByteRange(start, end);
  }
}

/// One answer of a song's host.
class _Window {
  _Window._(
    this.response, {
    required this.start,
    this.windowEnd,
    this.total,
    this.error,
  });

  factory _Window.failed(OpenHttpResponse response, int status) {
    final whole = _contentRange.firstMatch(
      response.headers['content-range'] ?? '',
    );
    return _Window._(
      response,
      start: 0,
      total: int.tryParse(whole?.group(3) ?? ''),
      error: status,
    );
  }

  static final _contentRange = RegExp(r'^bytes\s+(?:(\d+)-(\d+)|\*)/(\d+|\*)$');

  /// Reads the head of a 200 or 206; null when it is not the part from
  /// [from] on. A host that ignores the range sends the file from its start.
  static _Window? of(OpenHttpResponse response, int from) {
    if (response.statusCode == HttpStatus.ok) {
      final length = response.contentLength;
      return _Window._(
        response,
        start: 0,
        windowEnd: length == null ? null : length - 1,
        total: length,
      );
    }
    final match = _contentRange.firstMatch(
      response.headers['content-range']?.trim() ?? '',
    );
    final start = int.tryParse(match?.group(1) ?? '');
    final end = int.tryParse(match?.group(2) ?? '');
    if (start != from || end == null || end < from) return null;
    return _Window._(
      response,
      start: from,
      windowEnd: end,
      total: int.tryParse(match!.group(3)!),
    );
  }

  final OpenHttpResponse response;

  /// The first byte of the file the body holds, and its last one; null when
  /// the body has no length.
  final int start;
  final int? windowEnd;

  /// The length of the whole file, when the host says it.
  final int? total;

  /// The status of an answer without the file.
  final int? error;

  bool get isLast =>
      response.statusCode == HttpStatus.ok ||
      (total != null && windowEnd == total! - 1);
}

/// A file of a song the relay reads: the song itself, or a part of its HLS
/// stream.
abstract class _SongRemote {
  _SongRemote(this.session);

  final _SongSession session;
  Uri get url;
  String? get contentType;

  /// The length of the file, once the host told it.
  int? get total;
  set total(int? value);

  /// Takes [bytes] read from [at] on for a copy.
  Future<void> keep(int at, List<int> bytes) => Future.value();

  /// Whether a copy still takes what is read.
  bool get keeps => false;

  /// How many bytes from [at] on were read before and are here.
  int held(int at) => 0;

  /// Some of the bytes from [at] on, up to [end], that were read before;
  /// null when they are not here.
  Future<List<int>?> read(int at, int? end) => Future.value();

  /// Whether a file of [length] bytes is still the one served so far.
  /// Another one cannot go on where that stopped.
  bool accepts(int? length) {
    final known = total;
    if (length == null) return true;
    if (known != null && known != length) {
      _log.w('A renewed address leads to another file; ending the stream');
      return false;
    }
    total = length;
    return true;
  }
}

class _SongFile extends _SongRemote {
  _SongFile(super.session);

  @override
  Uri get url => session.stream.url;

  @override
  String? get contentType => session.stream.contentType;

  @override
  int? get total => session.total;

  @override
  set total(int? value) => session.total = value;

  static const _readAtOnce = 64 * 1024;

  @override
  Future<void> keep(int at, List<int> bytes) =>
      session.keep?.add(at, bytes, total) ?? Future.value();

  @override
  bool get keeps => total != null && !(session.keep?.ended ?? true);

  @override
  int held(int at) => session.keep?.held(at) ?? 0;

  @override
  Future<List<int>?> read(int at, int? end) {
    final count = [
      held(at),
      _readAtOnce,
      if (end != null) end - at + 1,
    ].reduce(min);
    return count <= 0 ? Future.value() : session.keep!.read(at, count);
  }
}

class _SongPart extends _SongRemote {
  _SongPart(super.session, this.id);

  final int id;

  @override
  int? total;

  @override
  Uri get url => session.parts.resources[id]!;

  @override
  String? get contentType => null;
}

/// A song read before an engine asks for it.
class SongFetch {
  SongFetch._(this._session, this.done);

  final _SongSession _session;

  /// Ends with the song read whole, given up or gone to an engine.
  final Future<void> done;

  /// What it is read from now.
  SongStream get stream => _session.stream;

  /// Gives the song up. What was read of it is only kept when it is whole.
  void stop() => _session.close();
}

class _SongSession extends _Session {
  _SongSession(
    super.mediaId,
    super.token,
    this.stream,
    this._renewal,
    this._relay,
  );

  final StreamRelay _relay;
  final SongStreamRenewal _renewal;
  SongStream stream;
  int? total;
  bool closed = false;
  Future<bool>? _renewing;

  /// Makes a copy of what is read.
  SongCopyWriter? keep;
  SongCopy? _copy;

  /// The whole song, once it is on this device.
  SongCopy? get copy => _copy ?? keep?.copy;

  /// The addresses of an HLS song, and the numbers each playlist an engine
  /// has read lists.
  final parts = _HlsParts();
  final listed = <int, List<int>>{};

  /// The headers for [url]. The parts of an HLS song can be on other hosts,
  /// which get no credentials meant for the first.
  Map<String, String> headersFor(Uri url, [SongStream? of]) {
    final song = of ?? stream;
    if (url.host == song.url.host) return song.headers;
    return {
      for (final MapEntry(:key, :value) in song.headers.entries)
        if (!OpenHttp.credentialHeaders.contains(key.toLowerCase())) key: value,
    };
  }

  /// Finds the address again in place of [used], once for every request that
  /// had it refused. False when there is none, or it leads to another kind
  /// of file.
  Future<bool> renew(SongStream used) async {
    if (closed) return false;
    if (!identical(used, stream)) return true;
    return _renewing ??= _renew(used).whenComplete(() => _renewing = null);
  }

  Future<bool> _renew(SongStream used) async {
    try {
      final fresh = await _renewal(used);
      if (closed ||
          fresh.isHls != used.isHls ||
          fresh.container != used.container) {
        return false;
      }
      if (fresh.isHls && !await _moveParts(fresh)) return false;
      stream = fresh;
      return true;
    } catch (error) {
      _log.w('A song address could not be renewed: $error');
      return false;
    }
  }

  static OpenHttpBody _ownPlaylist(SongStream stream) => OpenHttpBody(
    statusCode: HttpStatus.ok,
    headers: const {},
    finalUrl: stream.url,
    bytes: utf8.encode(stream.playlist!),
  );

  /// Reads the playlists an engine has read again from [fresh], so the
  /// addresses in them lead to the same parts. False when they now list
  /// other parts.
  Future<bool> _moveParts(SongStream fresh) async {
    final moved = <int, Uri>{0: fresh.playlistUrl};
    // A playlist is numbered before the parts it lists.
    for (final playlist in listed.keys.toList()..sort()) {
      final numbers = listed[playlist]!;
      final url = moved[playlist] ?? parts.resources[playlist]!;
      final body = playlist == 0 && fresh.playlist != null
          ? _ownPlaylist(fresh)
          : await _relay._http.fetch(
              url,
              headers: headersFor(url, fresh),
              maxBytes: StreamRelay._maxPlaylist,
              timeout: _relay.upstreamTimeout,
            );
      final targets = <Uri>{};
      StreamRelay.rewriteHlsPlaylist(body.text, body.finalUrl, (target, _) {
        targets.add(target);
        return '';
      });
      if (targets.length != numbers.length) return false;
      for (final (index, target) in targets.indexed) {
        moved[numbers[index]] = target;
      }
    }
    moved.forEach(parts.move);
    return true;
  }

  @override
  void close() {
    closed = true;
    super.close();
    unawaited(keep?.close());
  }
}
