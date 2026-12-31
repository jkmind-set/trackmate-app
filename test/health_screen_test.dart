import 'dart:async';
import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trackmate_app/api/trackmate_client.dart';
import 'package:trackmate_app/screens/health_screen.dart';
import 'package:trackmate_app/screens/home_screen.dart';
import 'package:trackmate_app/state/health_provider.dart';
import 'package:trackmate_app/state/status_provider.dart';

Map<String, dynamic> _healthyPayload({
  bool jetsonOnline = true,
  List<Map<String, dynamic>> anomalies = const [],
  String overall = 'ok',
  int failCount = 0,
  int warnCount = 0,
  Map<String, dynamic>? lastProbe,
}) =>
    {
      'ok': true,
      'overall': overall,
      'counts': {'ok': 10, 'warn': warnCount, 'fail': failCount},
      'anomalies': anomalies,
      'camera_snapshot_ms': 42.0,
      'jetson_eth_rtt_ms': jetsonOnline ? 0.9 : null,
      'pi5': {
        'online': true,
        'summary': {'cpu_temp_c': 49.0},
        'fastdds': {'xml_ok': true, 'wildcard_7400': 0},
        'checks': [
          {
            'host': 'pi5',
            'category': 'fastdds',
            'id': 'fastdds_xml',
            'label': 'FastDDS Ethernet-only XML',
            'status': 'ok',
            'value': 'Verified',
            'detail': 'Ethernet-only whitelist verified',
          },
          {
            'host': 'pi5',
            'category': 'sensors',
            'id': 'lidar_scan',
            'label': 'LiDAR /scan_raw',
            'status': 'ok',
            'value': '10.0 Hz',
            'detail': 'age 0.10s',
          },
        ],
      },
      'jetson': {
        'online': jetsonOnline,
        'summary': jetsonOnline ? {'peak_temp_c': 51.0} : {},
        'fastdds': jetsonOnline ? {'xml_ok': true} : {},
        'checks': jetsonOnline
            ? [
                {
                  'host': 'jetson',
                  'category': 'sensors',
                  'id': 'aurora_usb',
                  'label': 'Aurora 930 Pro USB',
                  'status': 'ok',
                  'value': 'Detected',
                  'detail': '3251:1930',
                },
              ]
            : <dynamic>[],
      },
      'last_probe': lastProbe,
      'timestamp': 1798718000.0,
    };

void main() {
  group('Health client & provider', () {
    test('fetchFullHealth sends Master Bearer, records RTT, and never retries 401/403',
        () async {
      String? seenAuth;
      var code = 200;
      var calls = 0;
      final mock = MockClient((req) async {
        seenAuth = req.headers['Authorization'];
        calls++;
        if (code == 401) {
          return http.Response(jsonEncode({'error': 'Unauthorized'}), 401);
        }
        if (code == 403) {
          return http.Response(jsonEncode({'error': 'Forbidden'}), 403);
        }
        return http.Response(jsonEncode(_healthyPayload()), 200);
      });
      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClient: mock,
      );

      final report = await api.fetchFullHealth();
      expect(seenAuth, 'Bearer master-tok');
      expect(report.overall, 'ok');
      expect(report.appApiRttMs, isNotNull);
      expect(report.cameraSnapshotMs, 42.0);
      expect(report.jetsonEthRttMs, 0.9);
      expect(calls, 1);

      code = 403;
      await expectLater(
        () => api.fetchFullHealth(),
        throwsA(isA<TrackMateApiException>()
            .having((e) => e.isForbidden, 'isForbidden', isTrue)),
      );
      expect(calls, 2);

      code = 401;
      await expectLater(
        () => api.fetchFullHealth(),
        throwsA(isA<TrackMateApiException>()
            .having((e) => e.isUnauthorized, 'isUnauthorized', isTrue)),
      );
      expect(calls, 3);
    });

    test('healthProvider never polls on status ticks and refreshes on demand',
        () async {
      var fetches = 0;
      final statusCtrl = StreamController<TrackMateStatus>();
      addTearDown(statusCtrl.close);
      final mock = MockClient((req) async {
        if (req.url.path == '/api/health/full') {
          fetches++;
          return http.Response(jsonEncode(_healthyPayload()), 200);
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
      container.listen(statusProvider, (prev, next) {});

      statusCtrl.add(TrackMateStatus.offline);
      statusCtrl.add(TrackMateStatus.offline);
      await Future<void>.delayed(Duration.zero);
      expect(fetches, 0);

      await container.read(healthProvider.notifier).refresh();
      expect(fetches, 1);
      expect(container.read(healthProvider).report?.overall, 'ok');
    });
  });

  group('Health UI widgets', () {
    testWidgets('HomeScreen exposes AppBar health button and keeps 5 bottom tabs',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            statusProvider
                .overrideWith((ref) => Stream.value(TrackMateStatus.offline)),
            roomsProvider.overrideWith((ref) async => const <Room>[]),
          ],
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('health_appbar_button')), findsOneWidget);
      final nav = tester.widget<NavigationBar>(find.byType(NavigationBar));
      expect(nav.destinations.length, 5);
    });

    testWidgets('HealthScreen renders healthy state and runs 2s flood test',
        (tester) async {
      var probeCalls = 0;
      Map<String, dynamic>? lastProbe;
      final mock = MockClient((req) async {
        if (req.url.path == '/api/health/probe') {
          probeCalls++;
          lastProbe = {
            'ok': true,
            'status': 'ok',
            'duration_sec': 2.0,
            'stream_bytes': 400000,
            'pi5_eth_rx_kb': 20500.0,
            'pi5_wlan_rx_kb': 2.0,
            'pi5_tailscale_rx_kb': 0.0,
            'pi5_udp_rcvbuf_errors': 0,
            'pi5_ip_reasm_fails': 0,
            'jetson_online': true,
            'jetson_eth_tx_kb': 20800.0,
            'jetson_wifi_tx_kb': 0.0,
            'jetson_tailscale_tx_kb': 0.0,
            'anomalies': <dynamic>[],
          };
          return http.Response(jsonEncode(lastProbe), 200);
        }
        return http.Response(
          jsonEncode(_healthyPayload(lastProbe: lastProbe)),
          200,
        );
      });
      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClient: mock,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [clientProvider.overrideWithValue(api)],
          child: const MaterialApp(home: HealthScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('All Systems Healthy'), findsOneWidget);
      expect(find.byKey(const Key('health_anomalies_card')), findsNothing);
      expect(find.text('TrackMate (Pi 5)'), findsOneWidget);
      expect(find.text('Jetson Orin Nano'), findsOneWidget);

      await tester.tap(find.byKey(const Key('health_flood_probe_button')));
      await tester.pumpAndSettle();

      expect(probeCalls, 1);
      expect(find.textContaining('eth0 +20500 KB'), findsOneWidget);
      expect(find.textContaining('wlan0 +2 KB'), findsOneWidget);
    });

    testWidgets('HealthScreen pins anomalies card and handles Jetson offline',
        (tester) async {
      final mock = MockClient((req) async {
        return http.Response(
          jsonEncode(_healthyPayload(
            jetsonOnline: false,
            overall: 'fail',
            failCount: 1,
            anomalies: [
              {
                'host': 'pi5',
                'category': 'fastdds',
                'id': 'flood_probe_pi5',
                'label': 'Pi 5 FastDDS flood probe',
                'status': 'fail',
                'value': 'wlan0 +4096 KB',
                'detail': 'FastDDS leak detected',
              }
            ],
          )),
          200,
        );
      });
      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClient: mock,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [clientProvider.overrideWithValue(api)],
          child: const MaterialApp(home: HealthScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('health_anomalies_card')), findsOneWidget);
      expect(find.text('wlan0 +4096 KB'), findsOneWidget);
      expect(find.textContaining('Powered off or health daemon'), findsOneWidget);
    });

    testWidgets('HealthScreen shows Master token banner on 403', (tester) async {
      final mock = MockClient((req) async {
        return http.Response(
          jsonEncode({'error': 'Forbidden: master token required'}),
          403,
        );
      });
      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'guest-tok',
        httpClient: mock,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [clientProvider.overrideWithValue(api)],
          child: const MaterialApp(home: HealthScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Master Token Required'), findsOneWidget);
    });
  });
}
