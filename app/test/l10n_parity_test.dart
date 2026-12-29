import 'package:flutter_test/flutter_test.dart';
import 'package:unigate/l10n/app_strings.dart';

void main() {
  test('EN and FA have identical key sets', () {
    expect(AppStrings.enKeys, AppStrings.faKeys);
  });

  test('all strings are non-empty in both locales', () {
    for (final entry in AppStrings.enMap.entries) {
      expect(entry.value.trim(), isNotEmpty, reason: 'en ${entry.key}');
    }
    for (final entry in AppStrings.faMap.entries) {
      expect(entry.value.trim(), isNotEmpty, reason: 'fa ${entry.key}');
    }
  });
}
