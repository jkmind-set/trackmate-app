/// Riverpod state for on-demand TrackMate (Pi 5) + Jetson system health checks.
///
/// Intentionally does NOT watch [statusProvider] so opening the app never
/// polls `/api/health/full` in the background.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/trackmate_client.dart';
import 'status_provider.dart';

const Object _sentinel = Object();

class HealthState {
  const HealthState({
    this.report,
    this.loading = false,
    this.probing = false,
    this.guestOrForbidden = false,
    this.error,
    this.lastUpdated,
  });

  final FullHealthReport? report;
  final bool loading;
  final bool probing;
  final bool guestOrForbidden;
  final String? error;
  final DateTime? lastUpdated;

  HealthState copyWith({
    Object? report = _sentinel,
    bool? loading,
    bool? probing,
    bool? guestOrForbidden,
    Object? error = _sentinel,
    Object? lastUpdated = _sentinel,
  }) =>
      HealthState(
        report: identical(report, _sentinel)
            ? this.report
            : report as FullHealthReport?,
        loading: loading ?? this.loading,
        probing: probing ?? this.probing,
        guestOrForbidden: guestOrForbidden ?? this.guestOrForbidden,
        error: identical(error, _sentinel) ? this.error : error as String?,
        lastUpdated: identical(lastUpdated, _sentinel)
            ? this.lastUpdated
            : lastUpdated as DateTime?,
      );
}

class HealthNotifier extends Notifier<HealthState> {
  @override
  HealthState build() {
    ref.watch(clientProvider);
    return const HealthState();
  }

  Future<void> refresh() async {
    final client = ref.read(clientProvider);
    if (client == null) {
      state = state.copyWith(
        loading: false,
        error: 'TrackMate client unavailable',
      );
      return;
    }
    state = state.copyWith(loading: true, error: null);
    try {
      final report = await client.fetchFullHealth();
      state = state.copyWith(
        report: report,
        loading: false,
        guestOrForbidden: false,
        error: null,
        lastUpdated: DateTime.now(),
      );
    } on TrackMateApiException catch (e) {
      if (e.isUnauthorized || e.isForbidden) {
        state = state.copyWith(
          loading: false,
          guestOrForbidden: true,
          error: e.message,
        );
      } else {
        state = state.copyWith(loading: false, error: e.message);
      }
    } catch (e) {
      state = state.copyWith(loading: false, error: '$e');
    }
  }

  Future<void> runFloodProbe() async {
    final client = ref.read(clientProvider);
    if (client == null || state.probing) return;
    state = state.copyWith(probing: true, error: null);
    try {
      await client.runHealthFloodProbe();
      final report = await client.fetchFullHealth();
      state = state.copyWith(
        report: report,
        probing: false,
        guestOrForbidden: false,
        error: null,
        lastUpdated: DateTime.now(),
      );
    } on TrackMateApiException catch (e) {
      if (e.isUnauthorized || e.isForbidden) {
        state = state.copyWith(
          probing: false,
          guestOrForbidden: true,
          error: e.message,
        );
      } else {
        state = state.copyWith(probing: false, error: e.message);
      }
    } catch (e) {
      state = state.copyWith(probing: false, error: '$e');
    }
  }
}

final healthProvider = NotifierProvider<HealthNotifier, HealthState>(
  HealthNotifier.new,
);
