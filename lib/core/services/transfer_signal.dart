import 'dart:async';

/// Workers test their queue condition synchronously before awaiting [next].
/// All current waiters recheck it after a queue, download or cancellation event.
class TransferSignal {
  Completer<void>? _waiting;

  Future<void> get next => (_waiting ??= Completer<void>()).future;

  void notify() {
    final waiting = _waiting;
    _waiting = null;
    waiting?.complete();
  }
}
