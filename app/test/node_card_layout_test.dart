import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unigate/core/models.dart';
import 'package:unigate/features/profiles/profiles_screen.dart';
import 'package:unigate/l10n/app_strings.dart';

Widget _harness(Locale locale) {
  const node = NodeProfile(
    id: 'n1',
    profileId: 'p1',
    name: 'Germany Frankfurt Premium Gaming Node Number One With Long Name',
    protocol: 'vless',
    server: 'very-long-hostname.de.example.com',
    port: 443,
    secretKey: 'k',
  );
  return MaterialApp(
    locale: locale,
    supportedLocales: AppStrings.supportedLocales,
    localizationsDelegates: const <LocalizationsDelegate<Object>>[
      AppStrings.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Scaffold(
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 112),
        children: <Widget>[
          NodeCard(
            node: node,
            selected: true,
            latencyText: '  •  123 ms',
            probing: false,
            onTap: () {},
            onTcpPing: () {},
            onRealDelay: () {},
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () {},
        child: const Icon(Icons.add),
      ),
    ),
  );
}

void main() {
  for (final locale in <Locale>[const Locale('en'), const Locale('fa')]) {
    testWidgets(
      'node card fits 360dp width without overflow (${locale.languageCode})',
      (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(_harness(locale));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);

        // The name gets a wide single line (ellipsis), not a narrow
        // column wrapping one word per line.
        final nameFinder = find.textContaining('Germany Frankfurt');
        expect(nameFinder, findsOneWidget);
        final nameSize = tester.getSize(nameFinder);
        expect(nameSize.width, greaterThan(150));
        expect(nameSize.height, lessThan(40));
        final nameText = tester.widget<Text>(nameFinder);
        expect(nameText.maxLines, 1);
        expect(nameText.overflow, TextOverflow.ellipsis);

        // Ping actions are fully inside the viewport and clear of
        // the FAB at rest.
        final fabRect = tester.getRect(find.byType(FloatingActionButton));
        for (final icon in <IconData>[
          Icons.network_ping,
          Icons.timer_outlined
        ]) {
          final rect = tester.getRect(find.byIcon(icon));
          expect(rect.right, lessThanOrEqualTo(360));
          expect(rect.overlaps(fabRect), isFalse);
        }
      },
    );
  }
}
