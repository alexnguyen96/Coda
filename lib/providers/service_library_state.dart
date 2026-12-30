import 'package:flutter/foundation.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_session.dart';

/// Whether an account at a service is linked, and how its library fares.
@immutable
class ServiceLibraryState {
  const ServiceLibraryState({
    this.loaded = false,
    this.user,
    this.library = ServiceLibrary.empty,
    this.waiting = false,
    this.byCode = false,
    this.code,
    this.connecting = false,
    this.playsSongs = false,
    this.syncing = false,
    this.step = ServiceStep.playlists,
    this.done = 0,
    this.total = 0,
    this.problem,
    this.status,
  });

  /// Whether the stored sign-in has been read.
  final bool loaded;

  /// Who is signed in; null when nobody is.
  final String? user;
  final ServiceLibrary library;

  /// Whether the service has yet to hear what the person says to the
  /// sign-in.
  final bool waiting;

  /// Whether they say it by entering [code], which takes a moment to come.
  final bool byCode;
  final SpotifyCode? code;
  final bool connecting;
  final bool syncing;

  /// What a sync is reading, and how far it is. The total is 0 while that is
  /// not known.
  final ServiceStep step;
  final int done;
  final int total;

  /// Why the last sign-in or sync failed.
  final ServiceProblem? problem;

  /// The number the service gave [problem], if any.
  final int? status;

  /// Whether songs can play with the sign-in, which takes that of the
  /// service's own app.
  final bool playsSongs;

  bool get connected => user != null;

  ServiceLibraryState copyWith({
    bool? loaded,
    String? Function()? user,
    ServiceLibrary? library,
    bool? waiting,
    bool? byCode,
    SpotifyCode? code,
    bool? connecting,
    bool? playsSongs,
    bool? syncing,
    ServiceStep? step,
    int? done,
    int? total,
    ServiceProblem? Function()? problem,
    int? status,
  }) => ServiceLibraryState(
    loaded: loaded ?? this.loaded,
    user: user == null ? this.user : user(),
    library: library ?? this.library,
    waiting: waiting ?? this.waiting,
    byCode: waiting != false && (byCode ?? this.byCode),
    code: waiting == false ? null : code ?? this.code,
    connecting: connecting ?? this.connecting,
    playsSongs: playsSongs ?? this.playsSongs,
    syncing: syncing ?? this.syncing,
    step: step ?? this.step,
    done: done ?? this.done,
    total: total ?? this.total,
    problem: problem == null ? this.problem : problem(),
    status: problem == null ? this.status : status,
  );
}
