import 'dart:async';

/// Starts requests one after another, at least [gap] apart, for a service
/// that counts them.
class RequestPace {
  RequestPace(this.gap);

  final Duration gap;
  Future<void> _turn = Future.value();

  Future<T> run<T>(Future<T> Function() request) async {
    final turn = _turn;
    final next = Completer<void>();
    _turn = next.future;
    await turn;
    if (gap == Duration.zero) {
      next.complete();
    } else {
      Timer(gap, next.complete);
    }
    return request();
  }
}
