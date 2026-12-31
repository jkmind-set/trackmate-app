/// Home screen: robot face, status line, battery pill, room deck, E-STOP.
/// Mirrors rasp-display's companion mode; map lives in a second tab.
library;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/trackmate_client.dart';
import '../state/health_provider.dart';
import '../state/status_provider.dart';
import '../widgets/camera_view.dart';
import '../widgets/drive_view.dart';
import '../widgets/face.dart';
import '../widgets/mini_map.dart';
import '../widgets/shows_view.dart';
import 'health_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with WidgetsBindingObserver {
  int _tab = 0;
  bool _settingsOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Camera and drive lifecycle stay solely inside CameraView and DriveView.
    if (state == AppLifecycleState.resumed) {
      handleAppResumedReconnect(ref);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _openSettings() async {
    setState(() => _settingsOpen = true);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
    );
    if (mounted) {
      setState(() => _settingsOpen = false);
    }
  }

  Future<void> _openHealth() async {
    setState(() => _settingsOpen = true);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => HealthScreen(onOpenSettings: _openSettings),
      ),
    );
    if (mounted) {
      setState(() => _settingsOpen = false);
    }
  }

  Future<void> _confirmUnpluggedAndRetry(
      Future<String> Function(TrackMateClient) action) async {
    final client = ref.read(clientProvider);
    if (client == null) return;
    try {
      await client.confirmUnplugged();
      if (!mounted) return;
      await _guard(action);
    } on TrackMateApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(e.message),
            action: e.needsSettings
                ? SnackBarAction(label: 'Settings', onPressed: _openSettings)
                : null,
          ),
        );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _guard(Future<String> Function(TrackMateClient) action) async {
    final client = ref.read(clientProvider);
    if (client == null) return;
    try {
      final msg = await action(client);
      // Trigger immediate status poll so face/status updates right away.
      ref.read(statusRefreshTickProvider.notifier).state++;
      if (!mounted) return;
      if (msg.isNotEmpty && msg != 'OK') {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(msg)));
      }
    } on TrackMateApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            duration: Duration(seconds: e.canConfirmUnplugged ? 7 : 4),
            content: Text(e.message),
            action: e.canConfirmUnplugged
                ? SnackBarAction(
                    label: 'I unplugged it',
                    onPressed: () => _confirmUnpluggedAndRetry(action),
                  )
                : e.needsSettings
                    ? SnackBarAction(
                        label: 'Settings', onPressed: _openSettings)
                    : null,
          ),
        );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final status =
        ref.watch(statusProvider).valueOrNull ?? TrackMateStatus.offline;
    final roomsAsync = ref.watch(roomsProvider);
    final rooms = roomsAsync.valueOrNull ?? const <Room>[];
    final healthOverall =
        ref.watch(healthProvider.select((h) => h.report?.overall));

    return Scaffold(
      backgroundColor: const Color(0xFF090C12),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: !status.online
                    ? const Color(0xFF475569)
                    : status.lowBattery && !status.charging
                        ? const Color(0xFFF59E0B)
                        : const Color(0xFF34D399),
              ),
            ),
            const SizedBox(width: 8),
            const Text('TrackMate'),
          ],
        ),
        actions: [
          Center(child: _batteryPill(status)),
          IconButton(
            key: const Key('health_appbar_button'),
            tooltip: 'System Health',
            icon: Stack(
              clipBehavior: Clip.none,
              children: [
                const Icon(Icons.monitor_heart_outlined),
                if (healthOverall != null)
                  Positioned(
                    right: -1,
                    top: -1,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: healthOverall == 'fail'
                            ? const Color(0xFFEF4444)
                            : healthOverall == 'warn'
                                ? const Color(0xFFF59E0B)
                                : const Color(0xFF34D399),
                      ),
                    ),
                  ),
              ],
            ),
            onPressed: _openHealth,
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Settings',
            onPressed: _openSettings,
          ),
        ],
      ),
      body: Column(
        children: [
          if (status.online && status.activeShowName != null)
            _runningShowBanner(status),
          Expanded(
            child: _tab == 0
                ? _faceTab(status, rooms, roomsLoading: roomsAsync.isLoading)
                : _tab == 1
                    ? Padding(
                        padding: const EdgeInsets.all(12),
                        child: MiniMap(
                          onFindMe: status.online
                              ? () => _guard((c) => c.localize())
                              : null,
                          onStop: status.online
                              ? () => _guard((c) => c.stop())
                              : null,
                        ),
                      )
                    : _tab == 2
                        ? Padding(
                            padding: const EdgeInsets.all(12),
                            child: CameraView(
                              active:
                                  _tab == 2 && !_settingsOpen && status.online,
                              onStop: status.online
                                  ? () => _guard((c) => c.stop())
                                  : null,
                            ),
                          )
                        : _tab == 3
                            ? Padding(
                                padding: const EdgeInsets.all(12),
                                child: DriveView(
                                  active: _tab == 3 &&
                                      !_settingsOpen &&
                                      status.online,
                                  onStop: status.online
                                      ? () => _guard((c) => c.stop())
                                      : null,
                                  onOpenSettings: _openSettings,
                                ),
                              )
                            : ShowsView(
                                online: status.online,
                                activeShowName: status.activeShowName,
                                onOpenSettings: _openSettings,
                              ),
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.face), label: 'Face'),
          NavigationDestination(icon: Icon(Icons.map), label: 'Map'),
          NavigationDestination(icon: Icon(Icons.videocam), label: 'Camera'),
          NavigationDestination(
              icon: Icon(Icons.sports_esports), label: 'Drive'),
          NavigationDestination(icon: Icon(Icons.auto_awesome), label: 'Shows'),
        ],
      ),
    );
  }

  Widget _runningShowBanner(TrackMateStatus status) {
    final label = status.activeShowTitle ?? status.activeShowName ?? 'Show';
    final mode = status.activeShowDance
        ? (status.activeShowTune && status.activeShowQuietOverride
            ? 'Dance + Tune · quiet override'
            : 'Dance')
        : (status.activeShowTune
            ? (status.activeShowQuietOverride
                ? 'Lights + Tune · quiet override'
                : 'Lights + Tune')
            : 'Lights only');
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      color: const Color(0x2E38BDF8),
      child: Row(
        children: [
          const Icon(Icons.auto_awesome, color: Color(0xFF38BDF8), size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Running: $label ($mode)',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ),
          TextButton.icon(
            onPressed: () => _guard((c) => c.stopShow()),
            icon: const Icon(Icons.stop_circle,
                color: Color(0xFFF87171), size: 18),
            label: const Text(
              'Stop',
              style: TextStyle(
                color: Color(0xFFF87171),
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _batteryPill(TrackMateStatus s) {
    final String label;
    final Color fg;
    final Color bg;
    final Color border;

    if (!s.online) {
      label = 'Offline';
      fg = const Color(0xFF94A3B8);
      bg = const Color(0xFF131924);
      border = Colors.white12;
    } else if (s.batteryStale || s.batteryPct == null) {
      label = 'Battery ?';
      fg = const Color(0xFFF59E0B);
      bg = const Color(0x28F59E0B);
      border = const Color(0x66F59E0B);
    } else if (s.charging) {
      final pct = s.batteryPct!;
      label = pct >= 98 ? '⚡ Full' : '⚡ $pct%';
      fg = const Color(0xFF34D399);
      bg = const Color(0x2634D399);
      border = const Color(0x5534D399);
    } else if (s.lowBattery) {
      label = '${s.batteryPct}%';
      fg = const Color(0xFFF59E0B);
      bg = const Color(0x28F59E0B);
      border = const Color(0x66F59E0B);
    } else {
      final vStr = s.batteryV != null ? ' · ${s.batteryV!.toStringAsFixed(1)}V' : '';
      label = '${s.batteryPct}%$vStr';
      fg = const Color(0xFF34D399);
      bg = const Color(0x2434D399);
      border = const Color(0x4D34D399);
    }

    return Container(
      margin: const EdgeInsets.only(right: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: fg,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _faceTab(
    TrackMateStatus status,
    List<Room> rooms, {
    bool roomsLoading = false,
  }) {
    final isNavigating = status.navState == 'navigating';

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        RobotFace(mood: status.mood, angularZ: status.angularZ),
        const SizedBox(height: 8),
        Text(
          status.statusText,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
        ),
        if (status.online && status.poseKnown && status.roomLabel != null) ...[
          const SizedBox(height: 4),
          Text(
            status.charging
                ? 'Docked in ${status.roomLabel}'
                : 'Nearest room: ${status.roomLabel}',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
          ),
        ],
        const SizedBox(height: 20),
        // 3x2 room deck, matching rasp-display.
        if (rooms.isNotEmpty)
          GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.25,
            children: [
              for (final room in rooms)
                _roomTile(
                  room: room,
                  online: status.online,
                  isCurrent: status.online &&
                      !status.moving &&
                      status.poseKnown &&
                      status.roomId == room.id,
                  isTarget: status.online &&
                      isNavigating &&
                      status.targetRoom == room.id,
                  distanceRemaining: status.distanceRemaining,
                ),
            ],
          )
        else if (!status.online)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Text(
              'Connect to TrackMate Wi-Fi to load rooms',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFF94A3B8)),
            ),
          )
        else if (roomsLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Text(
              'Loading rooms...',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFF94A3B8)),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              children: [
                const Text(
                  'Could not load rooms',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFF94A3B8)),
                ),
                TextButton(
                  key: const Key('rooms_retry_button'),
                  onPressed: () =>
                      ref.read(roomsRefreshTickProvider.notifier).state++,
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: status.online
                    ? () => _guard((c) => c.localize())
                    : null,
                icon: const Icon(Icons.my_location),
                label: const Text('Find Me'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFDC2626),
                  foregroundColor: Colors.white,
                ),
                onPressed:
                    status.online ? () => _guard((c) => c.stop()) : null,
                icon: const Icon(Icons.stop_circle),
                label: const Text('STOP'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _confirmSetRoom(Room room) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Set location to ${room.name}?'),
        content: Text(
          'Tell TrackMate it is currently parked in ${room.name} (seeds AMCL pose).',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Set Here'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _guard((c) => c.setPoseRoom(room.id));
    }
  }

  Widget _roomTile({
    required Room room,
    required bool online,
    required bool isCurrent,
    required bool isTarget,
    required double? distanceRemaining,
  }) {
    final bg = isTarget
        ? const Color(0x2EF59E0B)
        : isCurrent
            ? const Color(0x2438BDF8)
            : const Color(0xFF131924);
    final border = isTarget
        ? const Color(0x99F59E0B)
        : isCurrent
            ? const Color(0x8C38BDF8)
            : Colors.white12;
    final sub = isTarget
        ? (distanceRemaining != null
            ? '${distanceRemaining.toStringAsFixed(1)} m'
            : 'Going...')
        : isCurrent
            ? 'Here'
            : '';

    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: online ? () => _guard((c) => c.goToRoom(room.id)) : null,
        onLongPress: online ? () => _confirmSetRoom(room) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                room.name,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: online ? Colors.white : Colors.white38,
                ),
              ),
              if (sub.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  sub,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: isTarget
                        ? const Color(0xFFFBBF24)
                        : const Color(0xFF38BDF8),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
