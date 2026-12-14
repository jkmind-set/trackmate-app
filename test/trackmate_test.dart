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
import 'package:trackmate_app/widgets/face.dart';

void main() {
  group('TrackMateClient & models', () {
    test('parses live trackmate_api /api/status payload accurately', () {
      const liveJson = {
        'online': true,
        'demo': false,
        'battery_mv': 8375,
        'battery_v': 8.38,
        'battery_pct': 98,
        'battery_stale': false,
        'charging': true,
        'low_battery': false,
        'room': 'hallway',
        'room_label': 'Hallway',
        'room_distance': 0.84,
        'pose': {
          'x': -0.008,
          'y': -0.842,
          'yaw': 3.633,
          'known': true,
          'uncertainty': 3.283,
        },
        'velocity': {'linear_x': 0.0, 'angular_z': 0.35},
        'moving': false,
        'localizing': false,
        'nav_state': 'idle',
        'target_room': null,
        'target_label': null,
        'distance_remaining': null,
        'recoveries': 0,
        'exploring': false,
        'mood': 'charging',
        'status_text': 'Fully charged! · 98%',
        'map_meta': {
          'width': 196,
          'height': 193,
          'resolution': 0.05,
          'origin_x': -4.41,
          'origin_y': -5.38,
        },
      };

      final st = TrackMateStatus.fromJson(liveJson);
      expect(st.online, isTrue);
      expect(st.charging, isTrue);
      expect(st.batteryPct, 98);
      expect(st.batteryStale, isFalse);
      expect(st.roomId, 'hallway');
      expect(st.roomLabel, 'Hallway');
      expect(st.poseKnown, isTrue);
      expect(st.poseUncertainty, closeTo(3.283, 1e-3));
      expect(st.angularZ, closeTo(0.35, 1e-3));
      expect(st.mood, 'charging');
      expect(st.mapMeta?.width, 196);
    });

    test('MapMeta.worldToPixel matches house.yaml & rasp-display (height - 1)', () {
      const meta = MapMeta(
        width: 196,
        height: 193,
        resolution: 0.05,
        originX: -4.41,
        originY: -5.38,
      );
      final p = meta.worldToPixel(0.0, 0.0);
      expect(p.px, closeTo(88.2, 0.05));
      expect(p.py, closeTo(84.4, 0.05));
    });

    test('normalizeBaseUrl adds http scheme and strips trailing slashes', () {
      expect(normalizeBaseUrl('192.168.1.230:8090/'), 'http://192.168.1.230:8090');
      expect(normalizeBaseUrl('http://192.168.1.230:8090///'), 'http://192.168.1.230:8090');
      expect(normalizeBaseUrl('https://tm.tailnet.ts.net/'), 'https://tm.tailnet.ts.net');
      expect(normalizeBaseUrl('   '), '');
    });

    test('POST attaches Bearer token and surfaces clear 401 message', () async {
      String? seenAuth;
      String? seenPath;

      final mock = MockClient((req) async {
        seenAuth = req.headers['Authorization'];
        seenPath = req.url.path;
        if (seenAuth != 'Bearer secret-123') {
          return http.Response(jsonEncode({'ok': false, 'error': 'Unauthorized'}), 401);
        }
        return http.Response(jsonEncode({'ok': true, 'message': 'E-STOP triggered'}), 200);
      });

      final authed = TrackMateClient(
        baseUrl: 'http://192.168.1.230:8090',
        token: 'secret-123',
        httpClient: mock,
      );
      expect(await authed.stop(), 'E-STOP triggered');
      expect(seenAuth, 'Bearer secret-123');
      expect(seenPath, '/api/stop');

      expect(await authed.setPoseRoom('study'), 'E-STOP triggered');
      expect(seenPath, '/api/pose/study');

      final unauthed = TrackMateClient(
        baseUrl: 'http://192.168.1.230:8090',
        token: 'wrong',
        httpClient: mock,
      );
      expect(
        () => unauthed.stop(),
        throwsA(
          isA<TrackMateApiException>()
              .having((e) => e.isUnauthorized, 'isUnauthorized', isTrue)
              .having((e) => e.message, 'message', contains('Settings')),
        ),
      );
    });

    test('POST extracts bridge JSON error on 503', () async {
      final mock = MockClient(
        (_) async => http.Response(
          jsonEncode({'ok': false, 'error': 'Nav2 /navigate_to_pose is not active'}),
          503,
        ),
      );
      final client = TrackMateClient(
        baseUrl: 'http://192.168.1.230:8090',
        httpClient: mock,
      );
      expect(
        () => client.goToRoom('kitchen'),
        throwsA(
          isA<TrackMateApiException>()
              .having((e) => e.statusCode, 'statusCode', 503)
              .having((e) => e.message, 'message', contains('Nav2')),
        ),
      );
    });
  });

  group('UI widgets', () {
    testWidgets('RobotFace renders all moods without error', (tester) async {
      const moods = [
        'idle',
        'navigating',
        'exploring',
        'recovering',
        'arrived',
        'sleepy',
        'charging',
        'offline',
      ];
      for (final mood in moods) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: RobotFace(mood: mood, angularZ: 0.3),
            ),
          ),
        );
        expect(find.byType(RobotFace), findsOneWidget);
      }
    });

    testWidgets('HomeScreen shows Battery ? when battery reading is stale', (tester) async {
      const staleStatus = TrackMateStatus(
        online: true,
        mood: 'idle',
        statusText: 'In Study',
        moving: false,
        localizing: false,
        navState: 'idle',
        charging: false,
        lowBattery: false,
        batteryStale: true,
        batteryPct: null,
        roomId: 'study',
        roomLabel: 'Study',
        poseKnown: true,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            statusProvider.overrideWith((ref) => Stream.value(staleStatus)),
            roomsProvider.overrideWith((ref) async => const [
                  Room(id: 'study', name: 'Study', x: 2.0, y: 0.6, yaw: 0),
                  Room(id: 'kitchen', name: 'Kitchen', x: -2.8, y: -2.2, yaw: 0),
                ]),
          ],
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Battery ?'), findsOneWidget);
      expect(find.text('Here'), findsOneWidget);
      expect(find.text('Study'), findsOneWidget);
      expect(find.text('Kitchen'), findsOneWidget);
    });

    testWidgets('HomeScreen shows single charging bolt pill when charging', (tester) async {
      const chargingStatus = TrackMateStatus(
        online: true,
        mood: 'charging',
        statusText: 'Charging · 82% (8.13 V)',
        moving: false,
        localizing: false,
        navState: 'idle',
        charging: true,
        lowBattery: false,
        batteryStale: false,
        batteryPct: 82,
        batteryV: 8.13,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            statusProvider.overrideWith((ref) => Stream.value(chargingStatus)),
            roomsProvider.overrideWith((ref) async => const []),
          ],
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('⚡ 82%'), findsOneWidget);
      // Ensure no duplicate Icon(Icons.bolt) next to the ⚡ text pill
      expect(find.byIcon(Icons.bolt), findsNothing);
    });
  });
}
