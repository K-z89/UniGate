import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unigate/core/models.dart';
import 'package:unigate/core/providers.dart';
import 'package:unigate/features/home/home_screen.dart';
import 'package:unigate/features/profiles/profiles_screen.dart';
import 'package:unigate/features/shared/state_views.dart';
import 'package:unigate/l10n/app_strings.dart';

Widget _harness(Widget child, {Locale locale = const Locale('en')}) {
  return MaterialApp(
    locale: locale,
    supportedLocales: AppStrings.supportedLocales,
    localizationsDelegates: const <LocalizationsDelegate<Object>>[
      AppStrings.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Scaffold(body: ListView(children: <Widget>[child])),
  );
}

ConnectPanel _panel(
  ConnectionState connection, {
  bool canConnect = true,
  VoidCallback? onPrimary,
  VoidCallback? onCancel,
  VoidCallback? onRetry,
}) {
  return ConnectPanel(
    connection: connection,
    canConnect: canConnect,
    onPrimary: onPrimary ?? () {},
    onCancel: onCancel ?? () {},
    onRetry: onRetry ?? () {},
  );
}

void main() {
  testWidgets('connect panel: idle, connecting+cancel, disconnecting',
      (tester) async {
    var cancelled = 0;
    await tester.pumpWidget(_harness(_panel(const ConnectionState())));
    expect(find.text('Connect'), findsWidgets);
    expect(find.text('Cancel connection'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.pumpWidget(
      _harness(
        _panel(
          const ConnectionState(
            busy: true,
            phase: ConnectionPhase.connecting,
            pendingNodeName: 'Germany 1',
          ),
          onCancel: () => cancelled++,
        ),
      ),
    );
    expect(find.text('Connecting...'), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.text('Cancel connection'));
    expect(cancelled, 1);

    // Disconnecting is not cancellable and must not say "Connecting".
    await tester.pumpWidget(
      _harness(
        _panel(
          const ConnectionState(
            running: true,
            busy: true,
            phase: ConnectionPhase.disconnecting,
          ),
        ),
      ),
    );
    expect(find.text('Disconnecting...'), findsWidgets);
    expect(find.text('Cancel connection'), findsNothing);
  });

  testWidgets('connect panel: probing and switching labels', (tester) async {
    await tester.pumpWidget(
      _harness(
        _panel(
          const ConnectionState(
            busy: true,
            phase: ConnectionPhase.probing,
            lastAttemptAutoPilot: true,
          ),
        ),
      ),
    );
    expect(find.text('Finding the fastest node...'), findsWidgets);

    await tester.pumpWidget(
      _harness(
        _panel(
          const ConnectionState(
            running: true,
            busy: true,
            phase: ConnectionPhase.switching,
          ),
        ),
      ),
    );
    expect(find.text('Switching node...'), findsWidgets);
  });

  testWidgets('connect panel: error shows retry and expandable details',
      (tester) async {
    var retries = 0;
    await tester.pumpWidget(
      _harness(
        _panel(
          const ConnectionState(error: 'core exploded: code 42'),
          onRetry: () => retries++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Connection failed'), findsOneWidget);
    // Raw detail hidden until asked for.
    expect(find.textContaining('core exploded'), findsNothing);
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.textContaining('core exploded'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    expect(retries, 1);
  });

  testWidgets('connect panel: no node disables connect, no silent tap',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _harness(
        _panel(const ConnectionState(), canConnect: false, onPrimary: () {
          taps++;
        }),
      ),
    );
    final button = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(button.onPressed, isNull);
    await tester.tap(find.byType(FilledButton), warnIfMissed: false);
    expect(taps, 0);
  });

  testWidgets('connect panel fits narrow RTL (fa) without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _harness(
        _panel(
          const ConnectionState(
            busy: true,
            phase: ConnectionPhase.probing,
            error: 'x',
          ),
        ),
        locale: const Locale('fa'),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
      Directionality.of(tester.element(find.byType(ConnectPanel))),
      TextDirection.rtl,
    );
    expect(find.text('لغو اتصال'), findsOneWidget);
  });

  testWidgets('empty and busy states render action and progress',
      (tester) async {
    var actions = 0;
    await tester.pumpWidget(
      _harness(
        Column(
          children: <Widget>[
            EmptyState(
              icon: Icons.folder_off_outlined,
              title: 'No profiles yet',
              message: 'Import one',
              actionLabel: 'Add profile',
              onAction: () => actions++,
            ),
            const BusyBanner(label: 'Testing 3 node(s)...'),
          ],
        ),
      ),
    );
    expect(find.text('No profiles yet'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await tester.tap(find.text('Add profile'));
    expect(actions, 1);
  });

  testWidgets('node card probing slot keeps the same width as ping buttons',
      (tester) async {
    const node = NodeProfile(
      id: 'n1',
      profileId: 'p1',
      name: 'Germany 1',
      protocol: 'vless',
      server: 'de.example.com',
      port: 443,
      secretKey: 'k',
    );
    Widget card({required bool probing}) => _harness(
          NodeCard(
            node: node,
            selected: false,
            latencyText: probing ? '  •  …' : '',
            probing: probing,
            onTap: () {},
            onTcpPing: () {},
            onRealDelay: () {},
          ),
        );
    await tester.pumpWidget(card(probing: false));
    await tester.pumpAndSettle();
    final idleHeight = tester.getSize(find.byType(NodeCard)).height;
    expect(find.byIcon(Icons.network_ping), findsOneWidget);

    await tester.pumpWidget(card(probing: true));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(Icons.network_ping), findsNothing);
    // No layout jump when probing starts.
    expect(tester.getSize(find.byType(NodeCard)).height, idleHeight);
  });
}
