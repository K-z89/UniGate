import 'models.dart';

String dayKey(DateTime date) {
  final local = date.toLocal();
  final y = local.year.toString().padLeft(4, '0');
  final m = local.month.toString().padLeft(2, '0');
  final d = local.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

class TrafficSummary {
  const TrafficSummary({
    required this.today,
    required this.last7Days,
    required this.weekUpBytes,
    required this.weekDownBytes,
    required this.totalUpBytes,
    required this.totalDownBytes,
  });

  final UsageDay today;
  final List<UsageDay> last7Days;
  final int weekUpBytes;
  final int weekDownBytes;
  final int totalUpBytes;
  final int totalDownBytes;

  int get weekTotalBytes => weekUpBytes + weekDownBytes;
  int get totalBytes => totalUpBytes + totalDownBytes;
}

TrafficSummary aggregateTraffic(
  List<UsageDay> rows, {
  required DateTime now,
  int sessionUpBytes = 0,
  int sessionDownBytes = 0,
}) {
  final byDay = <String, UsageDay>{};
  var totalUp = sessionUpBytes;
  var totalDown = sessionDownBytes;
  for (final row in rows) {
    final existing = byDay[row.day];
    byDay[row.day] =
        existing == null ? row : existing.plus(row.upBytes, row.downBytes);
    totalUp += row.upBytes;
    totalDown += row.downBytes;
  }

  final todayDate = DateTime(now.year, now.month, now.day);
  final last7 = <UsageDay>[];
  var weekUp = 0;
  var weekDown = 0;
  for (var offset = 6; offset >= 0; offset--) {
    final date = todayDate.subtract(Duration(days: offset));
    final key = dayKey(date);
    var entry = byDay[key] ?? UsageDay(day: key, upBytes: 0, downBytes: 0);
    if (offset == 0) {
      entry = entry.plus(sessionUpBytes, sessionDownBytes);
    }
    last7.add(entry);
    weekUp += entry.upBytes;
    weekDown += entry.downBytes;
  }

  return TrafficSummary(
    today: last7.last,
    last7Days: last7,
    weekUpBytes: weekUp,
    weekDownBytes: weekDown,
    totalUpBytes: totalUp,
    totalDownBytes: totalDown,
  );
}

String formatBytes(num bytes) {
  if (bytes < 1024) return '${bytes.toInt()} B';
  const units = <String>['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = units.first;
  for (final u in units) {
    unit = u;
    if (value < 1024) break;
    value /= 1024;
  }
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} $unit';
}

String formatBps(num bps) => '${formatBytes(bps)}/s';

String formatDuration(Duration duration) {
  final h = duration.inHours.toString().padLeft(2, '0');
  final m = (duration.inMinutes % 60).toString().padLeft(2, '0');
  final s = (duration.inSeconds % 60).toString().padLeft(2, '0');
  return '$h:$m:$s';
}

/// Tracks one connection session's cumulative core counters and flushes the
/// unflushed delta into `usage_daily` exactly once per byte.
///
/// The core reports cumulative uplink/downlink bytes for the running engine
/// (reset on each start). [observe] records the latest totals; [flush]
/// writes only the delta since the previous flush and advances the baseline,
/// so a second flush (double disconnect, disconnect after an error path,
/// app-shell teardown racing the button) writes nothing. If the counters
/// move backwards the engine must have restarted, so the current totals are
/// treated as a fresh session's bytes rather than a negative delta.
class SessionTrafficTracker {
  bool _active = false;
  int _observedUp = 0;
  int _observedDown = 0;
  int _flushedUp = 0;
  int _flushedDown = 0;

  bool get isActive => _active;
  int get observedUpBytes => _observedUp;
  int get observedDownBytes => _observedDown;
  int get flushedUpBytes => _flushedUp;
  int get flushedDownBytes => _flushedDown;

  /// Bytes seen this session that are not yet in `usage_daily`. This is the
  /// amount the UI should add on top of stored rows; after [flush] it is 0,
  /// which prevents double-counting flushed bytes.
  int get pendingUpBytes => _delta(_observedUp, _flushedUp);
  int get pendingDownBytes => _delta(_observedDown, _flushedDown);

  static int _delta(int observed, int flushed) =>
      observed >= flushed ? observed - flushed : observed;

  /// Starts tracking a new session. Any pending bytes from a previous
  /// session must have been flushed by the caller first; beginning resets
  /// the baselines so stale counters are never attributed to the new
  /// session.
  void begin() {
    _active = true;
    _observedUp = 0;
    _observedDown = 0;
    _flushedUp = 0;
    _flushedDown = 0;
  }

  void observe(int upTotalBytes, int downTotalBytes) {
    if (!_active) return;
    // A counter moving backwards means the engine restarted and reset its
    // totals: the already-flushed baseline no longer applies to the new
    // totals, and pending becomes the new session's bytes so far.
    if (upTotalBytes < _observedUp) _flushedUp = 0;
    if (downTotalBytes < _observedDown) _flushedDown = 0;
    _observedUp = upTotalBytes;
    _observedDown = downTotalBytes;
  }

  /// Flushes pending bytes for [day] through [sink] (normally
  /// `AppDatabase.addUsage`). Returns the flushed amounts; a repeat call
  /// with no new observations returns zeros and does not call [sink].
  /// The baseline only advances after [sink] succeeds, so a failed write
  /// can be retried without losing or duplicating bytes.
  Future<({int upBytes, int downBytes})> flush(
    String day,
    Future<void> Function(String day, int upBytes, int downBytes) sink,
  ) async {
    final up = pendingUpBytes;
    final down = pendingDownBytes;
    if (up == 0 && down == 0) {
      return (upBytes: 0, downBytes: 0);
    }
    await sink(day, up, down);
    _flushedUp = _observedUp;
    _flushedDown = _observedDown;
    return (upBytes: up, downBytes: down);
  }

  /// Ends the session after flushing. Pending bytes that could not be
  /// flushed are dropped from the tracker (the caller logs the failure);
  /// they are never carried into the next session.
  void end() {
    _active = false;
    _observedUp = 0;
    _observedDown = 0;
    _flushedUp = 0;
    _flushedDown = 0;
  }
}
