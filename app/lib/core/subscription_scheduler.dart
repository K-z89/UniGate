import 'dart:async';

/// One subscription profile's scheduling inputs.
class SubscriptionScheduleItem {
  const SubscriptionScheduleItem({
    required this.profileId,
    required this.lastUpdatedMs,
    this.updateIntervalHours,
  });

  final String profileId;

  /// Epoch ms of the last successful refresh (or profile creation).
  final int lastUpdatedMs;

  /// Provider-advertised `profile-update-interval` hint, if any. When
  /// present and positive it overrides the user's global interval for this
  /// profile.
  final int? updateIntervalHours;

  Duration effectiveInterval(Duration globalInterval) {
    final hint = updateIntervalHours;
    if (hint != null && hint > 0) return Duration(hours: hint);
    return globalInterval;
  }

  DateTime dueAt(Duration globalInterval) =>
      DateTime.fromMillisecondsSinceEpoch(lastUpdatedMs)
          .add(effectiveInterval(globalInterval));

  bool isDue(DateTime now, Duration globalInterval) =>
      !now.isBefore(dueAt(globalInterval));
}

/// Pure due-check: profiles whose effective interval has elapsed by [now],
/// oldest-due first.
List<SubscriptionScheduleItem> dueSubscriptions(
  List<SubscriptionScheduleItem> items, {
  required DateTime now,
  required Duration globalInterval,
}) {
  final due = items.where((item) => item.isDue(now, globalInterval)).toList()
    ..sort(
      (a, b) => a.dueAt(globalInterval).compareTo(b.dueAt(globalInterval)),
    );
  return due;
}

/// Delay until the next profile becomes due, clamped to
/// `[Duration.zero, globalInterval]`. With no profiles the scheduler simply
/// re-checks after one global interval (a profile may be imported by then;
/// imports also reschedule explicitly).
Duration nextCheckDelay(
  List<SubscriptionScheduleItem> items, {
  required DateTime now,
  required Duration globalInterval,
}) {
  if (items.isEmpty) return globalInterval;
  var earliest = items.first.dueAt(globalInterval);
  for (final item in items.skip(1)) {
    final due = item.dueAt(globalInterval);
    if (due.isBefore(earliest)) earliest = due;
  }
  final delay = earliest.difference(now);
  if (delay.isNegative) return Duration.zero;
  return delay > globalInterval ? globalInterval : delay;
}

typedef SubscriptionItemsLoader = Future<List<SubscriptionScheduleItem>>
    Function();
typedef SubscriptionRefresher = Future<void> Function(String profileId);
typedef SchedulerTimerFactory = Timer Function(
  Duration delay,
  void Function() callback,
);

/// Timer-driven subscription auto-update.
///
/// The scheduler owns no network or storage code: [loadItems] supplies the
/// current subscription profiles and [refresh] refreshes one profile (the
/// app wires these to SQLite + the core bridge; tests inject fakes, so no
/// network runs in tests). [start]/[reschedule] (re)arm a single timer for
/// the earliest due time based on the stored interval; changing the setting
/// calls [reschedule], which cancels the pending timer first. After each
/// tick the due profiles are refreshed sequentially and the timer is
/// re-armed from the refreshed state. Overlapping ticks never run two
/// refresh passes at once.
class SubscriptionScheduler {
  SubscriptionScheduler({
    required SubscriptionItemsLoader loadItems,
    required SubscriptionRefresher refresh,
    DateTime Function()? clock,
    SchedulerTimerFactory? timerFactory,
    void Function(Object error)? onError,
  })  : _loadItems = loadItems,
        _refresh = refresh,
        _clock = clock ?? DateTime.now,
        _timerFactory = timerFactory ?? Timer.new,
        _onError = onError;

  final SubscriptionItemsLoader _loadItems;
  final SubscriptionRefresher _refresh;
  final DateTime Function() _clock;
  final SchedulerTimerFactory _timerFactory;
  final void Function(Object error)? _onError;

  Timer? _timer;
  Duration? _interval;
  bool _running = false;
  bool _refreshing = false;

  bool get isRunning => _running;
  Duration? get interval => _interval;

  /// Starts (or restarts) scheduling with [interval] from the stored
  /// setting. Overdue subscriptions refresh on the first tick, which is
  /// scheduled with zero delay.
  Future<void> start(Duration interval) async {
    _running = true;
    _interval = interval;
    await _arm();
  }

  /// Cancels the pending timer and re-arms with the new [interval]. Safe to
  /// call when not running (starts scheduling).
  Future<void> reschedule(Duration interval) async {
    _timer?.cancel();
    _timer = null;
    _running = true;
    _interval = interval;
    await _arm();
  }

  void stop() {
    _running = false;
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _arm() async {
    _timer?.cancel();
    _timer = null;
    if (!_running) return;
    final interval = _interval;
    if (interval == null || interval <= Duration.zero) return;
    Duration delay;
    try {
      final items = await _loadItems();
      delay = nextCheckDelay(items, now: _clock(), globalInterval: interval);
    } on Object catch (e) {
      _onError?.call(e);
      delay = interval;
    }
    if (!_running) return;
    _timer = _timerFactory(delay, () {
      unawaited(_tick());
    });
  }

  Future<void> _tick() async {
    if (!_running || _refreshing) return;
    final interval = _interval;
    if (interval == null) return;
    _refreshing = true;
    try {
      final items = await _loadItems();
      final due = dueSubscriptions(
        items,
        now: _clock(),
        globalInterval: interval,
      );
      for (final item in due) {
        if (!_running) break;
        try {
          await _refresh(item.profileId);
        } on Object catch (e) {
          // One failing subscription (offline, provider down) must not
          // block the others; it stays due and is retried next tick.
          _onError?.call(e);
        }
      }
    } on Object catch (e) {
      _onError?.call(e);
    } finally {
      _refreshing = false;
    }
    await _arm();
  }

  /// Runs one due-check immediately (used after import and in tests).
  Future<void> checkNow() => _tick();
}
