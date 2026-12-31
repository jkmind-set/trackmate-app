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
import 'package:trackmate_app/screens/home_screen.dart';
import 'package:trackmate_app/state/status_provider.dart';
import 'package:trackmate_app/widgets/mini_map.dart';

class _TrackingMockClient extends MockClient {
  _TrackingMockClient(super.fn);
  bool closed = false;

  @override
  void close() {
    closed = true;
    super.close();
  }
}

void main() {
  group('App resume reconnect & backoff', () {
    test('computePollDelay uses short foreground exponential backoff with 5s cap',
        () {
      expect(computePollDelay(consecutiveFailures: 0),
          const Duration(milliseconds: 1500));
      expect(computePollDelay(consecutiveFailures: 1),
          const Duration(milliseconds: 500));
      expect(computePollDelay(consecutiveFailures: 2),
          const Duration(milliseconds: 1000));
      expect(computePollDelay(consecutiveFailures: 3),
          const Duration(milliseconds: 2000));
      expect(computePollDelay(consecutiveFailures: 4),
          const Duration(milliseconds: 4000));
      expect(computePollDelay(consecutiveFailures: 5),
          const Duration(milliseconds: 5000));
      expect(computePollDelay(consecutiveFailures: 10),
          const Duration(milliseconds: 5000));
    });

    test('TrackMateClient.resetHttpClient closes old client and creates a new one',
        () {
      final created = <_TrackingMockClient>[];
      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClientFactory: () {
          final c = _TrackingMockClient(
            (req) async => http.Response(jsonEncode({'online': true}), 200),
          );
          created.add(c);
          return c;
        },
      );

      expect(created.length, 1);
      expect(created[0].closed, isFalse);
      expect(api.httpResetCount, 0);

      api.resetHttpClient();
      expect(created.length, 2);
      expect(created[0].closed, isTrue);
      expect(created[1].closed, isFalse);
      expect(api.httpResetCount, 1);

      api.close();
      expect(created[1].closed, isTrue);
    });

    testWidgets(
        'Single failure does not flash Offline; AppLifecycleState.resumed resets client/backoff and polls immediately',
        (tester) async {
      var failStatus = false;
      var statusPolls = 0;
      final createdClients = <_TrackingMockClient>[];

      final onlineBody = jsonEncode({
        'online': true,
        'mood': 'idle',
        'status_text': 'In Study',
        'moving': false,
        'localizing': false,
        'nav_state': 'idle',
        'charging': false,
        'low_battery': false,
        'battery_stale': false,
        'battery_pct': 84,
        'battery_v': 8.1,
      });

      final client = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClientFactory: () {
          final c = _TrackingMockClient((req) async {
            if (req.url.path == '/api/rooms') {
              return http.Response(jsonEncode({'rooms': <dynamic>[]}), 200);
            }
            statusPolls++;
            if (failStatus) {
              return http.Response('offline', 503);
            }
            return http.Response(onlineBody, 200);
          });
          createdClients.add(c);
          return c;
        },
      );

      final control = StatusPollControl();
      addTearDown(control.dispose);
      addTearDown(client.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            clientProvider.overrideWithValue(client),
            statusPollControlProvider.overrideWithValue(control),
          ],
          child: const MaterialApp(home: HomeScreen()),
        ),
      );

      // Initial healthy poll -> online
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('In Study'), findsOneWidget);
      expect(find.text('Offline'), findsNothing);
      expect(control.consecutiveFailures, 0);

      // Single transient failure -> still online (threshold is 3)
      failStatus = true;
      await tester.pump(const Duration(milliseconds: 1500));
      await tester.pump(const Duration(milliseconds: 20));
      expect(control.consecutiveFailures, 1);
      expect(find.text('In Study'), findsOneWidget);
      expect(find.text('Offline'), findsNothing);

      // Second failure (after 500 ms backoff) -> still online
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 20));
      expect(control.consecutiveFailures, 2);
      expect(find.text('Offline'), findsNothing);

      // Third failure (after 1000 ms backoff) -> transitions to Offline (now waiting 2000 ms)
      await tester.pump(const Duration(milliseconds: 1000));
      await tester.pump(const Duration(milliseconds: 20));
      expect(control.consecutiveFailures, 3);
      expect(find.text('Offline'), findsOneWidget);

      // Recover backend, trigger AppLifecycleState.resumed well before 2000 ms backoff
      final pollsBeforeResume = statusPolls;
      failStatus = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(client.httpResetCount, greaterThanOrEqualTo(1));
      expect(createdClients.length, greaterThanOrEqualTo(2));
      expect(createdClients.first.closed, isTrue);
      expect(statusPolls, greaterThan(pollsBeforeResume));
      expect(control.consecutiveFailures, 0);
      expect(find.text('In Study'), findsOneWidget);
      expect(find.text('Offline'), findsNothing);

      // Cleanly unmount so all timers cancel with zero pending timers
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    test('goToRoom retries once on ClientException with identical Idempotency-Key and Connection: close',
        () async {
      final seenKeys = <String?>[];
      final seenConn = <String?>[];
      var attempt = 0;

      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClientFactory: () => _TrackingMockClient((req) async {
          seenKeys.add(req.headers['Idempotency-Key']);
          seenConn.add(req.headers['Connection']);
          attempt++;
          if (attempt == 1) {
            throw http.ClientException(
                'Connection closed before full header was received');
          }
          return http.Response(
            jsonEncode({'ok': true, 'message': 'Heading to Study'}),
            202,
          );
        }),
      );
      addTearDown(api.close);

      final msg = await api.goToRoom('study');
      expect(msg, 'Heading to Study');
      expect(attempt, 2);
      expect(api.httpResetCount, 1);
      expect(seenKeys[0], isNotNull);
      expect(seenKeys[0], isNotEmpty);
      expect(seenKeys[1], seenKeys[0]);
      expect(seenConn, ['close', 'close']);
    });

    test('goToRoom never retries on 409 charging, 403 forbidden, or 401 unauthorized',
        () async {
      for (final code in [409, 403, 401]) {
        var calls = 0;
        final api = TrackMateClient(
          baseUrl: 'http://trackmate:8090',
          token: 'tok',
          httpClientFactory: () => _TrackingMockClient((req) async {
            calls++;
            return http.Response(
              jsonEncode({'ok': false, 'error': 'blocked $code'}),
              code,
            );
          }),
        );
        await expectLater(
          api.goToRoom('study'),
          throwsA(isA<TrackMateApiException>()
              .having((e) => e.statusCode, 'statusCode', code)),
        );
        expect(calls, 1, reason: 'HTTP $code must not be retried');
        expect(api.httpResetCount, 0);
        api.close();
      }
    });

    test('stop retries once on ClientException while drive never retries',
        () async {
      var stopAttempts = 0;
      final stopApi = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClientFactory: () => _TrackingMockClient((req) async {
          expect(req.headers['Connection'], 'close');
          stopAttempts++;
          if (stopAttempts == 1) {
            throw http.ClientException('socket dropped');
          }
          return http.Response(
            jsonEncode({'ok': true, 'message': 'E-STOP triggered'}),
            200,
          );
        }),
      );
      expect(await stopApi.stop(), 'E-STOP triggered');
      expect(stopAttempts, 2);
      expect(stopApi.httpResetCount, 1);
      stopApi.close();

      var driveAttempts = 0;
      final driveApi = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClientFactory: () => _TrackingMockClient((req) async {
          expect(req.headers['Connection'], 'close');
          driveAttempts++;
          throw http.ClientException('socket dropped');
        }),
      );
      await expectLater(
        driveApi.drive(linear: 0.1, angular: 0.0),
        throwsA(isA<http.ClientException>()),
      );
      expect(driveAttempts, 1);
      expect(driveApi.httpResetCount, 0);
      driveApi.close();
    });

    test(
        'fetchStatus sends Connection: close and does not close shared client for concurrent GETs on error',
        () async {
      final roomsGate = Completer<void>();
      final createdClients = <_TrackingMockClient>[];
      final seenConn = <String?>[];
      var statusCalls = 0;

      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClientFactory: () {
          final c = _TrackingMockClient((req) async {
            seenConn.add(req.headers['Connection']);
            if (req.url.path == '/api/rooms') {
              await roomsGate.future;
              return http.Response(
                jsonEncode({
                  'rooms': [
                    {'id': 'study', 'name': 'Study', 'x': 1.0, 'y': 2.0, 'yaw': 0.0}
                  ]
                }),
                200,
              );
            }
            statusCalls++;
            if (statusCalls == 1) {
              throw http.ClientException('transient status failure');
            }
            return http.Response(
              jsonEncode({'online': true, 'mood': 'idle', 'status_text': 'In Study'}),
              200,
            );
          });
          createdClients.add(c);
          return c;
        },
      );
      addTearDown(api.close);

      final roomsFuture = api.fetchRooms();
      final firstStatus = await api.fetchStatus();
      expect(firstStatus, isNull);
      expect(api.httpResetCount, 0);
      expect(createdClients.length, 1);
      expect(createdClients.first.closed, isFalse);

      roomsGate.complete();
      final rooms = await roomsFuture;
      expect(rooms.length, 1);
      expect(rooms.first.id, 'study');

      final secondStatus = await api.fetchStatus();
      expect(secondStatus, isNotNull);
      expect(secondStatus!.online, isTrue);
      expect(seenConn, everyElement('close'));
    });

    test('roomsProvider self-heals after initial fetchRooms ClientException',
        () async {
      var calls = 0;
      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClientFactory: () => _TrackingMockClient((req) async {
          calls++;
          if (calls <= 2) {
            throw http.ClientException('rooms attempt $calls dropped');
          }
          return http.Response(
            jsonEncode({
              'rooms': [
                {'id': 'study', 'name': 'Study', 'x': 1.0, 'y': 2.0, 'yaw': 0.0},
                {'id': 'hall', 'name': 'Hall', 'x': 0.0, 'y': 0.0, 'yaw': 0.0},
              ]
            }),
            200,
          );
        }),
      );
      addTearDown(api.close);

      const online = TrackMateStatus(
        online: true,
        mood: 'idle',
        statusText: 'In Study',
        moving: false,
        localizing: false,
        navState: 'idle',
        charging: false,
        lowBattery: false,
        batteryStale: false,
      );

      final container = ProviderContainer(
        overrides: [
          clientProvider.overrideWithValue(api),
          statusProvider.overrideWith((ref) => Stream.value(online)),
        ],
      );
      addTearDown(container.dispose);

      // Wait for statusProvider to emit online so roomsProvider fetches.
      await container.read(statusProvider.future);
      final rooms = await container.read(roomsProvider.future);
      expect(calls, 3);
      expect(rooms.map((r) => r.id).toList(), ['study', 'hall']);
    });

    test('mapPngProvider self-heals after initial fetchMapPng ClientException',
        () async {
      final tinyPng = Uint8List.fromList(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
      ));
      var calls = 0;
      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClientFactory: () => _TrackingMockClient((req) async {
          calls++;
          if (calls <= 2) {
            throw http.ClientException('map attempt $calls dropped');
          }
          return http.Response.bytes(tinyPng, 200);
        }),
      );
      addTearDown(api.close);

      const online = TrackMateStatus(
        online: true,
        mood: 'idle',
        statusText: 'In Study',
        moving: false,
        localizing: false,
        navState: 'idle',
        charging: false,
        lowBattery: false,
        batteryStale: false,
      );

      final container = ProviderContainer(
        overrides: [
          clientProvider.overrideWithValue(api),
          statusProvider.overrideWith((ref) => Stream.value(online)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(statusProvider.future);
      final png = await container.read(mapPngProvider.future);
      expect(calls, 3);
      expect(png, isNotNull);
      expect(png, tinyPng);
    });

    test(
        'fetchWifiHeatmapPng retries once on ClientException without resetting client and never retries 404/401/403',
        () async {
      final tinyPng = Uint8List.fromList(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
      ));
      var calls = 0;
      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClientFactory: () => _TrackingMockClient((req) async {
          calls++;
          if (calls == 1) {
            throw http.ClientException('transient drop');
          }
          return http.Response.bytes(tinyPng, 200);
        }),
      );

      final bytes = await api.fetchWifiHeatmapPng();
      expect(bytes, tinyPng);
      expect(calls, 2);
      expect(api.httpResetCount, 0);
      api.close();

      for (final code in [404, 401, 403]) {
        var statusCalls = 0;
        final errApi = TrackMateClient(
          baseUrl: 'http://trackmate:8090',
          token: 'tok',
          httpClientFactory: () => _TrackingMockClient((req) async {
            statusCalls++;
            return http.Response(
              jsonEncode({'ok': false, 'error': 'status $code'}),
              code,
            );
          }),
        );
        if (code == 404) {
          expect(await errApi.fetchWifiHeatmapPng(), isNull);
        } else {
          await expectLater(
            errApi.fetchWifiHeatmapPng(),
            throwsA(isA<TrackMateApiException>()
                .having((e) => e.statusCode, 'statusCode', code)),
          );
        }
        expect(statusCalls, 1, reason: 'HTTP $code must not be retried');
        expect(errApi.httpResetCount, 0);
        errApi.close();
      }
    });
  });
}
