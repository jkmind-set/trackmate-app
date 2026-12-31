import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trackmate_app/api/trackmate_client.dart';
import 'package:trackmate_app/state/status_provider.dart';
import 'package:trackmate_app/state/wifi_heatmap_provider.dart';
import 'package:trackmate_app/widgets/mini_map.dart';

// Valid 1x1 transparent RGBA PNG (67 bytes)
final Uint8List _kTinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

const _kOnlineStatus = TrackMateStatus(
  online: true,
  mood: 'idle',
  statusText: 'In Study',
  moving: false,
  localizing: false,
  navState: 'idle',
  charging: false,
  lowBattery: false,
  batteryStale: false,
  batteryPct: 80,
  poseKnown: true,
  roomId: 'study',
  roomLabel: 'Study',
  mapMeta: MapMeta(
    width: 100,
    height: 100,
    resolution: 0.05,
    originX: -2.5,
    originY: -2.5,
  ),
);

void main() {
  group('Wi-Fi heatmap client', () {
    test('sends master Bearer header, returns null on 404, throws on 401/403',
        () async {
      String? seenAuth;
      var code = 200;
      final mock = MockClient((req) async {
        seenAuth = req.headers['Authorization'];
        if (code == 404) {
          return http.Response(
            jsonEncode({'ok': false, 'error': 'No Wi-Fi survey samples'}),
            404,
          );
        }
        if (code == 401) {
          return http.Response(
            jsonEncode({'ok': false, 'error': 'Unauthorized'}),
            401,
          );
        }
        if (code == 403) {
          return http.Response(
            jsonEncode({'ok': false, 'error': 'Forbidden'}),
            403,
          );
        }
        if (req.url.path == '/api/wifi_survey/status') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'active': false,
              'mode': 'idle',
              'sample_count': 12,
              'rssi_avg': -54.0,
              'band': '5GHz',
              'channel': 44,
              'has_heatmap': true,
            }),
            200,
          );
        }
        return http.Response.bytes(_kTinyPng, 200);
      });

      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClient: mock,
      );

      final bytes = await api.fetchWifiHeatmapPng();
      expect(bytes, isNotNull);
      expect(seenAuth, 'Bearer master-tok');

      final st = await api.fetchWifiSurveyStatus();
      expect(st.sampleCount, 12);
      expect(st.rssiAvg, -54.0);
      expect(st.band, '5GHz');

      code = 404;
      expect(await api.fetchWifiHeatmapPng(), isNull);

      code = 401;
      expect(
        () => api.fetchWifiHeatmapPng(),
        throwsA(isA<TrackMateApiException>()
            .having((e) => e.isUnauthorized, 'isUnauthorized', isTrue)),
      );

      code = 403;
      expect(
        () => api.fetchWifiSurveyStatus(),
        throwsA(isA<TrackMateApiException>()
            .having((e) => e.isForbidden, 'isForbidden', isTrue)),
      );
    });
  });

  group('Wi-Fi heatmap provider caching & no polling', () {
    test('fetches only on toggle/refresh/stopSurvey, never on status ticks',
        () async {
      var pngFetches = 0;
      var stopCalls = 0;
      final statusCtrl = StreamController<TrackMateStatus>();
      addTearDown(statusCtrl.close);

      final mock = MockClient((req) async {
        if (req.url.path == '/api/wifi_heatmap.png') {
          pngFetches++;
          return http.Response.bytes(_kTinyPng, 200);
        }
        if (req.url.path == '/api/wifi_survey/status') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'active': false,
              'mode': 'idle',
              'sample_count': 7,
              'rssi_avg': -58.0,
              'band': '5GHz',
              'has_heatmap': true,
            }),
            200,
          );
        }
        if (req.url.path == '/api/wifi_survey/stop') {
          stopCalls++;
          return http.Response(jsonEncode({'ok': true}), 200);
        }
        return http.Response('{}', 200);
      });

      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClient: mock,
      );

      final container = ProviderContainer(
        overrides: [
          clientProvider.overrideWithValue(api),
          statusProvider.overrideWith((ref) => statusCtrl.stream),
        ],
      );
      addTearDown(container.dispose);

      // Default OFF, zero fetches
      expect(container.read(wifiHeatmapProvider).enabled, isFalse);
      expect(pngFetches, 0);

      // Emit multiple status updates -> zero heatmap fetches
      statusCtrl.add(_kOnlineStatus);
      statusCtrl.add(_kOnlineStatus);
      await Future<void>.delayed(Duration.zero);
      expect(pngFetches, 0);

      // Toggle ON -> fetches once
      await container.read(wifiHeatmapProvider.notifier).toggle();
      expect(container.read(wifiHeatmapProvider).enabled, isTrue);
      expect(pngFetches, 1);

      // Toggle OFF & back ON -> uses cached bytes, no re-fetch
      await container.read(wifiHeatmapProvider.notifier).toggle();
      expect(container.read(wifiHeatmapProvider).enabled, isFalse);
      await container.read(wifiHeatmapProvider.notifier).toggle();
      expect(container.read(wifiHeatmapProvider).enabled, isTrue);
      expect(pngFetches, 1);

      // Explicit refresh -> re-fetches
      await container.read(wifiHeatmapProvider.notifier).refresh();
      expect(pngFetches, 2);

      // Survey stop -> calls stop and refreshes overlay
      await container.read(wifiHeatmapProvider.notifier).stopSurvey();
      expect(stopCalls, 1);
      expect(pngFetches, 3);
    });
  });

  group('MiniMap Wi-Fi overlay widget', () {
    testWidgets('stack order keeps base < heatmap < painter and shows footer',
        (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final mock = MockClient((req) async {
        if (req.url.path == '/api/wifi_heatmap.png') {
          return http.Response.bytes(_kTinyPng, 200);
        }
        if (req.url.path == '/api/wifi_survey/status') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'active': false,
              'mode': 'idle',
              'sample_count': 18,
              'rssi_avg': -51.0,
              'band': '5GHz',
              'channel': 44,
              'has_heatmap': true,
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });

      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClient: mock,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            clientProvider.overrideWithValue(api),
            statusProvider.overrideWith((ref) => Stream.value(_kOnlineStatus)),
            roomsProvider.overrideWith((ref) async => const <Room>[]),
            mapPngProvider.overrideWith((ref) async => _kTinyPng),
          ],
          child: const MaterialApp(home: Scaffold(body: MiniMap())),
        ),
      );
      await tester.pumpAndSettle();

      // Default OFF
      expect(find.byKey(const Key('wifi_toggle_pill')), findsOneWidget);
      expect(find.byKey(const Key('wifi_heatmap_overlay')), findsNothing);

      // Toggle ON
      await tester.tap(find.byKey(const Key('wifi_toggle_pill')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('wifi_heatmap_overlay')), findsOneWidget);
      expect(find.byKey(const Key('wifi_opacity_slider')), findsOneWidget);
      expect(find.textContaining('avg -51 dBm · 5GHz · 18 samples'),
          findsOneWidget);
      expect(find.text('-75'), findsOneWidget);
      expect(find.text('-40 dBm'), findsOneWidget);

      // Verify Stack child order: base_map_image < wifi_heatmap_overlay < map_overlay_painter
      final stackFinder = find.ancestor(
        of: find.byKey(const Key('wifi_heatmap_overlay')),
        matching: find.byType(Stack),
      );
      final stack = tester.widget<Stack>(stackFinder.first);
      expect(stack.children.length, 3);
      expect(stack.children[0].key, const Key('base_map_image'));
      expect(stack.children[1], isA<Opacity>());
      expect((stack.children[1] as Opacity).opacity, closeTo(0.75, 1e-6));
      expect(stack.children[2].key, const Key('map_overlay_painter'));
    });

    testWidgets('404 keeps toggle OFF with snackbar; 403 hides pill for guest',
        (tester) async {
      var code = 404;
      final mock = MockClient((req) async {
        if (code == 404) {
          return http.Response(
            jsonEncode({'ok': false, 'error': 'No survey'}),
            404,
          );
        }
        return http.Response(
          jsonEncode({'ok': false, 'error': 'Forbidden'}),
          403,
        );
      });

      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'tok',
        httpClient: mock,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            clientProvider.overrideWithValue(api),
            statusProvider.overrideWith((ref) => Stream.value(_kOnlineStatus)),
            roomsProvider.overrideWith((ref) async => const <Room>[]),
            mapPngProvider.overrideWith((ref) async => _kTinyPng),
          ],
          child: const MaterialApp(home: Scaffold(body: MiniMap())),
        ),
      );
      await tester.pumpAndSettle();

      // 404 -> snackbar + overlay remains OFF
      await tester.tap(find.byKey(const Key('wifi_toggle_pill')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wifi_heatmap_overlay')), findsNothing);
      expect(find.textContaining('No Wi-Fi survey available'), findsOneWidget);

      // 403 -> guest pill hidden
      code = 403;
      await tester.tap(find.byKey(const Key('wifi_toggle_pill')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wifi_toggle_pill')), findsNothing);
      expect(find.byKey(const Key('wifi_heatmap_overlay')), findsNothing);
    });
  });
}
