// Drives the real SDK screens against a fake backend and checks the events.
// Only the parts without a camera can run here.
import 'dart:convert';

import 'package:dataspikemobilesdk/analytics/analytics.dart';
import 'package:dataspikemobilesdk/analytics/analytics_transport.dart';
import 'package:dataspikemobilesdk/data/api/dataspike_http_client.dart';
import 'package:dataspikemobilesdk/data/models/request/poi_batch_request_body.dart';
import 'package:dataspikemobilesdk/main/coordinator/coordinator.dart';
import 'package:dataspikemobilesdk/main/manager/dataspike_manager.dart';
import 'package:dataspikemobilesdk/main/models/dataspike_dependencies.dart';
import 'package:dataspikemobilesdk/main/models/dataspike_verifications_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Transport implements AnalyticsTransport {
  final events = <Map<String, Object?>>[];

  @override
  Future<bool> send(Map<String, Object?> batch) async {
    events.addAll((batch['events'] as List).cast<Map<String, Object?>>());
    return true;
  }

  /// `name screen_id` of every event, in order.
  List<String> get log => [
    for (final e in events) '${e['name']} ${e['screen_id']}',
  ];
}

const _permissions = MethodChannel('flutter.baseflow.com/permissions/methods');
const _camera = 1; // Permission.camera
const _denied = 0, _permanentlyDenied = 4;

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  // Cached futures must be created outside the fake clock of the tests.
  setUpAll(() async {
    await DataspikeHttpClient.userAgent();
    await PoiBatchDeviceMetadata.current();
  });

  void mockCamera({required int status, required int afterRequest}) {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _permissions,
      (call) async => call.method == 'requestPermissions'
          ? {_camera: afterRequest}
          : status,
    );
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      // lets the futures cached outside the fake clock complete
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
    }
  }

  Future<_Transport> startFlow(
    WidgetTester tester,
    Map<String, Object?> settings, {
    int profileStatus = 200,
  }) async {
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    // the test font is wider than the real one, and images are not the point
    final onError = FlutterError.onError;
    FlutterError.onError = (details) {
      final text = details.exceptionAsString();
      if (text.contains('overflowed') || text.contains('asset')) return;
      onError?.call(details);
    };
    addTearDown(() => FlutterError.onError = onError);

    final client = MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/countries')) return http.Response('[]', 200);
      if (path.endsWith('/fields')) {
        return http.Response('{"message":"ok"}', profileStatus);
      }
      if (path.endsWith('/proceed')) return http.Response('{}', 200);
      return http.Response(
        jsonEncode({
          'id': 'verification',
          'expires_at': DateTime.now()
              .add(const Duration(hours: 1))
              .toIso8601String(),
          'settings': settings,
        }),
        200,
      );
    });

    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: const Scaffold()),
    );
    final transport = _Transport();
    http.runWithClient(() {
      DataspikeManager.startDataspikeFlow(
        dependencies: const DataspikeDependencies(
          isDebug: true,
          dsApiToken: 'token',
          shortId: 'short',
        ),
        callback: (_) {},
        context: navigator.currentContext!,
      );
    }, () => client);
    Analytics.instance.start(verificationId: 'short', transport: transport);
    await settle(tester);
    return transport;
  }

  Future<void> closeFlow(WidgetTester tester) async {
    await tester.runAsync(Analytics.instance.flush);
    DataspikeCoordinator.finishFlow(
      DataspikeVerificationStatus.verificationCompleted,
    );
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
  }

  Future<void> acceptAndStart(WidgetTester tester) async {
    await tester.tap(find.textContaining('I accept the', findRichText: true));
    await settle(tester);
    await tester.tap(find.byType(ElevatedButton).last);
    await settle(tester);
  }

  const manualFields = {
    'manual_fields_settings': {
      'enabled': true,
      'full_name': {'enabled': true, 'order': 1},
    },
  };

  testWidgets('onboarding, manual fields and finish', (tester) async {
    mockCamera(status: _denied, afterRequest: _denied);
    final transport = await startFlow(tester, manualFields);

    await acceptAndStart(tester);
    await tester.enterText(find.byType(TextField), 'Jane Doe');
    await settle(tester);
    await tester.tap(find.text('Continue'));
    await settle(tester);
    await closeFlow(tester);

    debugPrint(transport.log.join('\n'));
    expect(transport.log, [
      'screen_viewed intro',
      'consent_shown intro',
      'consent_accepted intro',
      'verification_start_clicked intro',
      'screen_viewed manual_fields',
      'manual_fields_continue_clicked manual_fields',
      'step_completed manual_fields',
      'screen_viewed finish',
    ]);
    expect(jsonEncode(transport.events), isNot(contains('Jane')));
  });

  testWidgets('a failed form stays on the form', (tester) async {
    mockCamera(status: _denied, afterRequest: _denied);
    final transport = await startFlow(
      tester,
      manualFields,
      profileStatus: 500,
    );

    await acceptAndStart(tester);
    await tester.enterText(find.byType(TextField), 'Jane Doe');
    await settle(tester);
    await tester.tap(find.text('Continue'));
    await settle(tester);
    expect(find.text('Something went wrong'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await settle(tester);
    await closeFlow(tester);

    debugPrint(transport.log.join('\n'));
    expect(transport.log.skip(4), [
      'screen_viewed manual_fields',
      'manual_fields_continue_clicked manual_fields',
      'error_shown manual_fields',
    ]);
  });

  testWidgets('camera refused on request', (tester) async {
    mockCamera(status: _denied, afterRequest: _permanentlyDenied);
    final transport = await startFlow(tester, {
      'face_comparison_required': true,
    });

    await acceptAndStart(tester);
    await tester.tap(find.text('Allow camera access'));
    await settle(tester);
    await closeFlow(tester);

    debugPrint(transport.log.join('\n'));
    expect(transport.log.skip(4), [
      'screen_viewed intro_camera_access',
      'camera_permission_requested intro_camera_access',
      'camera_permission_result intro_camera_access',
      'screen_viewed intro_camera_denied',
    ]);
  });

  testWidgets('camera refused before the flow', (tester) async {
    mockCamera(status: _permanentlyDenied, afterRequest: _permanentlyDenied);
    final transport = await startFlow(tester, {
      'face_comparison_required': true,
    });

    await acceptAndStart(tester);
    await closeFlow(tester);

    debugPrint(transport.log.join('\n'));
    expect(transport.log.skip(4), [
      'screen_viewed intro_camera_denied',
      'camera_permission_result intro_camera_denied',
    ]);
  });
}
