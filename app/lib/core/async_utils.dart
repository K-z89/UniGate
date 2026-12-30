import 'dart:async';

/// Runs [task] over [items] with at most [concurrency] in flight,
/// preserving input order in the result.
///
/// Used for secure-storage reads/writes during import, refresh, delete
/// and probe preparation: the old code awaited each platform-channel
/// call sequentially, so a 500-node subscription meant 500 serial
/// round trips (each a Windows Credential Manager / DPAPI hit) while
/// the UI sat on a spinner. Bounded parallelism keeps the platform
/// store from being flooded while removing the serial latency.
Future<List<R>> mapBounded<T, R>(
  List<T> items,
  int concurrency,
  Future<R> Function(T item, int index) task,
) async {
  if (items.isEmpty) return <R>[];
  final limit = concurrency < 1 ? 1 : concurrency;
  final results = List<R?>.filled(items.length, null);
  var next = 0;
  Future<void> worker() async {
    while (true) {
      final index = next++;
      if (index >= items.length) return;
      results[index] = await task(items[index], index);
    }
  }

  final workers = limit < items.length ? limit : items.length;
  await Future.wait<void>(<Future<void>>[
    for (var i = 0; i < workers; i++) worker(),
  ]);
  return results.cast<R>();
}
