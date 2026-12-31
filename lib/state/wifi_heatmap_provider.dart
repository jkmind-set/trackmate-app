/// Riverpod state for the optional Wi-Fi signal heatmap map overlay.
///
/// Never fetches during status polling: fetches strictly on explicit toggle ON
/// (when uncached), manual refresh, or manual survey stop.
library;

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/trackmate_client.dart';
import 'status_provider.dart';

const Object _sentinel = Object();

class WifiHeatmapState {
  const WifiHeatmapState({
    this.enabled = false,
    this.loading = false,
    this.guestOrForbidden = false,
    this.opacity = 0.75,
    this.pngBytes,
    this.status,
    this.noticeMessage,
    this.noticeSeq = 0,
  });

  final bool enabled;
  final bool loading;
  final bool guestOrForbidden;
  final double opacity;
  final Uint8List? pngBytes;
  final WifiSurveyStatus? status;
  final String? noticeMessage;
  final int noticeSeq;

  WifiHeatmapState copyWith({
    bool? enabled,
    bool? loading,
    bool? guestOrForbidden,
    double? opacity,
    Object? pngBytes = _sentinel,
    Object? status = _sentinel,
    Object? noticeMessage = _sentinel,
    int? noticeSeq,
  }) =>
      WifiHeatmapState(
        enabled: enabled ?? this.enabled,
        loading: loading ?? this.loading,
        guestOrForbidden: guestOrForbidden ?? this.guestOrForbidden,
        opacity: opacity ?? this.opacity,
        pngBytes: identical(pngBytes, _sentinel)
            ? this.pngBytes
            : pngBytes as Uint8List?,
        status: identical(status, _sentinel)
            ? this.status
            : status as WifiSurveyStatus?,
        noticeMessage: identical(noticeMessage, _sentinel)
            ? this.noticeMessage
            : noticeMessage as String?,
        noticeSeq: noticeSeq ?? this.noticeSeq,
      );
}

class WifiHeatmapNotifier extends Notifier<WifiHeatmapState> {
  @override
  WifiHeatmapState build() {
    // Watch client only so changing token/URL clears stale auth state and cache.
    // Intentionally does NOT watch statusProvider (never polls on status ticks).
    ref.watch(clientProvider);
    return const WifiHeatmapState();
  }

  Future<void> toggle() async {
    if (state.enabled) {
      state = state.copyWith(enabled: false, loading: false);
      return;
    }
    if (state.guestOrForbidden) {
      return;
    }
    if (state.pngBytes != null) {
      state = state.copyWith(enabled: true);
      return;
    }
    await _fetchOverlay(turnOn: true);
  }

  Future<void> refresh() async {
    await _fetchOverlay(turnOn: state.enabled);
  }

  Future<void> stopSurvey() async {
    final client = ref.read(clientProvider);
    if (client == null) return;
    try {
      await client.stopWifiSurvey();
      await _fetchOverlay(turnOn: state.enabled, clearOn404: true);
    } on TrackMateApiException catch (e) {
      if (e.isUnauthorized || e.isForbidden) {
        state = state.copyWith(
          enabled: false,
          loading: false,
          guestOrForbidden: true,
          noticeMessage: e.message,
          noticeSeq: state.noticeSeq + 1,
        );
      } else {
        state = state.copyWith(
          loading: false,
          noticeMessage: e.message,
          noticeSeq: state.noticeSeq + 1,
        );
      }
    } catch (e) {
      state = state.copyWith(
        loading: false,
        noticeMessage: '$e',
        noticeSeq: state.noticeSeq + 1,
      );
    }
  }

  void setOpacity(double value) {
    final clamped = value < 0.2 ? 0.2 : (value > 1.0 ? 1.0 : value);
    state = state.copyWith(opacity: clamped);
  }

  void clearNotice() {
    state = state.copyWith(noticeMessage: null);
  }

  Future<void> _fetchOverlay({
    required bool turnOn,
    bool clearOn404 = false,
  }) async {
    final client = ref.read(clientProvider);
    if (client == null) {
      state = state.copyWith(
        enabled: false,
        loading: false,
        noticeMessage: 'TrackMate client unavailable',
        noticeSeq: state.noticeSeq + 1,
      );
      return;
    }
    state = state.copyWith(loading: true);
    try {
      final png = await client.fetchWifiHeatmapPng();
      if (png == null) {
        state = state.copyWith(
          enabled: false,
          loading: false,
          pngBytes: clearOn404 ? null : state.pngBytes,
          noticeMessage:
              'No Wi-Fi survey available yet — run a manual survey first',
          noticeSeq: state.noticeSeq + 1,
        );
        return;
      }
      WifiSurveyStatus? surveyStatus;
      try {
        surveyStatus = await client.fetchWifiSurveyStatus();
      } on TrackMateApiException catch (e) {
        if (e.isUnauthorized || e.isForbidden) rethrow;
      } catch (_) {
        // Keep previously known status if status fetch briefly hiccups.
        surveyStatus = state.status;
      }
      state = state.copyWith(
        enabled: turnOn,
        loading: false,
        guestOrForbidden: false,
        pngBytes: png,
        status: surveyStatus,
      );
    } on TrackMateApiException catch (e) {
      if (e.isUnauthorized || e.isForbidden) {
        state = state.copyWith(
          enabled: false,
          loading: false,
          guestOrForbidden: true,
          noticeMessage: e.message,
          noticeSeq: state.noticeSeq + 1,
        );
      } else {
        state = state.copyWith(
          enabled: false,
          loading: false,
          noticeMessage: e.message,
          noticeSeq: state.noticeSeq + 1,
        );
      }
    } catch (e) {
      state = state.copyWith(
        enabled: false,
        loading: false,
        noticeMessage: '$e',
        noticeSeq: state.noticeSeq + 1,
      );
    }
  }
}

final wifiHeatmapProvider =
    NotifierProvider<WifiHeatmapNotifier, WifiHeatmapState>(
  WifiHeatmapNotifier.new,
);
