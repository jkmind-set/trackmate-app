/// Live mini-map: house.pgm rendered by the bridge (/api/map.png),
/// with room markers, target line, and TrackMate's pose painted over it.
/// Matches rasp-display's world->pixel math and live status summary.
library;

import 'dart:math' as math;
import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/trackmate_client.dart';
import '../state/status_provider.dart';
import '../state/wifi_heatmap_provider.dart';

final mapPngProvider = FutureProvider<Uint8List?>((ref) async {
  final client = ref.watch(clientProvider);
  final isOnline =
      ref.watch(statusProvider.select((s) => s.valueOrNull?.online ?? false));
  ref.watch(mapRefreshTickProvider);
  if (client == null || !isOnline) return null;
  return fetchWithCancellableRetry<Uint8List?>(
    ref: ref,
    fetch: () async => Uint8List.fromList(await client.fetchMapPng()),
    fallback: null,
  );
});

class MiniMap extends ConsumerWidget {
  const MiniMap({super.key, this.onFindMe, this.onStop});

  final VoidCallback? onFindMe;
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status =
        ref.watch(statusProvider).valueOrNull ?? TrackMateStatus.offline;
    final rooms = ref.watch(roomsProvider).valueOrNull ?? const <Room>[];
    final mapAsync = ref.watch(mapPngProvider);
    final png = mapAsync.valueOrNull;
    final wifi = ref.watch(wifiHeatmapProvider);
    final meta = status.mapMeta;

    ref.listen<WifiHeatmapState>(wifiHeatmapProvider, (prev, next) {
      if (next.noticeMessage != null &&
          next.noticeSeq != (prev?.noticeSeq ?? 0)) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(next.noticeMessage!)));
      }
    });

    if (!status.online || meta == null || meta.width == 0) {
      return const Center(
        child: Text(
          'Map unavailable — TrackMate offline?',
          style: TextStyle(color: Color(0xFF94A3B8)),
        ),
      );
    }

    if (png == null) {
      if (mapAsync.isLoading) {
        return const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(strokeWidth: 2),
              SizedBox(height: 12),
              Text(
                'Loading map...',
                style: TextStyle(color: Color(0xFF94A3B8)),
              ),
            ],
          ),
        );
      }
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Map failed to load',
              style: TextStyle(color: Color(0xFF94A3B8)),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const Key('map_retry_button'),
              onPressed: () =>
                  ref.read(mapRefreshTickProvider.notifier).state++,
              child: const Text('Retry'),
            ),
          ],
        ),
      );
    }

    final uncertain =
        status.poseUncertainty != null && status.poseUncertainty! > 0.6;

    return Column(
      children: [
        if (!wifi.guestOrForbidden) ...[
          Row(
            children: [
              FilterChip(
                key: const Key('wifi_toggle_pill'),
                avatar: wifi.loading
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        Icons.wifi,
                        size: 16,
                        color: wifi.enabled
                            ? const Color(0xFF34D399)
                            : const Color(0xFF94A3B8),
                      ),
                label: const Text('Wi-Fi'),
                selected: wifi.enabled,
                onSelected: wifi.loading
                    ? null
                    : (selected) =>
                        ref.read(wifiHeatmapProvider.notifier).toggle(),
              ),
              if (wifi.enabled) ...[
                const SizedBox(width: 8),
                IconButton(
                  key: const Key('wifi_refresh_button'),
                  tooltip: 'Refresh Wi-Fi overlay',
                  icon: const Icon(Icons.refresh, size: 20),
                  onPressed: wifi.loading
                      ? null
                      : () =>
                          ref.read(wifiHeatmapProvider.notifier).refresh(),
                ),
              ],
              const Spacer(),
            ],
          ),
          const SizedBox(height: 8),
        ],
        Expanded(
          child: Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF090C12),
                  border: Border.all(color: Colors.white12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: AspectRatio(
                  aspectRatio: meta.width / meta.height,
                  child: Stack(
                    key: const Key('mini_map_stack'),
                    fit: StackFit.expand,
                    children: [
                      Image.memory(
                        png,
                        key: const Key('base_map_image'),
                        fit: BoxFit.contain,
                        filterQuality: FilterQuality.none,
                        gaplessPlayback: true,
                      ),
                      if (wifi.enabled && wifi.pngBytes != null)
                        Opacity(
                          opacity: wifi.opacity,
                          child: Image.memory(
                            wifi.pngBytes!,
                            key: const Key('wifi_heatmap_overlay'),
                            fit: BoxFit.contain,
                            filterQuality: FilterQuality.none,
                            gaplessPlayback: true,
                          ),
                        ),
                      CustomPaint(
                        key: const Key('map_overlay_painter'),
                        painter: _MapOverlayPainter(
                          meta: meta,
                          rooms: rooms,
                          status: status,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (wifi.enabled) ...[
          const SizedBox(height: 8),
          _wifiFooter(ref, wifi),
        ],
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFF131924),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white10),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      status.poseKnown
                          ? (status.roomLabel ?? 'Unknown')
                          : 'Location unknown',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      status.navState == 'navigating' &&
                              status.targetLabel != null
                          ? '→ ${status.targetLabel}${status.distanceRemaining != null ? ' · ${status.distanceRemaining!.toStringAsFixed(1)} m' : ''}'
                          : uncertain
                              ? 'Pose uncertain — tap Find Me'
                              : status.poseKnown
                                  ? '(${status.poseX.toStringAsFixed(2)}, ${status.poseY.toStringAsFixed(2)})'
                                  : status.statusText,
                      style: TextStyle(
                        fontSize: 12,
                        color: uncertain
                            ? const Color(0xFFF59E0B)
                            : const Color(0xFF94A3B8),
                      ),
                    ),
                  ],
                ),
              ),
              if (onFindMe != null) ...[
                OutlinedButton(
                  onPressed: onFindMe,
                  child: const Text('Find Me'),
                ),
                const SizedBox(width: 8),
              ],
              if (onStop != null)
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFDC2626),
                    foregroundColor: Colors.white,
                  ),
                  onPressed: onStop,
                  child: const Text('STOP'),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _wifiFooter(WidgetRef ref, WifiHeatmapState wifi) {
    final st = wifi.status;
    final avgText = st?.rssiAvg != null
        ? 'avg ${st!.rssiAvg!.toStringAsFixed(0)} dBm'
        : 'avg -- dBm';
    final bandText = (st?.band != null && st!.band!.isNotEmpty)
        ? st.band!
        : 'All bands';
    final countText = '${st?.sampleCount ?? 0} samples';

    return Material(
      color: const Color(0xFF131924),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Colors.white10),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '$avgText · $bandText · $countText',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                const Spacer(),
                const Text(
                  '-75',
                  style: TextStyle(fontSize: 10, color: Color(0xFF94A3B8)),
                ),
                const SizedBox(width: 4),
                Container(
                  width: 64,
                  height: 8,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    gradient: const LinearGradient(
                      colors: [
                        Color(0xFFEF4444),
                        Color(0xFFF5C40F),
                        Color(0xFF22C55E),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                const Text(
                  '-40 dBm',
                  style: TextStyle(fontSize: 10, color: Color(0xFF94A3B8)),
                ),
              ],
            ),
            Row(
              children: [
                const Text(
                  'Opacity',
                  style: TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
                ),
                Expanded(
                  child: Slider(
                    key: const Key('wifi_opacity_slider'),
                    value: wifi.opacity,
                    min: 0.2,
                    max: 1.0,
                    onChanged: (v) =>
                        ref.read(wifiHeatmapProvider.notifier).setOpacity(v),
                  ),
                ),
                Text(
                  '${(wifi.opacity * 100).round()}%',
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFF94A3B8),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MapOverlayPainter extends CustomPainter {
  _MapOverlayPainter({
    required this.meta,
    required this.rooms,
    required this.status,
  });

  final MapMeta meta;
  final List<Room> rooms;
  final TrackMateStatus status;

  @override
  void paint(Canvas canvas, Size size) {
    Offset toCanvas(double wx, double wy) {
      final p = meta.worldToPixel(wx, wy);
      return Offset(
        p.px / meta.width * size.width,
        p.py / meta.height * size.height,
      );
    }

    final isNavigating = status.navState == 'navigating';

    // Room markers + labels.
    for (final room in rooms) {
      final c = toCanvas(room.x, room.y);
      final isTarget = isNavigating &&
          ((status.targetRoom != null && status.targetRoom == room.id) ||
              status.targetLabel == room.name);
      final isHere = !isNavigating && status.roomId == room.id;

      final color = isTarget
          ? const Color(0xFFFBBF24)
          : isHere
              ? const Color(0xFF38BDF8)
              : const Color(0xFFCBD5E1);

      canvas.drawCircle(c, isTarget ? 5.5 : 3.8, Paint()..color = color);
      final label = TextPainter(
        text: TextSpan(
          text: room.name,
          style: TextStyle(
            color: color,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      label.paint(canvas, c + const Offset(6, -6));
    }

    if (!status.poseKnown) return;
    final robot = toCanvas(status.poseX, status.poseY);

    // Dashed line to active target room.
    if (isNavigating && (status.targetRoom != null || status.targetLabel != null)) {
      final target = rooms.where(
        (r) =>
            (status.targetRoom != null && r.id == status.targetRoom) ||
            r.name == status.targetLabel,
      );
      if (target.isNotEmpty) {
        final t = toCanvas(target.first.x, target.first.y);
        final dashPaint = Paint()
          ..color = const Color(0xFFF59E0B)
          ..strokeWidth = 2.0;
        const dash = 5.0, gapLen = 4.0;
        final total = (t - robot).distance;
        if (total > 0) {
          final dir = (t - robot) / total;
          for (var d = 0.0; d < total; d += dash + gapLen) {
            canvas.drawLine(
              robot + dir * d,
              robot + dir * math.min(d + dash, total),
              dashPaint,
            );
          }
        }
      }
    }

    // Heading tick + robot dot. Map yaw is CCW from +x; canvas y is flipped.
    final heading = Offset(math.cos(status.poseYaw), -math.sin(status.poseYaw));
    canvas.drawLine(
      robot,
      robot + heading * 16,
      Paint()
        ..color = const Color(0xFF38BDF8)
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(robot, 6.5, Paint()..color = const Color(0xFF38BDF8));
    canvas.drawCircle(
      robot,
      6.5,
      Paint()
        ..color = const Color(0xFF090C12)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_MapOverlayPainter old) =>
      old.status.poseKnown != status.poseKnown ||
      old.status.poseX != status.poseX ||
      old.status.poseY != status.poseY ||
      old.status.poseYaw != status.poseYaw ||
      old.status.poseUncertainty != status.poseUncertainty ||
      old.status.navState != status.navState ||
      old.status.roomId != status.roomId ||
      old.status.targetRoom != status.targetRoom ||
      old.status.targetLabel != status.targetLabel ||
      old.rooms != rooms;
}
