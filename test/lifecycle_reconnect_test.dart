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

    test('fetchStatus resets HTTP client on ClientException and sends Connection: close',
        () async {
      var calls = 0;
      final seenConn = <String?>[];
      final api = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClientFactory: () => _TrackingMockClient((req) async {
          seenConn.add(req.headers['Connection']);
          calls++;
          if (calls == 1) {
            throw http.ClientException('stale socket');
          }
          return http.Response(
            jsonEncode({'online': true, 'mood': 'idle', 'status_text': 'In Study'}),
            200,
          );
        }),
      );
      addTearDown(api.close);

      final first = await api.fetchStatus();
      expect(first, isNull);
      expect(api.httpResetCount, 1);

      final second = await api.fetchStatus();
      expect(second, isNotNull);
      expect(second!.online, isTrue);
      expect(seenConn, ['close', 'close']);
    });
  });
}
