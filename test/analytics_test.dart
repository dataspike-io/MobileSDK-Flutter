import 'dart:async';

import 'package:dataspikemobilesdk/analytics/analytics.dart';
import 'package:dataspikemobilesdk/analytics/analytics_transport.dart';
import 'package:dataspikemobilesdk/analytics/track_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeTransport implements AnalyticsTransport {
  bool succeed = true;
  Future<void>? gate;
  final batches = <Map<String, Object?>>[];

  @override
  Future<bool> send(Map<String, Object?> batch) async {
    batches.add(batch);
    await gate;
    return succeed;
  }

  List<Map<String, Object?>> get events =>
      (batches.last['events'] as List).cast<Map<String, Object?>>();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final analytics = Analytics.instance;
  late _FakeTransport transport;

  setUp(() {
    transport = _FakeTransport();
    analytics.start(verificationId: 'abc', transport: transport);
  });
  tearDown(analytics.stop);

  test('screen_viewed has a direction and skips the current screen', () async {
    analytics.screen(AnalyticsScreen.intro);
    analytics.screen(AnalyticsScreen.intro);
    analytics.screen(AnalyticsScreen.poiCamera);
    analytics.screen(AnalyticsScreen.intro);
    await analytics.flush();

    expect(
      [for (final e in transport.events) e['screen_id']],
      ['intro', 'poi_camera', 'intro'],
    );
    expect(
      [for (final e in transport.events) (e['payload'] as Map)['direction']],
      ['forward', 'forward', 'back'],
    );
    expect([for (final e in transport.events) e['seq']], [1, 2, 3]);
    expect(transport.events[1]['step'], 'poi');
    expect(transport.batches.last, isNot(contains('verification_id')));
    expect(transport.batches.last['widget_version'], isNotEmpty);
    expect(transport.batches.last['integration'], 'sdk');
  });

  test('loaders and errors do not turn the way forward into back', () async {
    for (final screen in [
      AnalyticsScreen.poiCamera,
      AnalyticsScreen.poiUploading,
      AnalyticsScreen.poiBack,
      AnalyticsScreen.poiUploading,
      AnalyticsScreen.poiError,
      AnalyticsScreen.poiBack,
    ]) {
      analytics.screen(screen);
    }
    await analytics.flush();

    expect(
      [for (final e in transport.events) (e['payload'] as Map)['direction']],
      ['forward', 'forward', 'forward', 'forward', 'forward', 'back'],
    );
  });

  testWidgets('a failed batch is retried without new events', (tester) async {
    await tester.runAsync(() async {
      // warm the cached device metadata up in the real zone
      analytics.track(AnalyticsEventName.retryClicked);
      await analytics.flush();
    });
    analytics.stop();

    final retrying = _FakeTransport()..succeed = false;
    analytics.start(verificationId: 'retry', transport: retrying);
    analytics.track(AnalyticsEventName.retryClicked);
    await tester.runAsync(analytics.flush);
    retrying.succeed = true;
    await tester.pump(const Duration(seconds: 11));
    await tester.runAsync(pumpEventQueue);
    expect(retrying.batches.length, greaterThan(1));
    analytics.stop();
  });

  test('a system picker is not reported as leaving the app', () async {
    await analytics.duringSystemPicker(() async {
      analytics.didChangeAppLifecycleState(AppLifecycleState.paused);
    });
    analytics.didChangeAppLifecycleState(AppLifecycleState.resumed);
    analytics.track(AnalyticsEventName.retryClicked);
    analytics.didChangeAppLifecycleState(AppLifecycleState.paused);
    await analytics.flush();

    expect(
      [for (final e in transport.events) e['name']],
      ['retry_clicked', 'visibility_changed'],
    );
  });

  test('an event right after a return belongs to that screen', () async {
    analytics.screen(AnalyticsScreen.poiCamera);
    analytics.screen(AnalyticsScreen.poiUploading);
    analytics.restoreScreen(AnalyticsScreen.poiCamera);
    analytics.track(AnalyticsEventName.retryClicked);
    analytics.stepCompleted(AnalyticsStep.poi);
    analytics.cancelRestore();
    await analytics.flush();

    expect(
      [for (final e in transport.events.skip(2)) e['screen_id']],
      ['poi_camera', 'poi_uploading'],
    );
  });

  test('no more than 50 events go in one request', () async {
    for (var i = 0; i < 120; i++) {
      analytics.track(AnalyticsEventName.retryClicked);
    }
    await analytics.flush();

    // the first 20 went out by themselves while the rest was still coming
    final sizes = [
      for (final b in transport.batches) (b['events'] as List).length,
    ];
    expect(sizes, everyElement(lessThanOrEqualTo(50)));
    expect(sizes.reduce((a, b) => a + b), 120);
    final ids = {
      for (final b in transport.batches)
        for (final e in b['events'] as List) (e as Map)['event_id'],
    };
    expect(ids, hasLength(120));
  });

  test('uploads tell how and where the file was taken', () {
    expect(analytics.uploadFields, isEmpty);
    analytics.screen(AnalyticsScreen.poiUploading);
    analytics.track(
      AnalyticsEventName.captureMethodSelected,
      payload: {'method': 'file'},
    );
    expect(analytics.uploadFields, {
      'capture_method': 'file',
      'screen_id': 'poi_uploading',
    });
  });

  test('a completed step is a repeat the second time', () async {
    analytics.stepCompleted(AnalyticsStep.poi, side: 'front');
    analytics.stepCompleted(AnalyticsStep.poi, side: 'front');
    await analytics.flush();

    expect(
      [for (final e in transport.events) (e['payload'] as Map)['is_repeat']],
      [false, true],
    );
  });

  test('a failed batch is sent again with the same event ids', () async {
    analytics.track(AnalyticsEventName.retryClicked);
    transport.succeed = false;
    await analytics.flush();
    final firstId = transport.events.single['event_id'];

    transport.succeed = true;
    await analytics.flush();
    expect(transport.events.single['event_id'], firstId);

    await analytics.flush();
    expect(transport.batches, hasLength(2));
  });

  test('unsent events are not moved to another verification', () async {
    transport.succeed = false;
    analytics.track(AnalyticsEventName.retryClicked);
    analytics.stop();
    await pumpEventQueue();

    final next = _FakeTransport();
    analytics.start(verificationId: 'other', transport: next);
    await analytics.flush();
    expect(next.batches, isEmpty);
  });

  test('events queued during a send are not lost on stop', () async {
    final gate = Completer<void>();
    transport.gate = gate.future;
    analytics.track(AnalyticsEventName.retryClicked);
    final first = analytics.flush();
    analytics.track(AnalyticsEventName.consentShown);
    analytics.stop();
    gate.complete();
    await first;
    await pumpEventQueue();

    expect(transport.batches, hasLength(2));
    expect(transport.events.single['name'], 'consent_shown');
  });

  testWidgets('no visibility events once the flow is closed', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: TrackScreen(
          screen: () => AnalyticsScreen.intro,
          child: const SizedBox(),
        ),
      ),
    );
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    analytics.didChangeAppLifecycleState(AppLifecycleState.paused);
    await tester.runAsync(analytics.flush);

    expect([for (final e in transport.events) e['name']], ['screen_viewed']);
    analytics.stop();
  });

  test('nothing is collected outside a flow', () async {
    analytics.stop();
    analytics.track(AnalyticsEventName.retryClicked);
    await analytics.flush();
    expect(transport.batches, isEmpty);
  });

  test('uuid is version 4', () {
    expect(
      Analytics.newUuid(),
      matches(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      ),
    );
  });

  testWidgets('TrackScreen reports the screen and the return to it', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    Widget page(AnalyticsScreen screen) =>
        TrackScreen(screen: () => screen, child: const SizedBox());

    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: page(AnalyticsScreen.intro)),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => page(AnalyticsScreen.manualFields),
      ),
    );
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump(Analytics.restoreDelay);
    expect(analytics.currentScreen, AnalyticsScreen.intro);

    // the flush waits on real futures, not on the fake clock of the test
    await tester.runAsync(analytics.flush);
    expect(
      [for (final e in transport.events) e['screen_id']],
      ['intro', 'manual_fields', 'intro'],
    );
    analytics.stop();
  });
}
