import 'package:flutter_test/flutter_test.dart';
import 'package:unigate/core/models.dart';
import 'package:unigate/core/traffic.dart';

void main() {
  group('aggregateTraffic', () {
    final now = DateTime(2026, 12, 29, 12);

    test('daily, weekly and total with session bytes', () {
      final rows = <UsageDay>[
        const UsageDay(day: '2026-12-29', upBytes: 100, downBytes: 200),
        const UsageDay(day: '2026-12-28', upBytes: 10, downBytes: 20),
        const UsageDay(day: '2026-12-23', upBytes: 1, downBytes: 2),
        const UsageDay(day: '2026-12-01', upBytes: 1000, downBytes: 2000),
      ];
      final summary = aggregateTraffic(
        rows,
        now: now,
        sessionUpBytes: 5,
        sessionDownBytes: 7,
      );
      expect(summary.today.upBytes, 105);
      expect(summary.today.downBytes, 207);
      expect(summary.weekUpBytes, 116);
      expect(summary.weekDownBytes, 229);
      expect(summary.totalUpBytes, 1116);
      expect(summary.totalDownBytes, 2229);
      expect(summary.totalBytes, 3345);
    });

    test('7-day window is zero-filled and ordered oldest first', () {
      final summary = aggregateTraffic(const <UsageDay>[], now: now);
      expect(summary.last7Days.length, 7);
      expect(summary.last7Days.first.day, '2026-12-23');
      expect(summary.last7Days.last.day, '2026-12-29');
      expect(summary.last7Days.every((d) => d.totalBytes == 0), isTrue);
      expect(summary.weekTotalBytes, 0);
    });

    test('rows outside window count toward total but not week', () {
      final rows = <UsageDay>[
        const UsageDay(day: '2026-12-22', upBytes: 50, downBytes: 50),
      ];
      final summary = aggregateTraffic(rows, now: now);
      expect(summary.weekTotalBytes, 0);
      expect(summary.totalBytes, 100);
    });

    test('duplicate day rows are merged', () {
      final rows = <UsageDay>[
        const UsageDay(day: '2026-12-29', upBytes: 1, downBytes: 2),
        const UsageDay(day: '2026-12-29', upBytes: 3, downBytes: 4),
      ];
      final summary = aggregateTraffic(rows, now: now);
      expect(summary.today.totalBytes, 10);
    });
  });

  group('formatBytes', () {
    test('formats units', () {
      expect(formatBytes(512), '512 B');
      expect(formatBytes(2048), '2.0 KB');
      expect(formatBytes(5 * 1024 * 1024), '5.0 MB');
      expect(formatBytes(3 * 1024 * 1024 * 1024), '3.0 GB');
    });
  });
}
