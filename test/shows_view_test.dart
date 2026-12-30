import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trackmate_app/api/trackmate_client.dart';
import 'package:trackmate_app/screens/home_screen.dart';
import 'package:trackmate_app/state/status_provider.dart';
import 'package:trackmate_app/widgets/shows_view.dart';

void main() {
  testWidgets('ShowsView defaults Dance OFF, Tune ON, and starts/stops shows',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final requests = <({String path, Map<String, dynamic>? body})>[];
    final mockClient = MockClient((req) async {
      Map<String, dynamic>? body;
      if (req.body.isNotEmpty) {
        body = jsonDecode(req.body) as Map<String, dynamic>;
      }
      requests.add((path: req.url.path, body: body));
      return http.Response(
        jsonEncode({'ok': true, 'message': 'Started Birthday'}),
        200,
      );
    });

    final api = TrackMateClient(
      baseUrl: 'http://trackmate:8090',
      token: 'master-tok',
      httpClient: mockClient,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [clientProvider.overrideWithValue(api)],
        child: const MaterialApp(
          home: Scaffold(
            body: ShowsView(online: true, activeShowName: null),
          ),
        ),
      ),
    );

    // Defaults: Dance OFF, Tune ON
    final switches =
        tester.widgetList<SwitchListTile>(find.byType(SwitchListTile)).toList();
    expect(switches.length, 2);
    expect(switches[0].value, isFalse); // Dance
    expect(switches[1].value, isTrue); // Tune

    // Tap Birthday tile -> POST /api/show/start with dance=false, tune=true
    await tester.tap(find.text('Birthday'));
    await tester.pumpAndSettle();

    expect(requests.length, 1);
    expect(requests[0].path, '/api/show/start');
    expect(requests[0].body?['name'], 'birthday');
    expect(requests[0].body?['dance'], isFalse);
    expect(requests[0].body?['tune'], isTrue);
    expect(requests[0].body?['quiet_override'], isTrue);
    expect(requests[0].body?['source'], 'app');

    // Dismiss snackbar, toggle Tune OFF, tap Christmas -> quiet_override=false
    ScaffoldMessenger.of(tester.element(find.byType(ShowsView)))
        .clearSnackBars();
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch).last);
    await tester.pump();
    await tester.tap(find.text('Christmas'));
    await tester.pumpAndSettle();

    expect(requests.length, 2);
    expect(requests[1].path, '/api/show/start');
    expect(requests[1].body?['name'], 'christmas');
    expect(requests[1].body?['tune'], isFalse);
    expect(requests[1].body?['quiet_override'], isFalse);
    expect(requests[1].body?['source'], 'app');

    // Dismiss snackbar so STOP SHOW button at bottom is unobstructed
    ScaffoldMessenger.of(tester.element(find.byType(ShowsView)))
        .clearSnackBars();
    await tester.pumpAndSettle();

    // Tap STOP SHOW -> POST /api/show/stop
    await tester.ensureVisible(find.text('STOP SHOW'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('STOP SHOW'));
    await tester.pumpAndSettle();
    expect(requests.last.path, '/api/show/stop');
  });

  testWidgets('Guest 403 on dance disables Dance toggle with explanation',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final mockClient = MockClient((req) async {
      return http.Response(
        jsonEncode({
          'ok': false,
          'error': 'Forbidden: master token required for dance shows',
        }),
        403,
      );
    });

    final api = TrackMateClient(
      baseUrl: 'http://trackmate:8090',
      token: 'guest-tok',
      httpClient: mockClient,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [clientProvider.overrideWithValue(api)],
        child: const MaterialApp(
          home: Scaffold(
            body: ShowsView(online: true, activeShowName: null),
          ),
        ),
      ),
    );

    // Toggle Dance ON and tap Christmas
    await tester.tap(find.byType(Switch).first);
    await tester.pump();
    await tester.tap(find.text('Christmas'));
    await tester.pumpAndSettle();

    // Dance automatically disabled + guest explanation shown
    expect(find.textContaining('Guest mode: lights-only shows are allowed'),
        findsOneWidget);
    final danceSwitch =
        tester.widgetList<SwitchListTile>(find.byType(SwitchListTile)).first;
    expect(danceSwitch.value, isFalse);
    expect(danceSwitch.onChanged, isNull);
  });

  testWidgets('HomeScreen running-show banner flags quiet-hours override',
      (tester) async {
    const status = TrackMateStatus(
      online: true,
      mood: 'idle',
      statusText: 'In Study',
      moving: false,
      localizing: false,
      navState: 'idle',
      charging: false,
      lowBattery: false,
      batteryStale: false,
      batteryPct: 82,
      activeShowName: 'christmas',
      activeShowTitle: 'Christmas',
      activeShowDance: false,
      activeShowTune: true,
      activeShowQuietOverride: true,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          clientProvider.overrideWithValue(null),
          statusProvider.overrideWith((ref) => Stream.value(status)),
          roomsProvider.overrideWith((ref) async => const <Room>[]),
        ],
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Running: Christmas (Lights + Tune · quiet override)'),
      findsOneWidget,
    );
    expect(find.text('Stop'), findsOneWidget);
  });
}
