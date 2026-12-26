/// Connection settings: bridge address + API token.
/// Token is stored in flutter_secure_storage (Android Keystore-backed)
/// and never displayed back in plain text or logged after saving.
library;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/trackmate_client.dart';
import '../state/status_provider.dart';

const _kAppVersion =
    String.fromEnvironment('APP_VERSION', defaultValue: '0.2.0+2');
const _kGitSha = String.fromEnvironment('GIT_SHA', defaultValue: 'local');

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _urlCtrl = TextEditingController();
  final _tokenCtrl = TextEditingController();
  bool _loaded = false;
  bool _testing = false;
  String? _testResult;

  @override
  void dispose() {
    _urlCtrl.dispose();
    _tokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _testConnection() async {
    final url = normalizeBaseUrl(_urlCtrl.text);
    if (url.isEmpty) {
      setState(() => _testResult = 'Enter a bridge address first');
      return;
    }
    setState(() {
      _testing = true;
      _testResult = null;
    });
    final probe = TrackMateClient(baseUrl: url);
    try {
      final st = await probe.fetchStatus();
      if (!mounted) return;
      setState(() {
        if (st != null && st.online) {
          final batt = st.batteryStale || st.batteryPct == null
              ? 'Battery ?'
              : '${st.charging ? '⚡ ' : ''}${st.batteryPct}%';
          _testResult = 'Connected — ${st.statusText} ($batt)';
        } else {
          _testResult = 'Unreachable at $url (check Wi-Fi & port 8090)';
        }
      });
    } finally {
      probe.close();
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider).valueOrNull;
    if (settings != null && !_loaded) {
      _urlCtrl.text = settings.baseUrl;
      // Don't echo the saved token back; blank means "keep existing"
      // unless the user types a new one. Clear-all is explicit below.
      _loaded = true;
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _urlCtrl,
            decoration: const InputDecoration(
              labelText: 'TrackMate address',
              hintText: 'http://trackmate:8090',
              helperText:
                  'Use TrackMate Tailscale address (e.g. http://trackmate:8090) for :8080 camera + :8090 control',
            ),
            keyboardType: TextInputType.url,
            autocorrect: false,
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _tokenCtrl,
            decoration: InputDecoration(
              labelText: 'API token',
              hintText: (settings?.token.isNotEmpty ?? false)
                  ? '•••••••• (saved — type to replace)'
                  : 'Paste master token from ~/.trackmate_api_token',
              helperText:
                  'Required for Go / STOP / Find Me (bridge fails closed with 403 without a valid master token)',
            ),
            obscureText: true,
            autocorrect: false,
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _testing ? null : _testConnection,
            icon: _testing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.wifi_tethering),
            label: Text(_testing ? 'Testing...' : 'Test Connection'),
          ),
          if (_testResult != null) ...[
            const SizedBox(height: 8),
            Text(
              _testResult!,
              style: TextStyle(
                fontSize: 12,
                color: _testResult!.startsWith('Connected')
                    ? const Color(0xFF34D399)
                    : const Color(0xFFF59E0B),
              ),
            ),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: () async {
              final url = normalizeBaseUrl(_urlCtrl.text);
              if (url.isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                      content: Text(
                          'Enter a valid TrackMate address (e.g. http://trackmate:8090)')),
                );
                return;
              }
              final typed = _tokenCtrl.text.trim();
              await ref.read(settingsProvider.notifier).save(
                    ConnectionSettings(
                      baseUrl: url,
                      token: typed.isNotEmpty ? typed : (settings?.token ?? ''),
                    ),
                  );
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Saved')),
              );
              Navigator.of(context).pop();
            },
            child: const Text('Save'),
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () async {
              _tokenCtrl.clear();
              await ref.read(settingsProvider.notifier).save(
                    ConnectionSettings(
                      baseUrl: normalizeBaseUrl(_urlCtrl.text),
                      token: '',
                    ),
                  );
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Token cleared')),
              );
            },
            child: const Text('Clear saved token'),
          ),
          const SizedBox(height: 24),
          const Text(
            'TrackMate v$_kAppVersion ($_kGitSha)',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
          ),
        ],
      ),
    );
  }
}
