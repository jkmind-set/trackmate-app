/// Typed client for the TrackMate HTTP bridge (trackmate_api, port 8090).
///
/// Mirrors the contract rasp-display uses:
///   `GET  /api/health`      -> liveness check
///   `GET  /api/status`      -> telemetry, battery, pose, mood
///   `GET  /api/rooms`       -> named rooms + map metadata
///   `GET  /api/map.png`     -> rendered house map
///   `POST /api/go/<room>`   -> Nav2 goal to a named room   (Bearer token)
///   `POST /api/drive`       -> manual joystick velocity    (Master token)
///   `POST /api/drive/stop`  -> instant manual drive stop   (Master token)
///   `POST /api/unplug`      -> confirm float-rail unplugged (Bearer token)
///   `POST /api/stop`        -> E-STOP                      (Bearer token)
///   `POST /api/localize`    -> "Find Me" scan-match        (Bearer token)
///   `POST /api/explore/...` -> frontier explorer start/stop (Bearer token)
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

class DriveVelocity {
  const DriveVelocity(this.linear, this.angular);

  final double linear;
  final double angular;

  static const zero = DriveVelocity(0.0, 0.0);
}

/// Maps normalized screen joystick deflection (`normX`, `normY` in `[-1, 1]`)
/// to ROS REP-103 velocities:
///   - drag UP (`normY < 0`)    -> `+linear` (forward)
///   - drag RIGHT (`normX > 0`) -> `-angular` (clockwise right turn)
///   - drag LEFT (`normX < 0`)  -> `+angular` (counter-clockwise left turn)
/// Clamps to unit circle, applies deadzone, and scales by Slow (50%) or Normal (100%) caps.
DriveVelocity mapJoystickToVelocity(
  double normX,
  double normY, {
  required bool slowMode,
  double maxLinearNormal = 0.30,
  double maxAngularNormal = 0.80,
  double deadzone = 0.08,
}) {
  final mag = math.sqrt(normX * normX + normY * normY);
  if (mag < deadzone || !mag.isFinite) {
    return DriveVelocity.zero;
  }
  final scale = mag > 1.0 ? (1.0 / mag) : 1.0;
  final cx = normX * scale;
  final cy = normY * scale;
  final capFactor = slowMode ? 0.5 : 1.0;
  final lin = (-cy) * maxLinearNormal * capFactor;
  final ang = (-cx) * maxAngularNormal * capFactor;
  return DriveVelocity(
    double.parse(lin.toStringAsFixed(4)),
    double.parse(ang.toStringAsFixed(4)),
  );
}

class TrackMateApiException implements Exception {
  const TrackMateApiException(
    this.message, {
    this.statusCode,
    this.isUnauthorized = false,
    this.isForbidden = false,
    this.canConfirmUnplugged = false,
    this.obstacleHalted = false,
    this.blockedReason,
  });

  final String message;
  final int? statusCode;
  final bool isUnauthorized;
  final bool isForbidden;
  final bool canConfirmUnplugged;
  final bool obstacleHalted;
  final String? blockedReason;

  bool get needsSettings => isUnauthorized || isForbidden;

  @override
  String toString() => message;
}

class MapMeta {
  const MapMeta({
    required this.width,
    required this.height,
    required this.resolution,
    required this.originX,
    required this.originY,
  });

  final int width;
  final int height;
  final double resolution;
  final double originX;
  final double originY;

  factory MapMeta.fromJson(Map<String, dynamic> j) => MapMeta(
        width: (j['width'] as num?)?.toInt() ?? 0,
        height: (j['height'] as num?)?.toInt() ?? 0,
        resolution: (j['resolution'] as num?)?.toDouble() ?? 0.05,
        originX: (j['origin_x'] as num?)?.toDouble() ?? 0,
        originY: (j['origin_y'] as num?)?.toDouble() ?? 0,
      );

  /// World (map frame) -> map image pixel coordinates (matches trackmate_api & rasp-display).
  ({double px, double py}) worldToPixel(double x, double y) {
    final px = (x - originX) / resolution;
    final py = (height - 1) - (y - originY) / resolution;
    return (px: px, py: py);
  }
}

class Room {
  const Room({
    required this.id,
    required this.name,
    required this.x,
    required this.y,
    required this.yaw,
    this.description = '',
  });

  final String id;
  final String name;
  final double x;
  final double y;
  final double yaw;
  final String description;

  factory Room.fromJson(Map<String, dynamic> j) => Room(
        id: j['id'] as String,
        name: j['name'] as String? ?? j['id'] as String,
        x: (j['x'] as num).toDouble(),
        y: (j['y'] as num).toDouble(),
        yaw: (j['yaw'] as num?)?.toDouble() ?? 0,
        description: j['description'] as String? ?? '',
      );
}

class TrackMateStatus {
  const TrackMateStatus({
    required this.online,
    required this.mood,
    required this.statusText,
    required this.moving,
    required this.localizing,
    required this.navState,
    required this.charging,
    required this.lowBattery,
    required this.batteryStale,
    this.batteryMv,
    this.batteryPct,
    this.batteryV,
    this.roomId,
    this.roomLabel,
    this.targetRoom,
    this.targetLabel,
    this.distanceRemaining,
    this.poseX = 0,
    this.poseY = 0,
    this.poseYaw = 0,
    this.poseKnown = false,
    this.poseUncertainty,
    this.angularZ = 0,
    this.mapMeta,
    this.activeShowName,
    this.activeShowTitle,
    this.activeShowDance = false,
    this.activeShowTune = false,
    this.activeShowQuietOverride = false,
  });

  final bool online;

  /// idle | navigating | exploring | recovering | arrived | sleepy |
  /// charging | offline  (computed by the bridge, same as rasp-display)
  final String mood;
  final String statusText;
  final bool moving;
  final bool localizing;

  /// idle | navigating | recovering | arrived | failed | stopped |
  /// localized | low_confidence | offline
  final String navState;
  final bool charging;
  final bool lowBattery;

  /// True when the battery topic has gone silent past the bridge's
  /// staleness window — batteryPct/batteryV are null then. Never show
  /// a frozen percentage.
  final bool batteryStale;
  final int? batteryMv;
  final int? batteryPct;
  final double? batteryV;
  final String? roomId;
  final String? roomLabel;
  final String? targetRoom;
  final String? targetLabel;
  final double? distanceRemaining;
  final double poseX;
  final double poseY;
  final double poseYaw;
  final bool poseKnown;
  final double? poseUncertainty;
  final double angularZ;
  final MapMeta? mapMeta;
  final String? activeShowName;
  final String? activeShowTitle;
  final bool activeShowDance;
  final bool activeShowTune;
  final bool activeShowQuietOverride;

  static const offline = TrackMateStatus(
    online: false,
    mood: 'offline',
    statusText: 'TrackMate is offline',
    moving: false,
    localizing: false,
    navState: 'offline',
    charging: false,
    lowBattery: false,
    batteryStale: false,
  );

  factory TrackMateStatus.fromJson(Map<String, dynamic> j) {
    final pose = (j['pose'] as Map<String, dynamic>?) ?? const {};
    final vel = (j['velocity'] as Map<String, dynamic>?) ?? const {};
    final meta = j['map_meta'] as Map<String, dynamic>?;
    final show = j['active_show'] as Map<String, dynamic>?;
    return TrackMateStatus(
      online: j['online'] as bool? ?? true,
      mood: j['mood'] as String? ?? 'idle',
      statusText: j['status_text'] as String? ?? '',
      moving: j['moving'] as bool? ?? false,
      localizing: j['localizing'] as bool? ?? false,
      navState: j['nav_state'] as String? ?? 'idle',
      charging: j['charging'] as bool? ?? false,
      lowBattery: j['low_battery'] as bool? ?? false,
      batteryStale: j['battery_stale'] as bool? ?? false,
      batteryMv: (j['battery_mv'] as num?)?.toInt(),
      batteryPct: (j['battery_pct'] as num?)?.toInt(),
      batteryV: (j['battery_v'] as num?)?.toDouble(),
      roomId: j['room'] as String?,
      roomLabel: j['room_label'] as String?,
      targetRoom: j['target_room'] as String?,
      targetLabel: j['target_label'] as String?,
      distanceRemaining: (j['distance_remaining'] as num?)?.toDouble(),
      poseX: (pose['x'] as num?)?.toDouble() ?? 0,
      poseY: (pose['y'] as num?)?.toDouble() ?? 0,
      poseYaw: (pose['yaw'] as num?)?.toDouble() ?? 0,
      poseKnown: pose['known'] as bool? ?? false,
      poseUncertainty: (pose['uncertainty'] as num?)?.toDouble(),
      angularZ: (vel['angular_z'] as num?)?.toDouble() ?? 0,
      mapMeta: meta == null ? null : MapMeta.fromJson(meta),
      activeShowName: show?['name'] as String?,
      activeShowTitle: show?['title'] as String?,
      activeShowDance: show?['dance'] as bool? ?? false,
      activeShowTune: show?['tune'] as bool? ?? false,
      activeShowQuietOverride:
          show?['quiet_hours_overridden'] as bool? ?? false,
    );
  }
}

class WifiSurveyStatus {
  const WifiSurveyStatus({
    required this.active,
    required this.mode,
    required this.sampleCount,
    this.sessionSamples = 0,
    this.drops = const {},
    this.rssiMin,
    this.rssiMax,
    this.rssiAvg,
    this.band,
    this.channel,
    this.lastTimestamp,
    this.lastRssi,
    this.hasHeatmap = false,
  });

  final bool active;
  final String mode;
  final int sampleCount;
  final int sessionSamples;
  final Map<String, int> drops;
  final double? rssiMin;
  final double? rssiMax;
  final double? rssiAvg;
  final String? band;
  final int? channel;
  final String? lastTimestamp;
  final double? lastRssi;
  final bool hasHeatmap;

  factory WifiSurveyStatus.fromJson(Map<String, dynamic> j) {
    final rawDrops = j['drops'];
    final parsedDrops = <String, int>{};
    if (rawDrops is Map) {
      rawDrops.forEach((k, v) {
        if (k is String && v is num) {
          parsedDrops[k] = v.toInt();
        }
      });
    }
    return WifiSurveyStatus(
      active: j['active'] as bool? ?? false,
      mode: j['mode'] as String? ?? 'idle',
      sampleCount: (j['sample_count'] as num?)?.toInt() ?? 0,
      sessionSamples: (j['session_samples'] as num?)?.toInt() ?? 0,
      drops: parsedDrops,
      rssiMin: (j['rssi_min'] as num?)?.toDouble(),
      rssiMax: (j['rssi_max'] as num?)?.toDouble(),
      rssiAvg: (j['rssi_avg'] as num?)?.toDouble(),
      band: j['band'] as String?,
      channel: (j['channel'] as num?)?.toInt(),
      lastTimestamp: j['last_timestamp'] as String?,
      lastRssi: (j['last_rssi'] as num?)?.toDouble(),
      hasHeatmap: j['has_heatmap'] as bool? ?? false,
    );
  }
}

class HealthCheckItem {
  const HealthCheckItem({
    required this.host,
    required this.category,
    required this.id,
    required this.label,
    required this.status,
    required this.value,
    this.detail = '',
  });

  final String host;
  final String category;
  final String id;
  final String label;
  final String status; // ok | warn | fail
  final String value;
  final String detail;

  factory HealthCheckItem.fromJson(Map<String, dynamic> j) => HealthCheckItem(
        host: j['host'] as String? ?? 'pi5',
        category: j['category'] as String? ?? 'system',
        id: j['id'] as String? ?? '',
        label: j['label'] as String? ?? '',
        status: j['status'] as String? ?? 'ok',
        value: j['value'] as String? ?? '',
        detail: j['detail'] as String? ?? '',
      );
}

class FloodProbeResult {
  const FloodProbeResult({
    required this.status,
    required this.durationSec,
    required this.streamBytes,
    required this.pi5EthRxKb,
    required this.pi5WlanRxKb,
    required this.pi5TailscaleRxKb,
    required this.pi5UdpRcvbufErrors,
    required this.pi5IpReasmFails,
    required this.jetsonOnline,
    required this.jetsonEthTxKb,
    required this.jetsonWifiTxKb,
    required this.jetsonTailscaleTxKb,
    this.anomalies = const [],
    this.timestamp = 0,
  });

  final String status; // ok | warn | fail
  final double durationSec;
  final int streamBytes;
  final double pi5EthRxKb;
  final double pi5WlanRxKb;
  final double pi5TailscaleRxKb;
  final int pi5UdpRcvbufErrors;
  final int pi5IpReasmFails;
  final bool jetsonOnline;
  final double jetsonEthTxKb;
  final double jetsonWifiTxKb;
  final double jetsonTailscaleTxKb;
  final List<HealthCheckItem> anomalies;
  final double timestamp;

  factory FloodProbeResult.fromJson(Map<String, dynamic> j) {
    final rawAnom = j['anomalies'] as List<dynamic>? ?? const [];
    return FloodProbeResult(
      status: j['status'] as String? ?? 'ok',
      durationSec: (j['duration_sec'] as num?)?.toDouble() ?? 0,
      streamBytes: (j['stream_bytes'] as num?)?.toInt() ?? 0,
      pi5EthRxKb: (j['pi5_eth_rx_kb'] as num?)?.toDouble() ?? 0,
      pi5WlanRxKb: (j['pi5_wlan_rx_kb'] as num?)?.toDouble() ?? 0,
      pi5TailscaleRxKb: (j['pi5_tailscale_rx_kb'] as num?)?.toDouble() ?? 0,
      pi5UdpRcvbufErrors: (j['pi5_udp_rcvbuf_errors'] as num?)?.toInt() ?? 0,
      pi5IpReasmFails: (j['pi5_ip_reasm_fails'] as num?)?.toInt() ?? 0,
      jetsonOnline: j['jetson_online'] as bool? ?? false,
      jetsonEthTxKb: (j['jetson_eth_tx_kb'] as num?)?.toDouble() ?? 0,
      jetsonWifiTxKb: (j['jetson_wifi_tx_kb'] as num?)?.toDouble() ?? 0,
      jetsonTailscaleTxKb: (j['jetson_tailscale_tx_kb'] as num?)?.toDouble() ?? 0,
      anomalies: rawAnom
          .whereType<Map<String, dynamic>>()
          .map(HealthCheckItem.fromJson)
          .toList(),
      timestamp: (j['timestamp'] as num?)?.toDouble() ?? 0,
    );
  }
}

class HostHealthReport {
  const HostHealthReport({
    required this.online,
    this.summary = const {},
    this.fastdds = const {},
    this.checks = const [],
  });

  final bool online;
  final Map<String, dynamic> summary;
  final Map<String, dynamic> fastdds;
  final List<HealthCheckItem> checks;

  factory HostHealthReport.fromJson(Map<String, dynamic> j) {
    final rawChecks = j['checks'] as List<dynamic>? ?? const [];
    return HostHealthReport(
      online: j['online'] as bool? ?? false,
      summary: (j['summary'] as Map<String, dynamic>?) ?? const {},
      fastdds: (j['fastdds'] as Map<String, dynamic>?) ?? const {},
      checks: rawChecks
          .whereType<Map<String, dynamic>>()
          .map(HealthCheckItem.fromJson)
          .toList(),
    );
  }
}

class FullHealthReport {
  const FullHealthReport({
    required this.overall,
    required this.okCount,
    required this.warnCount,
    required this.failCount,
    this.anomalies = const [],
    this.appApiRttMs,
    this.cameraSnapshotMs,
    this.jetsonEthRttMs,
    required this.pi5,
    required this.jetson,
    this.lastProbe,
    this.timestamp = 0,
  });

  final String overall; // ok | warn | fail
  final int okCount;
  final int warnCount;
  final int failCount;
  final List<HealthCheckItem> anomalies;
  final double? appApiRttMs;
  final double? cameraSnapshotMs;
  final double? jetsonEthRttMs;
  final HostHealthReport pi5;
  final HostHealthReport jetson;
  final FloodProbeResult? lastProbe;
  final double timestamp;

  factory FullHealthReport.fromJson(
    Map<String, dynamic> j, {
    double? appApiRttMs,
  }) {
    final counts = (j['counts'] as Map<String, dynamic>?) ?? const {};
    final rawAnom = j['anomalies'] as List<dynamic>? ?? const [];
    final rawProbe = j['last_probe'] as Map<String, dynamic>?;
    return FullHealthReport(
      overall: j['overall'] as String? ?? 'ok',
      okCount: (counts['ok'] as num?)?.toInt() ?? 0,
      warnCount: (counts['warn'] as num?)?.toInt() ?? 0,
      failCount: (counts['fail'] as num?)?.toInt() ?? 0,
      anomalies: rawAnom
          .whereType<Map<String, dynamic>>()
          .map(HealthCheckItem.fromJson)
          .toList(),
      appApiRttMs: appApiRttMs,
      cameraSnapshotMs: (j['camera_snapshot_ms'] as num?)?.toDouble(),
      jetsonEthRttMs: (j['jetson_eth_rtt_ms'] as num?)?.toDouble(),
      pi5: HostHealthReport.fromJson(
        (j['pi5'] as Map<String, dynamic>?) ?? const {},
      ),
      jetson: HostHealthReport.fromJson(
        (j['jetson'] as Map<String, dynamic>?) ?? const {},
      ),
      lastProbe: rawProbe == null ? null : FloodProbeResult.fromJson(rawProbe),
      timestamp: (j['timestamp'] as num?)?.toDouble() ?? 0,
    );
  }
}

String normalizeBaseUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return '';
  final withScheme =
      (trimmed.startsWith('http://') || trimmed.startsWith('https://'))
          ? trimmed
          : 'http://$trimmed';
  final parsed = Uri.tryParse(withScheme);
  if (parsed == null ||
      (parsed.scheme != 'http' && parsed.scheme != 'https') ||
      !parsed.hasAuthority ||
      parsed.host.isEmpty) {
    return '';
  }
  return withScheme.replaceAll(RegExp(r'/+$'), '');
}

class TrackMateClient {
  TrackMateClient({
    required String baseUrl,
    this.token = '',
    http.Client? httpClient,
    http.Client Function()? httpClientFactory,
  })  : baseUrl = normalizeBaseUrl(baseUrl),
        _httpClientFactory = httpClientFactory,
        _http = httpClient ??
            (httpClientFactory != null ? httpClientFactory() : http.Client()),
        _ownsHttp = httpClient == null || httpClientFactory != null;

  /// e.g. http://trackmate:8090 (Tailscale MagicDNS)
  final String baseUrl;

  /// Bearer token for POST endpoints (bridge fails closed with 403 when unconfigured).
  /// Stored via flutter_secure_storage; never logged.
  final String token;

  final http.Client Function()? _httpClientFactory;
  http.Client _http;
  final bool _ownsHttp;
  int _httpResetCount = 0;
  int _idempotencySeq = 0;

  int get httpResetCount => _httpResetCount;

  static const _getTimeout = Duration(milliseconds: 3000);
  static const _roomsTimeout = Duration(milliseconds: 4000);
  static const _heavyGetTimeout = Duration(milliseconds: 6000);
  static const _postTimeout = Duration(seconds: 5);
  static const Map<String, String> _baseHeaders =
      kIsWeb ? <String, String>{} : {'Connection': 'close'};

  /// Live boot configuration for TrackMate's Aurora 930 RGB stream via web_video_server.
  static const int defaultCameraPort = 8080;
  static const String defaultCameraTopic =
      '/ascamera/camera_publisher/rgb0/image';

  /// Recreate the underlying HTTP client on app resume so stale keep-alive
  /// sockets from before backgrounding cannot stall immediate reconnect polls.
  void resetHttpClient() {
    final factory = _httpClientFactory;
    if (factory != null) {
      final old = _http;
      _http = factory();
      _httpResetCount++;
      old.close();
      return;
    }
    if (_ownsHttp) {
      final old = _http;
      _http = http.Client();
      _httpResetCount++;
      old.close();
      return;
    }
    _httpResetCount++;
  }

  void close() {
    if (_ownsHttp) _http.close();
  }

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  /// Derives the camera server origin (`http://<trackmate-host>:8080`) from [baseUrl].
  Uri? _cameraBaseUri(int port) {
    if (baseUrl.isEmpty) return null;
    final parsed = Uri.tryParse(baseUrl);
    if (parsed == null || parsed.host.isEmpty) return null;
    return Uri(scheme: parsed.scheme, host: parsed.host, port: port);
  }

  /// MJPEG stream URL served by `web_video_server` on TrackMate.
  /// Note: `web_video_server` expects raw `/` in `topic=` (does not decode `%2F`).
  Uri? cameraStreamUri({
    int port = defaultCameraPort,
    String topic = defaultCameraTopic,
    int quality = 70,
  }) {
    final origin = _cameraBaseUri(port);
    if (origin == null) return null;
    final cleanTopic = topic.trim();
    return Uri.parse(
      '${origin.origin}/stream?topic=$cleanTopic&type=mjpeg&quality=$quality',
    );
  }

  /// Single-frame JPEG snapshot URL served by `web_video_server` on TrackMate.
  Uri? cameraSnapshotUri({
    int port = defaultCameraPort,
    String topic = defaultCameraTopic,
  }) {
    final origin = _cameraBaseUri(port);
    if (origin == null) return null;
    final cleanTopic = topic.trim();
    return Uri.parse('${origin.origin}/snapshot?topic=$cleanTopic');
  }

  Map<String, String> get _authHeaders => {
        ..._baseHeaders,
        if (token.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  Future<http.Response> _getWithRetry(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
    int maxAttempts = 2,
    Duration retryDelay = const Duration(milliseconds: 200),
  }) async {
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        return await _http.get(uri, headers: headers).timeout(timeout);
      } on http.ClientException {
        if (attempt + 1 < maxAttempts) {
          await Future<void>.delayed(retryDelay);
          continue;
        }
        rethrow;
      } on TimeoutException {
        if (attempt + 1 < maxAttempts) {
          await Future<void>.delayed(retryDelay);
          continue;
        }
        rethrow;
      }
    }
    throw StateError('Unreachable');
  }

  /// Returns null when TrackMate is unreachable (powered off / off Wi-Fi).
  Future<TrackMateStatus?> fetchStatus() async {
    if (baseUrl.isEmpty) return null;
    try {
      final resp = await _http
          .get(_uri('/api/status'), headers: _baseHeaders)
          .timeout(_getTimeout);
      if (resp.statusCode != 200) return null;
      return TrackMateStatus.fromJson(
          jsonDecode(resp.body) as Map<String, dynamic>);
    } catch (_) {
      // Do not close the shared client here: concurrent GETs (rooms, map,
      // Wi-Fi heatmap) share it and every request already sends Connection: close.
      return null;
    }
  }

  Future<List<Room>> fetchRooms() async {
    final resp = await _getWithRetry(
      _uri('/api/rooms'),
      headers: _baseHeaders,
      timeout: _roomsTimeout,
    );
    if (resp.statusCode != 200) {
      throw TrackMateApiException(
        'Failed to load rooms (HTTP ${resp.statusCode})',
        statusCode: resp.statusCode,
      );
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final rawRooms = data['rooms'] as List<dynamic>? ?? const [];
    return rawRooms
        .map((r) => Room.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  Future<List<int>> fetchMapPng() async {
    final resp = await _getWithRetry(
      _uri('/api/map.png'),
      headers: _baseHeaders,
      timeout: _heavyGetTimeout,
    );
    if (resp.statusCode != 200) {
      throw TrackMateApiException(
        'Failed to load map (HTTP ${resp.statusCode})',
        statusCode: resp.statusCode,
      );
    }
    return resp.bodyBytes;
  }

  String _extractError(http.Response resp, String fallbackPath) {
    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is Map<String, dynamic> && decoded['error'] is String) {
        return decoded['error'] as String;
      }
    } catch (_) {
      // fall through
    }
    return '$fallbackPath: HTTP ${resp.statusCode}';
  }

  Future<String> _post(
    String path, {
    Map<String, dynamic>? body,
    bool retryOnConnectionDrop = false,
    String? idempotencyKey,
    Duration retryDelay = const Duration(milliseconds: 150),
  }) async {
    final headers = <String, String>{
      ..._authHeaders,
      if (body != null) 'Content-Type': 'application/json',
      if (idempotencyKey != null && idempotencyKey.isNotEmpty)
        'Idempotency-Key': idempotencyKey,
    };
    final encodedBody = body == null ? null : jsonEncode(body);
    final maxAttempts = retryOnConnectionDrop ? 2 : 1;
    late http.Response resp;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        resp = await _http
            .post(
              _uri(path),
              headers: headers,
              body: encodedBody,
            )
            .timeout(_postTimeout);
        break;
      } on http.ClientException {
        if (attempt + 1 < maxAttempts) {
          resetHttpClient();
          await Future<void>.delayed(retryDelay);
          continue;
        }
        rethrow;
      } on TimeoutException {
        if (attempt + 1 < maxAttempts) {
          resetHttpClient();
          await Future<void>.delayed(retryDelay);
          continue;
        }
        rethrow;
      }
    }
    if (resp.statusCode == 401) {
      throw const TrackMateApiException(
        'Unauthorized — check the API token in Settings',
        statusCode: 401,
        isUnauthorized: true,
      );
    }
    if (resp.statusCode == 403) {
      throw TrackMateApiException(
        _extractError(resp, path),
        statusCode: 403,
        isForbidden: true,
      );
    }
    if (resp.statusCode == 409) {
      var canUnplug = false;
      var obstacleHalted = false;
      String? blockedReason;
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic>) {
          canUnplug = decoded['can_confirm_unplugged'] == true;
          obstacleHalted = decoded['obstacle_halted'] == true;
          if (decoded['blocked_reason'] is String) {
            blockedReason = decoded['blocked_reason'] as String;
          }
        }
      } catch (_) {
        // ignore
      }
      throw TrackMateApiException(
        _extractError(resp, path),
        statusCode: 409,
        canConfirmUnplugged: canUnplug,
        obstacleHalted: obstacleHalted,
        blockedReason: blockedReason,
      );
    }
    if (resp.statusCode >= 400) {
      throw TrackMateApiException(
        _extractError(resp, path),
        statusCode: resp.statusCode,
      );
    }
    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is Map<String, dynamic> && decoded['message'] is String) {
        return decoded['message'] as String;
      }
    } catch (_) {
      // ignore
    }
    return 'OK';
  }

  Future<String> goToRoom(String roomId, {bool unpluggedConfirmed = false}) {
    final key =
        'go-$roomId-${DateTime.now().microsecondsSinceEpoch}-${++_idempotencySeq}';
    return _post(
      '/api/go/${Uri.encodeComponent(roomId)}'
      '${unpluggedConfirmed ? '?unplugged=true' : ''}',
      retryOnConnectionDrop: true,
      idempotencyKey: key,
    );
  }
  Future<String> drive({
    required double linear,
    required double angular,
    bool unpluggedConfirmed = false,
  }) =>
      _post(
        '/api/drive${unpluggedConfirmed ? '?unplugged=true' : ''}',
        body: {'linear': linear, 'angular': angular},
      );
  Future<String> driveStop() =>
      _post('/api/drive/stop', retryOnConnectionDrop: true);
  Future<String> confirmUnplugged() => _post('/api/unplug');
  Future<String> setPoseRoom(String roomId) =>
      _post('/api/pose/${Uri.encodeComponent(roomId)}');
  Future<String> stop() => _post('/api/stop', retryOnConnectionDrop: true);
  Future<String> localize() => _post('/api/localize');
  Future<String> explore(bool start, {bool unpluggedConfirmed = false}) =>
      _post('/api/explore/${start ? 'start' : 'stop'}'
          '${start && unpluggedConfirmed ? '?unplugged=true' : ''}');

  Future<String> startShow({
    required String name,
    bool dance = false,
    bool tune = true,
    bool quietOverride = false,
    bool unpluggedConfirmed = false,
  }) =>
      _post(
        '/api/show/start${unpluggedConfirmed ? '?unplugged=true' : ''}',
        body: {
          'name': name,
          'dance': dance,
          'tune': tune,
          'quiet_override': quietOverride,
          'source': 'app',
        },
      );

  Future<String> stopShow() =>
      _post('/api/show/stop', retryOnConnectionDrop: true);

  /// Fetches the master-only transparent Wi-Fi heatmap overlay PNG.
  /// Returns null on HTTP 404 (no survey recorded yet); throws [TrackMateApiException]
  /// on 401/403 auth failures.
  Future<Uint8List?> fetchWifiHeatmapPng({String? band}) async {
    final qs = (band != null && band.trim().isNotEmpty && band != 'all')
        ? '?band=${Uri.encodeQueryComponent(band.trim())}'
        : '';
    final resp = await _getWithRetry(
      _uri('/api/wifi_heatmap.png$qs'),
      headers: _authHeaders,
      timeout: _heavyGetTimeout,
    );
    if (resp.statusCode == 404) {
      return null;
    }
    if (resp.statusCode == 401) {
      throw const TrackMateApiException(
        'Unauthorized — check the API token in Settings',
        statusCode: 401,
        isUnauthorized: true,
      );
    }
    if (resp.statusCode == 403) {
      throw TrackMateApiException(
        _extractError(resp, '/api/wifi_heatmap.png'),
        statusCode: 403,
        isForbidden: true,
      );
    }
    if (resp.statusCode >= 400) {
      throw TrackMateApiException(
        _extractError(resp, '/api/wifi_heatmap.png'),
        statusCode: resp.statusCode,
      );
    }
    return resp.bodyBytes;
  }

  /// Fetches master-only Wi-Fi survey status (strictly BSSID-free).
  Future<WifiSurveyStatus> fetchWifiSurveyStatus() async {
    final resp = await _getWithRetry(
      _uri('/api/wifi_survey/status'),
      headers: _authHeaders,
      timeout: _roomsTimeout,
    );
    if (resp.statusCode == 401) {
      throw const TrackMateApiException(
        'Unauthorized — check the API token in Settings',
        statusCode: 401,
        isUnauthorized: true,
      );
    }
    if (resp.statusCode == 403) {
      throw TrackMateApiException(
        _extractError(resp, '/api/wifi_survey/status'),
        statusCode: 403,
        isForbidden: true,
      );
    }
    if (resp.statusCode >= 400) {
      throw TrackMateApiException(
        _extractError(resp, '/api/wifi_survey/status'),
        statusCode: resp.statusCode,
      );
    }
    return WifiSurveyStatus.fromJson(
      jsonDecode(resp.body) as Map<String, dynamic>,
    );
  }

  Future<String> startWifiSurvey({
    String mode = 'continuous',
    int? samples,
  }) =>
      _post(
        '/api/wifi_survey/start',
        body: {
          'mode': mode,
          if (samples != null) 'samples': samples,
        },
      );

  Future<String> stopWifiSurvey() => _post('/api/wifi_survey/stop');

  /// Fetches master-only combined Pi 5 + Jetson health report and measures App->Pi RTT.
  Future<FullHealthReport> fetchFullHealth() async {
    final sw = Stopwatch()..start();
    final resp = await _getWithRetry(
      _uri('/api/health/full'),
      headers: _authHeaders,
      timeout: _heavyGetTimeout,
    );
    sw.stop();
    if (resp.statusCode == 401) {
      throw const TrackMateApiException(
        'Unauthorized — check the Master API token in Settings',
        statusCode: 401,
        isUnauthorized: true,
      );
    }
    if (resp.statusCode == 403) {
      throw TrackMateApiException(
        _extractError(resp, '/api/health/full'),
        statusCode: 403,
        isForbidden: true,
      );
    }
    if (resp.statusCode >= 400) {
      throw TrackMateApiException(
        _extractError(resp, '/api/health/full'),
        statusCode: resp.statusCode,
      );
    }
    return FullHealthReport.fromJson(
      jsonDecode(resp.body) as Map<String, dynamic>,
      appApiRttMs: sw.elapsedMicroseconds / 1000.0,
    );
  }

  /// Runs an on-demand 2-second live camera-stream FastDDS anti-flood probe (Master only).
  Future<FloodProbeResult> runHealthFloodProbe() async {
    final resp = await _http
        .post(_uri('/api/health/probe'), headers: _authHeaders)
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode == 401) {
      throw const TrackMateApiException(
        'Unauthorized — check the Master API token in Settings',
        statusCode: 401,
        isUnauthorized: true,
      );
    }
    if (resp.statusCode == 403) {
      throw TrackMateApiException(
        _extractError(resp, '/api/health/probe'),
        statusCode: 403,
        isForbidden: true,
      );
    }
    if (resp.statusCode >= 400) {
      throw TrackMateApiException(
        _extractError(resp, '/api/health/probe'),
        statusCode: resp.statusCode,
      );
    }
    return FloodProbeResult.fromJson(
      jsonDecode(resp.body) as Map<String, dynamic>,
    );
  }
}
