import 'package:flutter_test/flutter_test.dart';
import 'package:unigate/core/models.dart';
import 'package:unigate/core/traffic.dart';

void main() {
  group('SessionTrafficTracker', () {
    test('flush writes session bytes once; double flush is a no-op', () async {
      final tracker = SessionTrafficTracker()..begin();
      tracker.observe(100, 250);
      tracker.observe(400, 900);

      final writes = <(String, int, int)>[];
      Future<void> sink(String day, int up, int down) async {
        writes.add((day, up, down));
      }

      final first = await tracker.flush('2026-12-29', sink);
      expect(first.upBytes, 400);
      expect(first.downBytes, 900);
      expect(tracker.pendingUpBytes, 0);
      expect(tracker.pendingDownBytes, 0);

      final second = await tracker.flush('2026-12-29', sink);
      expect(second.upBytes, 0);
      expect(second.downBytes, 0);
      expect(writes, <(String, int, int)>[('2026-12-29', 400, 900)]);
    });

    test('incremental flushes only write the new delta', () async {
      final tracker = SessionTrafficTracker()..begin();
      final writes = <(int, int)>[];
      Future<void> sink(String day, int up, int down) async {
        writes.add((up, down));
      }

      tracker.observe(100, 100);
      await tracker.flush('2026-12-29', sink);
      tracker.observe(150, 400);
      final second = await tracker.flush('2026-12-29', sink);
      expect(second.upBytes, 50);
      expect(second.downBytes, 300);
      expect(writes, <(int, int)>[(100, 100), (50, 300)]);
    });

    test('failed flush keeps bytes pending for retry', () async {
      final tracker = SessionTrafficTracker()..begin();
      tracker.observe(10, 20);
      await expectLater(
        tracker.flush('2026-12-29', (day, up, down) async {
          throw StateError('db locked');
        }),
        throwsStateError,
      );
      expect(tracker.pendingUpBytes, 10);
      expect(tracker.pendingDownBytes, 20);

      final retried =
          await tracker.flush('2026-12-29', (day, up, down) async {});
      expect(retried.upBytes, 10);
      expect(tracker.pendingUpBytes, 0);
    });

    test('counter reset after engine restart counts new totals only', () async {
      final tracker = SessionTrafficTracker()..begin();
      tracker.observe(1000, 2000);
      await tracker.flush('2026-12-29', (day, up, down) async {});
      tracker.observe(30, 40);
      expect(tracker.pendingUpBytes, 30);
      expect(tracker.pendingDownBytes, 40);
    });

    test('observe before begin / after end is ignored', () {
      final tracker = SessionTrafficTracker();
      tracker.observe(500, 500);
      expect(tracker.pendingUpBytes, 0);
      tracker
        ..begin()
        ..observe(5, 6)
        ..end()
        ..observe(999, 999);
      expect(tracker.pendingUpBytes, 0);
      expect(tracker.isActive, isFalse);
    });

    test('aggregation after flush matches pre-flush session totals', () async {
      final now = DateTime(2026, 12, 29, 12);
      final stored = <UsageDay>[
        const UsageDay(day: '2026-12-29', upBytes: 100, downBytes: 200),
        const UsageDay(day: '2026-12-25', upBytes: 10, downBytes: 20),
      ];
      final tracker = SessionTrafficTracker()..begin();
      tracker.observe(7, 11);

      final before = aggregateTraffic(
        stored,
        now: now,
        sessionUpBytes: tracker.pendingUpBytes,
        sessionDownBytes: tracker.pendingDownBytes,
      );

      final rows = List<UsageDay>.of(stored);
      await tracker.flush(dayKey(now), (day, up, down) async {
        final index = rows.indexWhere((row) => row.day == day);
        rows[index] = rows[index].plus(up, down);
      });
      final after = aggregateTraffic(
        rows,
        now: now,
        sessionUpBytes: tracker.pendingUpBytes,
        sessionDownBytes: tracker.pendingDownBytes,
      );

      expect(after.today.upBytes, before.today.upBytes);
      expect(after.today.downBytes, before.today.downBytes);
      expect(after.weekTotalBytes, before.weekTotalBytes);
      expect(after.totalBytes, before.totalBytes);
      expect(after.today.upBytes, 107);
      expect(after.today.downBytes, 211);
    });
  });
}
