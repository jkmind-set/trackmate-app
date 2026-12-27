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
import 'package:trackmate_app/widgets/camera_view.dart';
import 'package:trackmate_app/widgets/drive_view.dart';
import 'package:trackmate_app/widgets/face.dart';
import 'package:trackmate_app/widgets/mjpeg_parser.dart';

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

    test('normalizeBaseUrl adds http scheme, strips trailing slashes, and rejects invalid hosts', () {
      expect(normalizeBaseUrl('trackmate:8090/'), 'http://trackmate:8090');
      expect(normalizeBaseUrl('http://trackmate:8090///'), 'http://trackmate:8090');
      expect(normalizeBaseUrl('https://tm.tailnet.ts.net/'), 'https://tm.tailnet.ts.net');
      expect(normalizeBaseUrl('   '), '');
      expect(normalizeBaseUrl('http://'), '');
      expect(normalizeBaseUrl('bad host:8090'), '');
    });

    test('POST attaches Bearer token and handles 401, 403, and 409 float_rail unplug', () async {
      String? seenAuth;
      String? seenPath;

      final mock = MockClient((req) async {
        seenAuth = req.headers['Authorization'];
        seenPath = req.url.path;
        if (seenAuth == 'Bearer guest-tok' && seenPath == '/api/go/kitchen') {
          return http.Response(
            jsonEncode({'ok': false, 'error': 'Forbidden: master token required'}),
            403,
          );
        }
        if (seenAuth != 'Bearer secret-123') {
          return http.Response(jsonEncode({'ok': false, 'error': 'Unauthorized'}), 401);
        }
        if (seenPath == '/api/go/hall') {
          return http.Response(
            jsonEncode({
              'ok': false,
              'error': 'Charging lock (float_rail 8.28V)',
              'blocked_reason': 'charging',
              'charging_source': 'float_rail',
              'can_confirm_unplugged': true,
            }),
            409,
          );
        }
        if (seenPath == '/api/unplug') {
          return http.Response(
            jsonEncode({'ok': true, 'message': 'Unplug confirmed for 10 min'}),
            200,
          );
        }
        return http.Response(jsonEncode({'ok': true, 'message': 'E-STOP triggered'}), 200);
      });

      final authed = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'secret-123',
        httpClient: mock,
      );
      expect(await authed.stop(), 'E-STOP triggered');
      expect(seenAuth, 'Bearer secret-123');
      expect(seenPath, '/api/stop');

      expect(await authed.setPoseRoom('study'), 'E-STOP triggered');
      expect(seenPath, '/api/pose/study');

      expect(await authed.confirmUnplugged(), 'Unplug confirmed for 10 min');
      expect(seenPath, '/api/unplug');

      expect(
        () => authed.goToRoom('hall'),
        throwsA(
          isA<TrackMateApiException>()
              .having((e) => e.statusCode, 'statusCode', 409)
              .having((e) => e.canConfirmUnplugged, 'canConfirmUnplugged', isTrue),
        ),
      );

      final guest = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'guest-tok',
        httpClient: mock,
      );
      expect(
        () => guest.goToRoom('kitchen'),
        throwsA(
          isA<TrackMateApiException>()
              .having((e) => e.statusCode, 'statusCode', 403)
              .having((e) => e.isForbidden, 'isForbidden', isTrue)
              .having((e) => e.needsSettings, 'needsSettings', isTrue),
        ),
      );

      final unauthed = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'wrong',
        httpClient: mock,
      );
      expect(
        () => unauthed.stop(),
        throwsA(
          isA<TrackMateApiException>()
              .having((e) => e.isUnauthorized, 'isUnauthorized', isTrue)
              .having((e) => e.needsSettings, 'needsSettings', isTrue)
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
        baseUrl: 'http://trackmate:8090',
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

    test('builds camera stream and snapshot URIs with verified boot topic', () {
      final client = TrackMateClient(baseUrl: 'http://trackmate:8090');
      final stream = client.cameraStreamUri();
      final snap = client.cameraSnapshotUri();

      expect(stream, isNotNull);
      expect(stream!.host, 'trackmate');
      expect(stream.port, 8080);
      expect(stream.path, '/stream');
      expect(
        stream.toString(),
        contains('topic=/ascamera/camera_publisher/rgb0/image'),
      );
      expect(stream.toString(), isNot(contains('%2F')));
      expect(stream.queryParameters['type'], 'mjpeg');

      expect(snap, isNotNull);
      expect(snap!.port, 8080);
      expect(snap.path, '/snapshot');
      expect(
        snap.toString(),
        contains('topic=/ascamera/camera_publisher/rgb0/image'),
      );
      expect(snap.toString(), isNot(contains('%2F')));
      client.close();
    });
  });

  group('MjpegFrameParser', () {
    test('extracts multiple JPEG frames across 1-byte chunk boundaries', () {
      final parser = MjpegFrameParser();
      final payload = <int>[
        // Multipart header junk before first SOI
        0x2D, 0x2D, 0x62, 0x6F, 0x75, 0x6E, 0x64, 0x0D, 0x0A,
        // Frame 1: FF D8 01 02 FF D9
        0xFF, 0xD8, 0x01, 0x02, 0xFF, 0xD9,
        // Boundary junk
        0x0D, 0x0A, 0x2D, 0x2D,
        // Frame 2: FF D8 AA BB CC FF D9
        0xFF, 0xD8, 0xAA, 0xBB, 0xCC, 0xFF, 0xD9,
      ];

      final found = <List<int>>[];
      for (final b in payload) {
        found.addAll(parser.addChunk([b]));
      }

      expect(found.length, 2);
      expect(found[0], [0xFF, 0xD8, 0x01, 0x02, 0xFF, 0xD9]);
      expect(found[1], [0xFF, 0xD8, 0xAA, 0xBB, 0xCC, 0xFF, 0xD9]);
    });

    test('resets safely when frame exceeds maxBufferBytes without EOI', () {
      final parser = MjpegFrameParser(maxBufferBytes: 8);
      // Unterminated huge frame followed by a valid small frame
      final frames1 = parser.addChunk([
        0xFF, 0xD8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10,
      ]);
      expect(frames1, isEmpty);

      final frames2 = parser.addChunk([0xFF, 0xD8, 0x42, 0xFF, 0xD9]);
      expect(frames2.length, 1);
      expect(frames2.first, [0xFF, 0xD8, 0x42, 0xFF, 0xD9]);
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

    testWidgets('HomeScreen exposes Camera tab and pauses when offline',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            statusProvider
                .overrideWith((ref) => Stream.value(TrackMateStatus.offline)),
            roomsProvider.overrideWith((ref) async => const []),
          ],
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Camera'), findsOneWidget);
      await tester.tap(find.text('Camera'));
      await tester.pumpAndSettle();

      expect(find.byType(CameraView), findsOneWidget);
      expect(find.text('OFFLINE'), findsOneWidget);
      expect(find.text('Live'), findsOneWidget);
      expect(find.text('Snap'), findsOneWidget);
    });

    test('mapJoystickToVelocity scales Slow (50%) vs Normal and maps ROS signs', () {
      // Deadzone
      final dead = mapJoystickToVelocity(0.03, -0.04, slowMode: true);
      expect(dead.linear, 0.0);
      expect(dead.angular, 0.0);

      // Slow (50% default): full UP -> +0.15 m/s, full LEFT -> +0.40 rad/s
      final slowFwd = mapJoystickToVelocity(0.0, -1.0, slowMode: true);
      expect(slowFwd.linear, closeTo(0.15, 1e-4));
      expect(slowFwd.angular, 0.0);

      // Normal (100%): full UP -> +0.30 m/s, full RIGHT -> -0.80 rad/s
      final normFwd = mapJoystickToVelocity(0.0, -2.0, slowMode: false);
      expect(normFwd.linear, closeTo(0.30, 1e-4));
      final normRight = mapJoystickToVelocity(1.5, 0.0, slowMode: false);
      expect(normRight.angular, closeTo(-0.80, 1e-4));
      final normLeft = mapJoystickToVelocity(-1.0, 0.0, slowMode: true);
      expect(normLeft.angular, closeTo(0.40, 1e-4));
    });

    testWidgets('DriveView defaults to Slow, streams /api/drive on drag, and stops on release',
        (tester) async {
      final calls = <String>[];
      final mock = MockClient((req) async {
        calls.add('${req.method} ${req.url.path}');
        return http.Response(jsonEncode({'ok': true, 'linear': 0.05, 'angular': 0.0}), 200);
      });
      final client = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'master-tok',
        httpClient: mock,
      );
      const onlineStatus = TrackMateStatus(
        online: true,
        mood: 'idle',
        statusText: 'In Study',
        moving: false,
        localizing: false,
        navState: 'idle',
        charging: false,
        lowBattery: false,
        batteryStale: false,
        batteryPct: 75,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            clientProvider.overrideWithValue(client),
            statusProvider.overrideWith((ref) => Stream.value(onlineStatus)),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: DriveView(active: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Slow (50%)'), findsOneWidget);
      expect(find.byKey(const Key('drive_stop_button')), findsOneWidget);

      final joy = find.byKey(const Key('drive_joystick'));
      final gesture = await tester.startGesture(tester.getCenter(joy));
      await gesture.moveBy(const Offset(0, -60));
      await tester.pump(const Duration(milliseconds: 120));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(calls, contains('POST /api/drive'));
      expect(calls.last, 'POST /api/drive/stop');
    });

    testWidgets('DriveView disables joystick with explanation on 403 guest token',
        (tester) async {
      final mock = MockClient((req) async {
        return http.Response(
          jsonEncode({'ok': false, 'error': 'Forbidden: master token required'}),
          403,
        );
      });
      final client = TrackMateClient(
        baseUrl: 'http://trackmate:8090',
        token: 'guest-tok',
        httpClient: mock,
      );
      const onlineStatus = TrackMateStatus(
        online: true,
        mood: 'idle',
        statusText: 'In Study',
        moving: false,
        localizing: false,
        navState: 'idle',
        charging: false,
        lowBattery: false,
        batteryStale: false,
        batteryPct: 75,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            clientProvider.overrideWithValue(client),
            statusProvider.overrideWith((ref) => Stream.value(onlineStatus)),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: DriveView(active: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final joy = find.byKey(const Key('drive_joystick'));
      final gesture = await tester.startGesture(tester.getCenter(joy));
      await gesture.moveBy(const Offset(0, -50));
      await tester.pumpAndSettle();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(find.textContaining('master token'), findsOneWidget);
    });
  });
}
