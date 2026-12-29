import 'package:flutter_test/flutter_test.dart';
import 'package:unigate/core/models.dart';

void main() {
  group('SubscriptionInfo math', () {
    test('remaining and used fraction', () {
      const sub = SubscriptionInfo(
        upload: 100,
        download: 300,
        total: 1000,
      );
      expect(sub.used, 400);
      expect(sub.remainingBytes, 600);
      expect(sub.usedFraction, 0.4);
      expect(sub.isUnlimited, isFalse);
    });

    test('remaining clamps at zero when over quota', () {
      const sub = SubscriptionInfo(upload: 600, download: 600, total: 1000);
      expect(sub.remainingBytes, 0);
      expect(sub.usedFraction, 1.0);
    });

    test('total zero means unlimited', () {
      const sub = SubscriptionInfo(upload: 10, download: 20, total: 0);
      expect(sub.isUnlimited, isTrue);
      expect(sub.remainingBytes, isNull);
      expect(sub.usedFraction, isNull);
    });

    test('days to expiry rounds up, zero when expired', () {
      final now = DateTime.utc(2026, 12, 29, 12);
      final inTenDays = now.add(const Duration(days: 10, hours: 1));
      final sub = SubscriptionInfo(
        expire: inTenDays.millisecondsSinceEpoch ~/ 1000,
      );
      expect(sub.daysToExpiry(now), 11);
      expect(sub.isExpiredAt(now), isFalse);

      final past = SubscriptionInfo(
        expire:
            now.subtract(const Duration(days: 1)).millisecondsSinceEpoch ~/
                1000,
      );
      expect(past.daysToExpiry(now), 0);
      expect(past.isExpiredAt(now), isTrue);
    });

    test('no expiry means null days and not expired', () {
      const sub = SubscriptionInfo();
      expect(sub.daysToExpiry(DateTime.utc(2026)), isNull);
      expect(sub.isExpiredAt(DateTime.utc(2026)), isFalse);
    });

    test('fromJson parses bridge payload', () {
      final sub = SubscriptionInfo.fromJson(<String, dynamic>{
        'upload': 1,
        'download': 2,
        'total': 3,
        'expire': 1893456000,
        'title': 'Plan',
        'updateInterval': 12,
        'supportUrl': 'https://example.com/support',
        'webPageUrl': 'https://example.com',
      });
      expect(sub.total, 3);
      expect(sub.title, 'Plan');
      expect(sub.updateIntervalHours, 12);
    });
  });
}
