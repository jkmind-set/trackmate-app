/// Shows tab: light shows + public-domain buzzer tunes + safe dance toggle.
///
/// Dance defaults OFF; Tune defaults ON; guest tokens can run lights-only shows
/// while dance is disabled with an explanation on 403.
library;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/trackmate_client.dart';
import '../state/status_provider.dart';

class ShowPreset {
  const ShowPreset({
    required this.name,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accent,
    this.supportsDance = false,
  });

  final String name;
  final String title;
  final String subtitle;
  final IconData icon;
  final Color accent;
  final bool supportsDance;
}

const List<ShowPreset> kShowPresets = [
  ShowPreset(
    name: 'christmas',
    title: 'Christmas',
    subtitle: 'Jingle Bells',
    icon: Icons.park,
    accent: Color(0xFFEF4444),
    supportsDance: true,
  ),
  ShowPreset(
    name: 'birthday',
    title: 'Birthday',
    subtitle: 'Happy Birthday',
    icon: Icons.cake,
    accent: Color(0xFFF59E0B),
    supportsDance: true,
  ),
  ShowPreset(
    name: 'police',
    title: 'Police',
    subtitle: 'Red / Blue strobe',
    icon: Icons.local_police,
    accent: Color(0xFF3B82F6),
  ),
  ShowPreset(
    name: 'radar',
    title: 'Radar',
    subtitle: 'LiDAR force-field',
    icon: Icons.radar,
    accent: Color(0xFF10B981),
  ),
  ShowPreset(
    name: 'fireworks',
    title: 'Fireworks',
    subtitle: 'Neon bursts',
    icon: Icons.flare,
    accent: Color(0xFFA855F7),
    supportsDance: true,
  ),
  ShowPreset(
    name: 'redlight',
    title: 'Red Light',
    subtitle: 'Freeze game',
    icon: Icons.traffic,
    accent: Color(0xFF22C55E),
  ),
  ShowPreset(
    name: 'rainbow',
    title: 'Rainbow',
    subtitle: 'Twinkle Twinkle',
    icon: Icons.looks,
    accent: Color(0xFF06B6D4),
    supportsDance: true,
  ),
  ShowPreset(
    name: 'disco',
    title: 'Disco',
    subtitle: 'Ode to Joy',
    icon: Icons.nightlife,
    accent: Color(0xFFEC4899),
    supportsDance: true,
  ),
  ShowPreset(
    name: 'breathing',
    title: 'Breathing',
    subtitle: 'Calm glow',
    icon: Icons.air,
    accent: Color(0xFF38BDF8),
  ),
  ShowPreset(
    name: 'morse',
    title: 'Morse',
    subtitle: 'SOS blinker',
    icon: Icons.bolt,
    accent: Color(0xFFFBBF24),
  ),
];

class ShowsView extends ConsumerStatefulWidget {
  const ShowsView({
    super.key,
    required this.online,
    required this.activeShowName,
    this.onOpenSettings,
  });

  final bool online;
  final String? activeShowName;
  final VoidCallback? onOpenSettings;

  @override
  ConsumerState<ShowsView> createState() => _ShowsViewState();
}

class _ShowsViewState extends ConsumerState<ShowsView> {
  bool _dance = false; // Default OFF for safety
  bool _tune = true; // Default ON for paired public-domain tunes
  bool _guestDanceDisabled = false;
  bool _busy = false;

  Future<void> _confirmUnpluggedAndRetry(ShowPreset preset) async {
    final client = ref.read(clientProvider);
    if (client == null) return;
    try {
      await client.confirmUnplugged();
      if (!mounted) return;
      await _startShow(preset, unpluggedConfirmed: true);
    } on TrackMateApiException catch (e) {
      if (!mounted) return;
      _showSnack(e.message, needsSettings: e.needsSettings);
    } catch (e) {
      if (!mounted) return;
      _showSnack('$e');
    }
  }

  Future<void> _startShow(ShowPreset preset,
      {bool unpluggedConfirmed = false}) async {
    final client = ref.read(clientProvider);
    if (client == null || _busy) return;
    setState(() => _busy = true);
    try {
      final useDance = _dance && !_guestDanceDisabled && preset.supportsDance;
      final msg = await client.startShow(
        name: preset.name,
        dance: useDance,
        tune: _tune,
        quietOverride: _tune,
        unpluggedConfirmed: unpluggedConfirmed,
      );
      ref.read(statusRefreshTickProvider.notifier).state++;
      if (!mounted) return;
      if (msg.isNotEmpty && msg != 'OK') {
        _showSnack(msg);
      }
    } on TrackMateApiException catch (e) {
      if (!mounted) return;
      if (e.isForbidden && _dance) {
        setState(() {
          _guestDanceDisabled = true;
          _dance = false;
        });
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            duration: Duration(seconds: e.canConfirmUnplugged ? 7 : 4),
            content: Text(e.message),
            action: e.canConfirmUnplugged
                ? SnackBarAction(
                    label: 'I unplugged it',
                    onPressed: () => _confirmUnpluggedAndRetry(preset),
                  )
                : e.needsSettings && widget.onOpenSettings != null
                    ? SnackBarAction(
                        label: 'Settings',
                        onPressed: widget.onOpenSettings!,
                      )
                    : null,
          ),
        );
    } catch (e) {
      if (!mounted) return;
      _showSnack('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stopShow() async {
    final client = ref.read(clientProvider);
    if (client == null) return;
    try {
      final msg = await client.stopShow();
      ref.read(statusRefreshTickProvider.notifier).state++;
      if (!mounted) return;
      _showSnack(msg.isNotEmpty ? msg : 'Show stopped');
    } on TrackMateApiException catch (e) {
      if (!mounted) return;
      _showSnack(e.message, needsSettings: e.needsSettings);
    } catch (e) {
      if (!mounted) return;
      _showSnack('$e');
    }
  }

  void _showSnack(String text, {bool needsSettings = false}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          action: needsSettings && widget.onOpenSettings != null
              ? SnackBarAction(
                  label: 'Settings',
                  onPressed: widget.onOpenSettings!,
                )
              : null,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.online && !_busy;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        // Dance & Tune toggles
        Material(
          color: const Color(0xFF131924),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Colors.white12),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Dance',
                        style: TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w700)),
                    subtitle: Text(
                      _guestDanceDisabled ? 'Master only' : 'Off by default',
                      style: const TextStyle(
                          fontSize: 11, color: Color(0xFF94A3B8)),
                    ),
                    value: _dance,
                    onChanged: _guestDanceDisabled
                        ? null
                        : (v) => setState(() => _dance = v),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Tune',
                        style: TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w700)),
                    subtitle: const Text(
                      'Public-domain',
                      style: TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
                    ),
                    value: _tune,
                    onChanged: (v) => setState(() => _tune = v),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_guestDanceDisabled) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0x28F59E0B),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0x66F59E0B)),
            ),
            child: const Text(
              'Guest mode: lights-only shows are allowed. Dance requires a master token in Settings.',
              style: TextStyle(fontSize: 12, color: Color(0xFFFDE68A)),
            ),
          ),
        ],
        const SizedBox(height: 12),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 2.05,
          children: [
            for (final preset in kShowPresets)
              _showTile(
                preset: preset,
                enabled: enabled,
                isRunning: widget.activeShowName == preset.name,
              ),
          ],
        ),
        const SizedBox(height: 16),
        SizedBox(
          height: 52,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
              foregroundColor: Colors.white,
            ),
            onPressed: widget.online ? _stopShow : null,
            icon: const Icon(Icons.stop_circle),
            label: const Text(
              'STOP SHOW',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    );
  }

  Widget _showTile({
    required ShowPreset preset,
    required bool enabled,
    required bool isRunning,
  }) {
    final bg = isRunning
        ? preset.accent.withValues(alpha: 0.24)
        : const Color(0xFF131924);
    final border = isRunning ? preset.accent : Colors.white12;

    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: border, width: isRunning ? 1.5 : 1.0),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: enabled ? () => _startShow(preset) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(
                preset.icon,
                color: enabled ? preset.accent : Colors.white30,
                size: 26,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      preset.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: enabled ? Colors.white : Colors.white38,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isRunning ? 'Running...' : preset.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: isRunning
                            ? preset.accent
                            : const Color(0xFF94A3B8),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
