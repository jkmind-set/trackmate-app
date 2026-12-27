/// App state: connection settings + live status polling.
///
/// Poll cadence matches rasp-display: 1.5 s while online, 5 s backoff
/// while offline so a powered-off TrackMate doesn't drain the phone.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../api/trackmate_client.dart';

class ConnectionSettings {
  const ConnectionSettings({required this.baseUrl, required this.token});

  final String baseUrl;
  final String token;

  static const defaults =
      ConnectionSettings(baseUrl: 'http://trackmate:8090', token: '');
}

const _storage = FlutterSecureStorage();
const _kBaseUrl = 'trackmate_base_url';
const _kToken = 'trackmate_api_token';

class SettingsNotifier extends AsyncNotifier<ConnectionSettings> {
  @override
  Future<ConnectionSettings> build() async {
    final url = await _storage.read(key: _kBaseUrl);
    final token = await _storage.read(key: _kToken);
    return ConnectionSettings(
      baseUrl: (url == null || url.isEmpty)
          ? ConnectionSettings.defaults.baseUrl
          : normalizeBaseUrl(url),
      token: token ?? '',
    );
  }

  Future<void> save(ConnectionSettings s) async {
    final normalized = ConnectionSettings(
      baseUrl: normalizeBaseUrl(s.baseUrl),
      token: s.token.trim(),
    );
    await _storage.write(key: _kBaseUrl, value: normalized.baseUrl);
    await _storage.write(key: _kToken, value: normalized.token);
    state = AsyncData(normalized);
  }
}

final settingsProvider =
    AsyncNotifierProvider<SettingsNotifier, ConnectionSettings>(
        SettingsNotifier.new);

final clientProvider = Provider<TrackMateClient?>((ref) {
  final settings = ref.watch(settingsProvider).valueOrNull;
  if (settings == null) return null;
  final client =
      TrackMateClient(baseUrl: settings.baseUrl, token: settings.token);
  ref.onDispose(client.close);
  return client;
});

/// Bump this counter after sending a command to trigger an immediate status poll.
final statusRefreshTickProvider = StateProvider<int>((ref) => 0);

/// Number of consecutive failed status polls before flipping the UI to offline.
/// Prevents a single transient Wi-Fi/Tailscale blip from flashing "Offline".
const int kOfflineFailureThreshold = 3;

/// Live status stream. Emits [TrackMateStatus.offline] after
/// [kOfflineFailureThreshold] consecutive unreachable polls.
final statusProvider = StreamProvider<TrackMateStatus>((ref) async* {
  final client = ref.watch(clientProvider);
  ref.watch(statusRefreshTickProvider);
  if (client == null) {
    yield TrackMateStatus.offline;
    return;
  }

  var disposed = false;
  ref.onDispose(() => disposed = true);

  TrackMateStatus? lastKnown;
  var consecutiveFailures = 0;
  var online = false;

  while (!disposed) {
    final status = await client.fetchStatus();
    if (disposed) break;
    if (status != null) {
      lastKnown = status;
      consecutiveFailures = 0;
      online = true;
      yield status;
    } else {
      consecutiveFailures++;
      if (lastKnown != null && consecutiveFailures < kOfflineFailureThreshold) {
        // Ride out transient 1-2 poll blips without clearing the UI.
        online = true;
      } else {
        online = false;
        yield TrackMateStatus.offline;
      }
    }
    await Future<void>.delayed(
        Duration(milliseconds: online ? 1500 : 5000));
  }
});

final roomsProvider = FutureProvider<List<Room>>((ref) async {
  final client = ref.watch(clientProvider);
  if (client == null) return const [];
  // Re-fetch when TrackMate comes online.
  final isOnline =
      ref.watch(statusProvider.select((s) => s.valueOrNull?.online ?? false));
  if (!isOnline) return const [];
  try {
    return await client.fetchRooms();
  } catch (_) {
    return const [];
  }
});
