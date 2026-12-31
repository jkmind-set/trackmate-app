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

/// Computes the next status poll delay using short foreground exponential backoff
/// on failures (500 ms -> 1 s -> 2 s -> 4 s -> 5 s cap) and 1.5 s while healthy.
Duration computePollDelay({
  required int consecutiveFailures,
  Duration onlineInterval = const Duration(milliseconds: 1500),
  Duration initialBackoff = const Duration(milliseconds: 500),
  Duration maxBackoff = const Duration(milliseconds: 5000),
}) {
  if (consecutiveFailures <= 0) {
    return onlineInterval;
  }
  final shift = consecutiveFailures - 1 > 6 ? 6 : consecutiveFailures - 1;
  final ms = initialBackoff.inMilliseconds * (1 << shift);
  final cappedMs = ms > maxBackoff.inMilliseconds ? maxBackoff.inMilliseconds : ms;
  return Duration(milliseconds: cappedMs);
}

/// Controller allowing command refreshes and app lifecycle resume events to
/// reset failure backoff, cancel any active sleep timer, and trigger an
/// immediate status poll without tearing down the stream provider.
class StatusPollControl {
  int consecutiveFailures = 0;
  Completer<void>? _sleepCompleter;
  bool _resetOnWake = false;
  bool _disposed = false;

  void triggerImmediatePoll({bool resetFailures = false}) {
    if (_disposed) return;
    if (resetFailures) {
      consecutiveFailures = 0;
      _resetOnWake = true;
    }
    final pending = _sleepCompleter;
    if (pending != null && !pending.isCompleted) {
      pending.complete();
    }
  }

  bool consumeResetFlag() {
    final val = _resetOnWake;
    _resetOnWake = false;
    return val;
  }

  Future<void> waitCancellable(Duration delay) async {
    if (_disposed) return;
    final completer = Completer<void>();
    _sleepCompleter = completer;
    final timer = Timer(delay, () {
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    try {
      await completer.future;
    } finally {
      timer.cancel();
      if (identical(_sleepCompleter, completer)) {
        _sleepCompleter = null;
      }
    }
  }

  void dispose() {
    _disposed = true;
    final pending = _sleepCompleter;
    if (pending != null && !pending.isCompleted) {
      pending.complete();
    }
    _sleepCompleter = null;
  }
}

final statusPollControlProvider = Provider<StatusPollControl>((ref) {
  final control = StatusPollControl();
  ref.onDispose(control.dispose);
  return control;
});

/// Resets the HTTP client, clears offline failure/backoff state, and wakes the
/// status poller immediately when the app returns to the foreground.
void handleAppResumedReconnect(WidgetRef ref) {
  ref.read(clientProvider)?.resetHttpClient();
  ref.read(statusPollControlProvider).triggerImmediatePoll(resetFailures: true);
}

/// Live status stream. Emits [TrackMateStatus.offline] after
/// [kOfflineFailureThreshold] consecutive unreachable polls.
final statusProvider = StreamProvider<TrackMateStatus>((ref) async* {
  final client = ref.watch(clientProvider);
  final control = ref.watch(statusPollControlProvider);
  ref.listen<int>(statusRefreshTickProvider, (prev, next) {
    control.triggerImmediatePoll();
  });
  if (client == null) {
    yield TrackMateStatus.offline;
    return;
  }

  var disposed = false;
  ref.onDispose(() {
    disposed = true;
    control.triggerImmediatePoll();
  });

  var wasOnline = false;
  var resumeGracePending = false;
  control.consecutiveFailures = 0;

  while (!disposed) {
    // Capture any reset queued before this poll starts so a single post-resume
    // Wi-Fi/Tailscale wake-up failure gets one quick grace retry before backoff.
    if (control.consumeResetFlag()) {
      resumeGracePending = true;
    }
    final status = await client.fetchStatus();
    if (disposed) break;
    if (status == null && control.consumeResetFlag()) {
      // An in-flight pre-resume request failed as the client was reset; retry
      // immediately on the fresh HTTP client without counting a failure.
      resumeGracePending = true;
      continue;
    }
    if (status != null) {
      resumeGracePending = false;
      control.consecutiveFailures = 0;
      wasOnline = true;
      yield status;
    } else if (resumeGracePending) {
      resumeGracePending = false;
      await control.waitCancellable(const Duration(milliseconds: 250));
      continue;
    } else {
      control.consecutiveFailures++;
      if (wasOnline && control.consecutiveFailures < kOfflineFailureThreshold) {
        // Ride out transient 1-2 poll blips without flashing "Offline".
      } else {
        wasOnline = false;
        yield TrackMateStatus.offline;
      }
    }
    if (disposed) break;
    await control.waitCancellable(
      computePollDelay(consecutiveFailures: control.consecutiveFailures),
    );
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
