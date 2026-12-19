import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';

import 'package:dataspikemobilesdk/analytics/analytics_event.dart';
import 'package:dataspikemobilesdk/analytics/analytics_transport.dart';
import 'package:dataspikemobilesdk/analytics/liveness_attempt.dart';
import 'package:dataspikemobilesdk/data/models/request/poi_batch_request_body.dart';
import 'package:dataspikemobilesdk/data/api/dataspike_sdk_info.dart';

export 'package:dataspikemobilesdk/analytics/analytics_event.dart';

/// Collects the events of one verification flow and hands them over in
/// batches. Every call is a no-op outside a flow ([start] .. [stop]).
class Analytics with WidgetsBindingObserver {
  Analytics._();

  static final Analytics instance = Analytics._();

  // the backend drops what is over 50 events of a batch
  static const _batchSize = 20;
  static const maxEventsPerRequest = 50;
  static const _maxQueued = 500;
  static const _flushInterval = Duration(seconds: 10);
  // Coming back to a screen is reported with a delay, so that a screen left
  // right away (loader closed before the next page) is not counted.
  static const restoreDelay = Duration(milliseconds: 400);

  // Outlives the flow: a second pass over the same verification is a repeat.
  final Set<String> _completedSteps = {};

  final List<AnalyticsEvent> _queue = [];
  final List<AnalyticsScreen> _history = [];
  final LivenessAttempt liveness = LivenessAttempt();

  AnalyticsTransport _transport = const LogAnalyticsTransport();
  String? _verificationId;
  String? _queuedFor;
  String _sessionId = '';
  int _seq = 0;
  Future<void>? _sending;
  int _mountedScreens = 0;
  bool _screensWereMounted = false;
  bool _hidden = false;
  Timer? _flushTimer;
  Timer? _restoreTimer;
  // The screen the user is already back on, not reported as viewed yet.
  AnalyticsScreen? _restoring;
  int _systemPickers = 0;
  bool _hasCameraResult = false;

  bool get isActive => _verificationId != null;

  /// Id of the running flow, null outside of one.
  String? get sessionId => isActive ? _sessionId : null;

  String? _captureMethod;

  /// Extra fields of an upload request: where and how the file was taken.
  Map<String, String> get uploadFields => {
    if (_captureMethod != null) 'capture_method': _captureMethod!,
    if (currentScreen != null) 'screen_id': currentScreen!.wire,
  };
  bool get hasCameraPermissionResult => _hasCameraResult;
  AnalyticsScreen? get currentScreen => _history.isEmpty ? null : _history.last;

  void start({required String verificationId, AnalyticsTransport? transport}) {
    if (isActive) stop();
    // Unsent events carry no verification id of their own: they must not be
    // sent as events of another verification.
    if (verificationId != _queuedFor) _queue.clear();
    _queuedFor = verificationId;
    _verificationId = verificationId;
    _sessionId = newUuid();
    _transport = transport ?? const LogAnalyticsTransport();
    _seq = 0;
    _hidden = false;
    _restoring = null;
    _systemPickers = 0;
    _hasCameraResult = false;
    _captureMethod = null;
    _mountedScreens = 0;
    _screensWereMounted = false;
    _history.clear();
    liveness.reset();
    WidgetsBinding.instance.addObserver(this);
  }

  void stop() {
    if (!isActive) return;
    WidgetsBinding.instance.removeObserver(this);
    _flushTimer?.cancel();
    _flushTimer = null;
    cancelRestore();
    unawaited(flush());
    _verificationId = null;
  }

  void track(
    AnalyticsEventName name, {
    Map<String, Object?> payload = const {},
    String? errorCode,
    AnalyticsStep? step,
    AnalyticsScreen? on,
  }) {
    if (!isActive) return;
    if (name == AnalyticsEventName.cameraPermissionResult) {
      _hasCameraResult = true;
    }
    if (name == AnalyticsEventName.captureMethodSelected) {
      _captureMethod = payload['method'] as String?;
    }
    final screen = on ?? _restoring ?? currentScreen;
    _queue.add(
      AnalyticsEvent(
        eventId: newUuid(),
        name: name,
        seq: ++_seq,
        clientTs: DateTime.now(),
        screen: screen,
        step: step ?? screen?.step,
        errorCode: errorCode,
        payload: payload,
      ),
    );
    if (_queue.length > _maxQueued) _queue.removeAt(0);
    if (_queue.length >= _batchSize) {
      unawaited(flush());
    } else {
      _scheduleFlush();
    }
  }

  void _scheduleFlush() {
    _flushTimer ??= Timer(_flushInterval, () {
      _flushTimer = null;
      unawaited(flush());
    });
  }

  /// A screen (or a full screen state) is shown.
  void screen(AnalyticsScreen screen) {
    if (!isActive) return;
    cancelRestore();
    if (screen == currentScreen) return;

    if (currentScreen?.isTransient ?? false) _history.removeLast();
    final index = _history.lastIndexOf(screen);
    final isBack = index >= 0;
    if (isBack) {
      _history.removeRange(index + 1, _history.length);
    } else {
      _history.add(screen);
    }
    track(
      AnalyticsEventName.screenViewed,
      payload: {'direction': isBack ? 'back' : 'forward'},
    );
  }

  /// The user is back on a screen after a loader, a sheet or a page above it.
  void restoreScreen(AnalyticsScreen screen) {
    if (!isActive) return;
    cancelRestore();
    _restoring = screen;
    _restoreTimer = Timer(restoreDelay, () => this.screen(screen));
  }

  /// Drops a pending [restoreScreen]: the user is moving on.
  void cancelRestore() {
    _restoreTimer?.cancel();
    _restoring = null;
  }

  void screenMounted() {
    _mountedScreens++;
    _screensWereMounted = true;
  }

  void screenUnmounted() {
    if (_mountedScreens > 0) _mountedScreens--;
  }

  /// A gallery or file picker sends the app to the background on some devices,
  /// but the user does not leave the flow: no `visibility_changed` for it.
  Future<T> duringSystemPicker<T>(Future<T> Function() pick) async {
    _systemPickers++;
    try {
      return await pick();
    } finally {
      if (_systemPickers > 0) _systemPickers--;
    }
  }

  /// [side] is null when the whole step is done.
  void stepCompleted(AnalyticsStep step, {String? side}) {
    if (!isActive) return;
    final key = '$_verificationId/${step.wire}/${side ?? ''}';
    track(
      AnalyticsEventName.stepCompleted,
      step: step,
      on: currentScreen,
      payload: {
        if (side != null) 'side': side,
        'is_repeat': !_completedSteps.add(key),
      },
    );
  }

  void errorShown(String errorCode, {required bool fromServer}) => track(
    AnalyticsEventName.errorShown,
    errorCode: errorCode,
    payload: {'source': fromServer ? 'server' : 'client'},
  );

  /// [category] is `network`, `timeout` or `render`.
  void clientError(String category) =>
      track(AnalyticsEventName.clientError, payload: {'category': category});

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `inactive` alone is a system dialog or the app switcher, not background.
    // The host app can close the flow without finishing it: what happens to
    // the app after that is not part of the verification.
    if (_screensWereMounted && _mountedScreens == 0) return;
    final bool hidden;
    if (state == AppLifecycleState.paused) {
      hidden = true;
    } else if (state == AppLifecycleState.resumed) {
      hidden = false;
    } else {
      return;
    }
    if (hidden && _systemPickers > 0) {
      unawaited(flush());
      return;
    }
    if (hidden == _hidden) return;
    _hidden = hidden;
    track(
      AnalyticsEventName.visibilityChanged,
      payload: {'state': hidden ? 'hidden' : 'visible'},
    );
    if (hidden) unawaited(flush());
  }

  /// Sends what is queued; a failed batch stays in the queue.
  Future<void> flush() async {
    // read before any await: [stop] clears it right after calling this
    final verificationId = _verificationId;
    final sessionId = _sessionId;
    if (verificationId == null) return;
    // One batch at a time. What was queued meanwhile goes next, so that the
    // last events of a flow are not left behind.
    while (_sending != null) {
      await _sending;
    }
    if (_queue.isEmpty || _queuedFor != verificationId) return;
    var sent = true;
    while (sent && _queue.isNotEmpty && _queuedFor == verificationId) {
      final sending = _send(verificationId, sessionId);
      _sending = sending;
      sent = await sending;
    }
  }

  Future<bool> _send(String verificationId, String sessionId) async {
    final events = _queue.take(maxEventsPerRequest).toList();
    var sent = false;
    try {
      final device = await PoiBatchDeviceMetadata.current();
      // the verification is told by the path, not by the body
      sent = await _transport.send({
        'session_id': sessionId,
        'widget_version': dataspikeSdkVersion,
        'integration': 'sdk',
        'lang': 'en',
        'device': {
          'platform': device.platform.toLowerCase(),
          'type': 'mobile',
          'os': '${device.platform} ${device.osVersion}',
          'model': device.deviceModel,
          'in_app': false,
        },
        'events': [for (final e in events) e.toJson()],
      });
      if (sent) _queue.removeWhere(events.contains);
    } catch (e) {
      debugPrint('Analytics flush error: $e');
    } finally {
      _sending = null;
      // a failed batch is retried even if nothing else happens
      if (isActive && _queue.isNotEmpty && !sent) _scheduleFlush();
    }
    return sent;
  }

  /// Random (version 4) UUID.
  static String newUuid() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }
}
