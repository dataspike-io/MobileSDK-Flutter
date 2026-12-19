// The request of the events endpoint, as BAC-1005 describes it.
import 'dart:convert';

import 'package:dataspikemobilesdk/analytics/analytics.dart';
import 'package:dataspikemobilesdk/analytics/analytics_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<http.Request> requests;
  late int status;

  HttpAnalyticsTransport transport() => HttpAnalyticsTransport(
    baseUrl: 'https://api.example.com/',
    apiToken: 'token',
    shortId: 'short',
    client: MockClient((request) async {
      requests.add(request);
      return http.Response('', status);
    }),
  );

  setUp(() {
    requests = [];
    status = 204;
  });
  tearDown(Analytics.instance.stop);

  test('the batch goes to /events of the verification', () async {
    final sent = await transport().send({
      'session_id': 'session',
      'widget_version': '1.0.4',
      'events': const [],
    });

    expect(sent, isTrue);
    final request = requests.single;
    expect(request.method, 'POST');
    expect(
      request.url.toString(),
      'https://api.example.com/api/v3/sdk/short/events',
    );
    expect(request.headers['x-session-id'], 'session');
    expect(request.headers['x-widget-version'], '1.0.4');
    expect(request.headers['content-type'], contains('application/json'));
    expect(json.decode(request.body), containsPair('session_id', 'session'));
  });

  test(
    'what the backend rejects is dropped, what may pass is retried',
    () async {
      final results = <int, bool>{};
      for (final code in [204, 400, 404, 429, 500, 503]) {
        status = code;
        results[code] = await transport().send({
          'session_id': 's',
          'widget_version': 'v',
        });
      }

      expect(results, {
        204: true,
        400: true,
        404: true,
        429: false,
        500: false,
        503: false,
      });
    },
  );

  test('a network failure is retried', () async {
    final failing = HttpAnalyticsTransport(
      baseUrl: 'https://api.example.com/',
      apiToken: 'token',
      shortId: 'short',
      client: MockClient((_) async => throw http.ClientException('offline')),
    );

    expect(
      await failing.send({'session_id': 's', 'widget_version': 'v'}),
      isFalse,
    );
  });

  test('an event has the fields of the contract', () async {
    final sent = <Map<String, Object?>>[];
    Analytics.instance.start(
      verificationId: 'short',
      transport: HttpAnalyticsTransport(
        baseUrl: 'https://api.example.com/',
        apiToken: 'token',
        shortId: 'short',
        client: MockClient((request) async {
          sent.add(json.decode(request.body) as Map<String, Object?>);
          return http.Response('', 204);
        }),
      ),
    );
    Analytics.instance.screen(AnalyticsScreen.poiCamera);
    Analytics.instance.errorShown('1012', fromServer: true);
    await Analytics.instance.flush();

    final batch = sent.single;
    expect(
      batch.keys,
      containsAll([
        'session_id',
        'widget_version',
        'integration',
        'lang',
        'device',
        'events',
      ]),
    );
    expect(batch, isNot(contains('verification_id')));
    expect(batch['device'], containsPair('type', 'mobile'));
    final events = (batch['events'] as List).cast<Map<String, Object?>>();
    expect(events.first, {
      'event_id': events.first['event_id'],
      'name': 'screen_viewed',
      'seq': 1,
      'client_ts': events.first['client_ts'],
      'step': 'poi',
      'screen_id': 'poi_camera',
      'payload': {'direction': 'forward'},
    });
    expect(events.last['error_code'], '1012');
    expect(events.last['payload'], {'source': 'server'});
  });
}
