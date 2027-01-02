/// Visibility- and lifecycle-gated camera view for TrackMate's Aurora 930 RGB feed.
///
/// Streams MJPEG from `web_video_server` (port 8080, `/ascamera/camera_publisher/rgb0/image`)
/// ONLY while the Camera tab is visible and the app is in the foreground.
/// Includes an instant Snapshot-on-tap mode as a low-bandwidth / ColorOS fallback.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../api/trackmate_client.dart';
import '../state/status_provider.dart';
import 'mjpeg_parser.dart';
import 'web_mjpeg_view_stub.dart'
    if (dart.library.js_interop) 'web_mjpeg_view.dart';

enum CameraMode { live, snapshot }

class CameraView extends ConsumerStatefulWidget {
  const CameraView({
    super.key,
    required this.active,
    this.onStop,
  });

  /// Must be true ONLY when this tab is visible, no modal route covers it,
  /// and TrackMate is online.
  final bool active;
  final VoidCallback? onStop;

  @override
  ConsumerState<CameraView> createState() => _CameraViewState();
}

class _CameraViewState extends ConsumerState<CameraView>
    with WidgetsBindingObserver {
  CameraMode _mode = CameraMode.live;
  bool _appResumed = true;

  Uint8List? _frame;
  DateTime? _lastFrameAt;
  double? _fps;
  bool _connecting = false;
  bool _snapshotLoading = false;
  String? _error;

  http.Client? _streamClient;
  StreamSubscription<List<int>>? _streamSub;
  Timer? _stallTimer;
  final MjpegFrameParser _parser = MjpegFrameParser();
  int _streamEpoch = 0;

  bool get _shouldStream =>
      widget.active && _appResumed && _mode == CameraMode.live;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncPlayback();
    });
  }

  @override
  void didUpdateWidget(covariant CameraView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _syncPlayback();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = kIsWeb
        ? (state == AppLifecycleState.resumed ||
            state == AppLifecycleState.inactive)
        : state == AppLifecycleState.resumed;
    if (resumed == _appResumed) return;
    _appResumed = resumed;
    _syncPlayback();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopStream();
    super.dispose();
  }

  void _syncPlayback() {
    if (kIsWeb) {
      _stopStream();
      if (_shouldStream) {
        if (mounted) {
          setState(() {
            _connecting = true;
            _error = null;
          });
        }
      } else {
        if (mounted) setState(() {});
        if (widget.active &&
            _appResumed &&
            _mode == CameraMode.snapshot &&
            _frame == null &&
            !_snapshotLoading) {
          _fetchSnapshot();
        }
      }
      return;
    }
    if (_shouldStream) {
      _startStream();
    } else {
      _stopStream();
      if (widget.active &&
          _appResumed &&
          _mode == CameraMode.snapshot &&
          _frame == null &&
          !_snapshotLoading) {
        _fetchSnapshot();
      }
    }
  }

  void _reconnectLive() {
    if (kIsWeb) {
      setState(() {
        _streamEpoch++;
        _connecting = true;
        _error = null;
      });
      return;
    }
    _startStream();
  }

  void _stopStream() {
    _streamEpoch++;
    _stallTimer?.cancel();
    _stallTimer = null;
    _streamSub?.cancel();
    _streamSub = null;
    _streamClient?.close();
    _streamClient = null;
    _parser.reset();
    _connecting = false;
    _fps = null;
  }

  void _resetStallTimer(int epoch) {
    _stallTimer?.cancel();
    _stallTimer = Timer(const Duration(seconds: 6), () {
      if (!mounted || epoch != _streamEpoch || !_shouldStream) return;
      _stopStream();
      setState(() {
        _error = 'Live stream stalled — tap Retry or switch to Snapshot';
      });
    });
  }

  Future<void> _startStream() async {
    final client = ref.read(clientProvider);
    final uri = client?.cameraStreamUri();
    if (uri == null) return;

    _stopStream();
    final epoch = ++_streamEpoch;

    setState(() {
      _connecting = true;
      _error = null;
    });

    final httpClient = http.Client();
    _streamClient = httpClient;
    _resetStallTimer(epoch);

    try {
      final req = http.Request('GET', uri);
      final resp =
          await httpClient.send(req).timeout(const Duration(seconds: 5));
      if (!mounted || epoch != _streamEpoch) {
        httpClient.close();
        return;
      }
      if (resp.statusCode != 200) {
        _stopStream();
        setState(() {
          _error = 'Camera stream HTTP ${resp.statusCode} — try Snapshot';
        });
        return;
      }

      _streamSub = resp.stream.listen(
        (chunk) {
          if (!mounted || epoch != _streamEpoch) return;
          final frames = _parser.addChunk(chunk);
          if (frames.isEmpty) return;

          final now = DateTime.now();
          double? nextFps = _fps;
          if (_lastFrameAt != null) {
            final dtMs = now.difference(_lastFrameAt!).inMilliseconds;
            if (dtMs > 0) {
              final inst = 1000.0 / dtMs;
              nextFps = nextFps == null ? inst : (nextFps * 0.75 + inst * 0.25);
            }
          }
          _lastFrameAt = now;
          _resetStallTimer(epoch);

          setState(() {
            _frame = frames.last;
            _connecting = false;
            _error = null;
            _fps = nextFps;
          });
        },
        onError: (_) {
          if (!mounted || epoch != _streamEpoch) return;
          _stopStream();
          setState(() {
            _error = 'Stream interrupted — tap Retry or use Snapshot mode';
          });
        },
        onDone: () {
          if (!mounted || epoch != _streamEpoch) return;
          _stopStream();
          setState(() {
            _error = 'Camera stream closed — tap Retry or use Snapshot';
          });
        },
        cancelOnError: true,
      );
    } catch (_) {
      if (!mounted || epoch != _streamEpoch) {
        httpClient.close();
        return;
      }
      _stopStream();
      setState(() {
        _error =
            'Cannot reach camera (:8080) — use TrackMate Tailscale address in Settings or try Snapshot';
      });
    }
  }

  Future<void> _fetchSnapshot() async {
    final client = ref.read(clientProvider);
    final uri = client?.cameraSnapshotUri();
    if (uri == null || _snapshotLoading) return;

    setState(() {
      _snapshotLoading = true;
      _error = null;
    });

    final snapClient = http.Client();
    try {
      final resp =
          await snapClient.get(uri).timeout(const Duration(seconds: 4));
      if (!mounted) return;
      if (resp.statusCode == 200 && resp.bodyBytes.length > 2) {
        setState(() {
          _frame = resp.bodyBytes;
          _lastFrameAt = DateTime.now();
          _snapshotLoading = false;
          _error = null;
        });
      } else {
        setState(() {
          _snapshotLoading = false;
          _error = 'Snapshot failed (HTTP ${resp.statusCode})';
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _snapshotLoading = false;
        _error =
            'Snapshot unreachable — use TrackMate Tailscale address in Settings';
      });
    } finally {
      snapClient.close();
    }
  }

  void _setMode(CameraMode next) {
    if (next == _mode) return;
    setState(() {
      _mode = next;
      _error = null;
    });
    _syncPlayback();
    if (next == CameraMode.snapshot && widget.active && _appResumed) {
      _fetchSnapshot();
    }
  }

  @override
  Widget build(BuildContext context) {
    final status =
        ref.watch(statusProvider).valueOrNull ?? TrackMateStatus.offline;
    final client = ref.watch(clientProvider);
    final webStreamUri =
        (kIsWeb && _shouldStream) ? client?.cameraStreamUri() : null;

    final badgeColor = !widget.active || !_appResumed
        ? const Color(0xFF64748B)
        : _mode == CameraMode.snapshot
            ? const Color(0xFF38BDF8)
            : _error != null
                ? const Color(0xFFF59E0B)
                : _connecting
                    ? const Color(0xFFF59E0B)
                    : const Color(0xFF34D399);

    final badgeText = !status.online
        ? 'OFFLINE'
        : !widget.active || !_appResumed
            ? 'PAUSED'
            : _mode == CameraMode.snapshot
                ? (_snapshotLoading ? 'SNAPPING...' : 'SNAPSHOT')
                : _error != null
                    ? 'STREAM PAUSED'
                    : _connecting
                        ? 'CONNECTING...'
                        : _fps != null
                            ? 'LIVE · ${_fps!.round()} fps'
                            : 'LIVE';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: GestureDetector(
            onTap: status.online
                ? () {
                    if (_mode == CameraMode.snapshot) {
                      _fetchSnapshot();
                    } else if (_error != null) {
                      _reconnectLive();
                    }
                  }
                : null,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFF0E1420),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white12),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (webStreamUri != null && _error == null)
                    WebMjpegView(
                      key: ValueKey('$_streamEpoch:$webStreamUri'),
                      url: webStreamUri.toString(),
                      onConnected: () {
                        if (!mounted || (!_connecting && _error == null)) {
                          return;
                        }
                        setState(() {
                          _connecting = false;
                          _error = null;
                        });
                      },
                      onError: () {
                        if (!mounted) return;
                        setState(() {
                          _connecting = false;
                          _error =
                              'Cannot reach camera (:8080) — check Settings or try Snapshot';
                        });
                      },
                    )
                  else if (_frame != null)
                    Image.memory(
                      _frame!,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                    )
                  else
                    Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            status.online
                                ? Icons.videocam_outlined
                                : Icons.videocam_off_outlined,
                            size: 44,
                            color: const Color(0xFF475569),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            !status.online
                                ? 'TrackMate is offline'
                                : _connecting || _snapshotLoading
                                    ? 'Connecting to Aurora 930...'
                                    : 'Tap to capture a snapshot',
                            style: const TextStyle(color: Color(0xFF94A3B8)),
                          ),
                        ],
                      ),
                    ),
                  // Top status badges
                  Positioned(
                    top: 10,
                    left: 10,
                    right: 10,
                    child: Row(
                      children: [
                        _overlayPill(
                          dotColor: badgeColor,
                          text: badgeText,
                        ),
                        const Spacer(),
                        if (status.online && status.statusText.isNotEmpty)
                          Flexible(
                            child: _overlayPill(
                              text: status.statusText,
                            ),
                          ),
                      ],
                    ),
                  ),
                  // Snapshot hint when in snapshot mode
                  if (_mode == CameraMode.snapshot &&
                      status.online &&
                      _error == null)
                    Positioned(
                      bottom: 10,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: _overlayPill(
                          text: 'Tap image to refresh snapshot',
                        ),
                      ),
                    ),
                  // Error / ColorOS fallback banner
                  if (_error != null)
                    Positioned(
                      bottom: 10,
                      left: 10,
                      right: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: const Color(0xE6131924),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0x66F59E0B)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.warning_amber_rounded,
                                size: 18, color: Color(0xFFF59E0B)),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _error!,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            if (_mode == CameraMode.live)
                              TextButton(
                                onPressed: () => _setMode(CameraMode.snapshot),
                                child: const Text('Snapshot'),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            SegmentedButton<CameraMode>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: CameraMode.live,
                  icon: Icon(Icons.play_circle_outline, size: 18),
                  label: Text('Live'),
                ),
                ButtonSegment(
                  value: CameraMode.snapshot,
                  icon: Icon(Icons.camera_alt_outlined, size: 18),
                  label: Text('Snap'),
                ),
              ],
              selected: {_mode},
              onSelectionChanged: (s) => _setMode(s.first),
            ),
            const SizedBox(width: 8),
            IconButton.outlined(
              tooltip: _mode == CameraMode.live
                  ? 'Reconnect stream'
                  : 'Refresh snapshot',
              onPressed: status.online
                  ? () {
                      if (_mode == CameraMode.live) {
                        _reconnectLive();
                      } else {
                        _fetchSnapshot();
                      }
                    }
                  : null,
              icon: const Icon(Icons.refresh),
            ),
            const Spacer(),
            if (widget.onStop != null)
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFDC2626),
                  foregroundColor: Colors.white,
                ),
                onPressed: status.online ? widget.onStop : null,
                icon: const Icon(Icons.stop_circle),
                label: const Text('STOP'),
              ),
          ],
        ),
        if (client != null) ...[
          const SizedBox(height: 6),
          Text(
            'Stream pauses automatically when tab is hidden · ${TrackMateClient.defaultCameraTopic}',
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
          ),
        ],
      ],
    );
  }

  Widget _overlayPill({Color? dotColor, required String text}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xCC090C12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dotColor != null) ...[
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: dotColor,
              ),
            ),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
