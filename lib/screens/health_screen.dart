/// Dedicated read-only System Health screen for TrackMate (Pi 5) + Jetson.
///
/// Surfaces pinned anomalies, FastDDS Ethernet-only & anti-flood metrics,
/// latency timings, sensors, thermals, power, and Wi-Fi link status.
library;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/trackmate_client.dart';
import '../state/health_provider.dart';

class HealthScreen extends ConsumerStatefulWidget {
  const HealthScreen({super.key, this.onOpenSettings});

  final VoidCallback? onOpenSettings;

  @override
  ConsumerState<HealthScreen> createState() => _HealthScreenState();
}

class _HealthScreenState extends ConsumerState<HealthScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final state = ref.read(healthProvider);
      if (!state.loading && state.report == null && !state.guestOrForbidden) {
        ref.read(healthProvider.notifier).refresh();
      }
    });
  }

  Color _statusColor(String status) => switch (status) {
        'fail' => const Color(0xFFEF4444),
        'warn' => const Color(0xFFF59E0B),
        _ => const Color(0xFF34D399),
      };

  IconData _statusIcon(String status) => switch (status) {
        'fail' => Icons.error_outline,
        'warn' => Icons.warning_amber_rounded,
        _ => Icons.check_circle_outline,
      };

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(healthProvider);
    final report = state.report;

    return Scaffold(
      backgroundColor: const Color(0xFF090C12),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('System Health'),
        actions: [
          IconButton(
            key: const Key('health_refresh_button'),
            tooltip: 'Refresh health',
            icon: state.loading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
            onPressed: state.loading || state.probing
                ? null
                : () => ref.read(healthProvider.notifier).refresh(),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          onRefresh: () => ref.read(healthProvider.notifier).refresh(),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
            children: [
            if (state.guestOrForbidden)
              _authBanner(state.error ?? 'Master API token required')
            else if (report == null && state.loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 64),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 12),
                      Text(
                        'Checking Pi 5 & Jetson...',
                        style: TextStyle(color: Color(0xFF94A3B8)),
                      ),
                    ],
                  ),
                ),
              )
            else if (report == null)
              _errorBanner(state.error ?? 'Health report unavailable')
            else ...[
              if (state.error != null) ...[
                _errorBanner(state.error!),
                const SizedBox(height: 10),
              ],
              _verdictCard(report, state.probing),
              const SizedBox(height: 12),
              if (report.anomalies.isNotEmpty) ...[
                _anomaliesCard(report.anomalies),
                const SizedBox(height: 12),
              ],
              _latencyStrip(report),
              const SizedBox(height: 12),
              _floodProbeCard(report.lastProbe, state.probing),
              const SizedBox(height: 12),
              _hostChecksCard(
                title: 'TrackMate (Pi 5)',
                icon: Icons.smart_toy_outlined,
                online: report.pi5.online,
                checks: report.pi5.checks,
              ),
              const SizedBox(height: 12),
              _hostChecksCard(
                title: 'Jetson Orin Nano',
                icon: Icons.memory,
                online: report.jetson.online,
                checks: report.jetson.checks,
                offlineMessage:
                    'Powered off or health daemon (:8091) not reachable over Ethernet',
              ),
            ],
          ],
        ),
        ),
      ),
    );
  }

  Widget _authBanner(String message) {
    return Material(
      color: const Color(0xFF131924),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0x66F59E0B)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.lock_outline, color: Color(0xFFF59E0B)),
                SizedBox(width: 8),
                Text(
                  'Master Token Required',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              message,
              style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 13),
            ),
            if (widget.onOpenSettings != null) ...[
              const SizedBox(height: 12),
              FilledButton(
                onPressed: widget.onOpenSettings,
                child: const Text('Open Settings'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _errorBanner(String message) {
    return Material(
      color: const Color(0x28EF4444),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Color(0x66EF4444)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            const Icon(Icons.error_outline, color: Color(0xFFF87171)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _verdictCard(FullHealthReport report, bool probing) {
    final color = _statusColor(report.overall);
    final headline = switch (report.overall) {
      'fail' =>
        '${report.failCount} Anomaly${report.failCount == 1 ? '' : 'ies'} Detected',
      'warn' =>
        '${report.warnCount} Warning${report.warnCount == 1 ? '' : 's'}',
      _ => 'All Systems Healthy',
    };

    return Material(
      color: color.withAlpha(32),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: color.withAlpha(120)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(_statusIcon(report.overall), color: color, size: 32),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    headline,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${report.okCount} OK · ${report.warnCount} WARN · ${report.failCount} FAIL',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFFCBD5E1),
                    ),
                  ),
                ],
              ),
            ),
            FilledButton.tonalIcon(
              key: const Key('health_flood_probe_button'),
              onPressed: probing
                  ? null
                  : () => ref.read(healthProvider.notifier).runFloodProbe(),
              icon: probing
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.speed, size: 18),
              label: Text(probing ? 'Testing...' : '2s Flood Test'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _anomaliesCard(List<HealthCheckItem> anomalies) {
    return Material(
      key: const Key('health_anomalies_card'),
      color: const Color(0xFF131924),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0x66EF4444)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Anomalies',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: Color(0xFFFCA5A5),
              ),
            ),
            const SizedBox(height: 8),
            for (final item in anomalies) ...[
              _checkRow(item, showHostPill: true),
              const SizedBox(height: 6),
            ],
          ],
        ),
      ),
    );
  }

  Widget _latencyStrip(FullHealthReport report) {
    String fmt(double? ms) => ms == null ? '--' : '${ms.round()} ms';
    return Row(
      children: [
        Expanded(child: _metricTile('App → Pi', fmt(report.appApiRttMs))),
        const SizedBox(width: 8),
        Expanded(
            child: _metricTile('Camera :8080', fmt(report.cameraSnapshotMs))),
        const SizedBox(width: 8),
        Expanded(
            child: _metricTile('Pi ↔ Jetson', fmt(report.jetsonEthRttMs))),
      ],
    );
  }

  Widget _metricTile(String label, String value) {
    return Material(
      color: const Color(0xFF131924),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Colors.white10),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        child: Column(
          children: [
            Text(
              label,
              style: const TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
            ),
            const SizedBox(height: 4),
            Text(
              value,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _floodProbeCard(FloodProbeResult? probe, bool probing) {
    final borderColor = probe == null
        ? Colors.white10
        : _statusColor(probe.status).withAlpha(110);
    return Material(
      color: const Color(0xFF131924),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: borderColor),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.network_check,
                    size: 18, color: Color(0xFF38BDF8)),
                const SizedBox(width: 8),
                const Text(
                  'FastDDS Anti-Flood Probe',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                if (probe != null)
                  _statusChip(probe.status),
              ],
            ),
            const SizedBox(height: 8),
            if (probing)
              const Text(
                'Streaming 2s camera feed to check wlan0 & tailscale0 leaks...',
                style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
              )
            else if (probe == null)
              const Text(
                'Tap "2s Flood Test" above to verify live camera traffic stays strictly on Ethernet.',
                style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
              )
            else ...[
              Text(
                'Pi 5 RX (${probe.durationSec.toStringAsFixed(1)}s): '
                'eth0 +${probe.pi5EthRxKb.round()} KB · '
                'wlan0 +${probe.pi5WlanRxKb.round()} KB · '
                'tailscale0 +${probe.pi5TailscaleRxKb.round()} KB',
                style: const TextStyle(fontSize: 12, color: Color(0xFFE2E8F0)),
              ),
              const SizedBox(height: 4),
              Text(
                'UDP drops: +${probe.pi5UdpRcvbufErrors} · IP reasm fails: +${probe.pi5IpReasmFails}',
                style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
              ),
              if (probe.jetsonOnline) ...[
                const SizedBox(height: 4),
                Text(
                  'Jetson TX: '
                  'eth +${probe.jetsonEthTxKb.round()} KB · '
                  'wifi +${probe.jetsonWifiTxKb.round()} KB · '
                  'tailscale0 +${probe.jetsonTailscaleTxKb.round()} KB',
                  style:
                      const TextStyle(fontSize: 12, color: Color(0xFFE2E8F0)),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _hostChecksCard({
    required String title,
    required IconData icon,
    required bool online,
    required List<HealthCheckItem> checks,
    String offlineMessage = 'Offline',
  }) {
    return Material(
      color: const Color(0xFF131924),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Colors.white10),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: const Color(0xFF38BDF8)),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                Text(
                  online ? 'ONLINE' : 'OFFLINE',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: online
                        ? const Color(0xFF34D399)
                        : const Color(0xFF94A3B8),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (!online)
              Text(
                offlineMessage,
                style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
              )
            else
              for (final item in checks) ...[
                _checkRow(item),
                const SizedBox(height: 6),
              ],
          ],
        ),
      ),
    );
  }

  Widget _checkRow(HealthCheckItem item, {bool showHostPill = false}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(
            _statusIcon(item.status),
            size: 16,
            color: _statusColor(item.status),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (showHostPill) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: Colors.white10,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        item.host == 'jetson' ? 'JETSON' : 'PI 5',
                        style: const TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFCBD5E1),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Text(
                      item.label,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  Text(
                    item.value,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFFE2E8F0),
                    ),
                  ),
                ],
              ),
              if (item.detail.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Text(
                    item.detail,
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFF94A3B8),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _statusChip(String status) {
    final c = _statusColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: c.withAlpha(40),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: c.withAlpha(120)),
      ),
      child: Text(
        status.toUpperCase(),
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: c,
        ),
      ),
    );
  }
}
