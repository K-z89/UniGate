import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:unigate/core/subscription_scheduler.dart';

class _FakeTimer implements Timer {
  _FakeTimer(this.delay, this.callback);

  final Duration delay;
  final void Function() callback;
  bool cancelled = false;
  bool fired = false;

  @override
  void cancel() => cancelled = true;

  @override
  bool get isActive => !cancelled && !fired;

  @override
  int get tick => fired ? 1 : 0;

  void fire() {
    fired = true;
    callback();
  }
}

void main() {
  final now = DateTime(2026, 12, 29, 12);
  const interval = Duration(hours: 12);

  SubscriptionScheduleItem item(
    String id,
    Duration age, {
    int? hintHours,
  }) {
    return SubscriptionScheduleItem(
      profileId: id,
      lastUpdatedMs: now.subtract(age).millisecondsSinceEpoch,
      updateIntervalHours: hintHours,
    );
  }

  group('dueSubscriptions', () {
    test('due when interval elapsed, not before', () {
      final items = <SubscriptionScheduleItem>[
        item('fresh', const Duration(hours: 1)),
        item('due', const Duration(hours: 12)),
        item('overdue', const Duration(days: 3)),
      ];
      final due = dueSubscriptions(items, now: now, globalInterval: interval);
      expect(due.map((e) => e.profileId), <String>['overdue', 'due']);
    });

    test('provider hint overrides global interval', () {
      final items = <SubscriptionScheduleItem>[
        item('hinted', const Duration(hours: 2), hintHours: 1),
        item('hinted-fresh', const Duration(hours: 2), hintHours: 24),
      ];
      final due = dueSubscriptions(items, now: now, globalInterval: interval);
      expect(due.map((e) => e.profileId), <String>['hinted']);
    });

    test('nextCheckDelay is zero when overdue and clamped to interval', () {
      expect(
        nextCheckDelay(
          <SubscriptionScheduleItem>[item('a', const Duration(days: 1))],
          now: now,
          globalInterval: interval,
        ),
        Duration.zero,
      );
      expect(
        nextCheckDelay(
          <SubscriptionScheduleItem>[item('a', Duration.zero)],
          now: now,
          globalInterval: interval,
        ),
        interval,
      );
      expect(
        nextCheckDelay(
          const <SubscriptionScheduleItem>[],
          now: now,
          globalInterval: interval,
        ),
        interval,
      );
      expect(
        nextCheckDelay(
          <SubscriptionScheduleItem>[
            item('a', const Duration(hours: 11)),
          ],
          now: now,
          globalInterval: interval,
        ),
        const Duration(hours: 1),
      );
    });
  });

  group('SubscriptionScheduler', () {
    test('start arms timer, tick refreshes due only, then re-arms', () async {
      var items = <SubscriptionScheduleItem>[
        item('due', const Duration(hours: 13)),
        item('fresh', const Duration(hours: 1)),
      ];
      final refreshed = <String>[];
      final timers = <_FakeTimer>[];
      final scheduler = SubscriptionScheduler(
        loadItems: () async => items,
        refresh: (profileId) async {
          refreshed.add(profileId);
          items = <SubscriptionScheduleItem>[
            item('due', Duration.zero),
            item('fresh', const Duration(hours: 1)),
          ];
        },
        clock: () => now,
        timerFactory: (delay, callback) {
          final timer = _FakeTimer(delay, callback);
          timers.add(timer);
          return timer;
        },
      );

      await scheduler.start(interval);
      expect(timers, hasLength(1));
      expect(timers.single.delay, Duration.zero);

      timers.single.fire();
      await pumpEventQueue();
      expect(refreshed, <String>['due']);
      // Re-armed for the next due profile (fresh in 11h).
      expect(timers, hasLength(2));
      expect(timers.last.delay, const Duration(hours: 11));
      scheduler.stop();
      expect(timers.last.cancelled, isTrue);
    });

    test('reschedule cancels pending timer and uses new interval', () async {
      final timers = <_FakeTimer>[];
      final scheduler = SubscriptionScheduler(
        loadItems: () async => <SubscriptionScheduleItem>[
          item('a', Duration.zero),
        ],
        refresh: (_) async {},
        clock: () => now,
        timerFactory: (delay, callback) {
          final timer = _FakeTimer(delay, callback);
          timers.add(timer);
          return timer;
        },
      );

      await scheduler.start(interval);
      expect(timers.single.delay, interval);

      await scheduler.reschedule(const Duration(hours: 1));
      expect(timers.first.cancelled, isTrue);
      expect(timers, hasLength(2));
      expect(timers.last.delay, const Duration(hours: 1));
      expect(scheduler.interval, const Duration(hours: 1));
      scheduler.stop();
    });

    test('one failing refresh does not block others', () async {
      final refreshed = <String>[];
      final errors = <Object>[];
      final scheduler = SubscriptionScheduler(
        loadItems: () async => <SubscriptionScheduleItem>[
          item('bad', const Duration(days: 1)),
          item('good', const Duration(days: 1)),
        ],
        refresh: (profileId) async {
          if (profileId == 'bad') throw StateError('offline');
          refreshed.add(profileId);
        },
        clock: () => now,
        timerFactory: (delay, callback) => _FakeTimer(delay, callback),
        onError: errors.add,
      );

      await scheduler.start(interval);
      await scheduler.checkNow();
      expect(refreshed, <String>['good']);
      expect(errors, hasLength(1));
      scheduler.stop();
    });

    test('stop prevents further refreshes', () async {
      final refreshed = <String>[];
      final timers = <_FakeTimer>[];
      final scheduler = SubscriptionScheduler(
        loadItems: () async => <SubscriptionScheduleItem>[
          item('due', const Duration(days: 1)),
        ],
        refresh: (profileId) async => refreshed.add(profileId),
        clock: () => now,
        timerFactory: (delay, callback) {
          final timer = _FakeTimer(delay, callback);
          timers.add(timer);
          return timer;
        },
      );

      await scheduler.start(interval);
      scheduler.stop();
      timers.single.fire();
      await pumpEventQueue();
      expect(refreshed, isEmpty);
    });
  });
}
