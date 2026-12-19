import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'package:dataspikemobilesdk/data/api/dataspike_endpoint.dart';
import 'package:dataspikemobilesdk/data/api/dataspike_sdk_info.dart';

/// Delivers a batch of events. Returns false when it has to be sent again.
abstract class AnalyticsTransport {
  Future<bool> send(Map<String, Object?> batch);
}

/// `POST /api/v3/sdk/:shortId/events` (BAC-1005).
class HttpAnalyticsTransport implements AnalyticsTransport {
  final String baseUrl;
  final String apiToken;
  final String shortId;
  final http.Client _client;

  static const Duration _timeout = Duration(seconds: 20);

  HttpAnalyticsTransport({
    required this.baseUrl,
    required this.apiToken,
    required this.shortId,
    required http.Client client,
  }) : _client = client;

  @override
  Future<bool> send(Map<String, Object?> batch) async {
    final url = Uri.parse(
      '$baseUrl${DataspikeEndpoint.sendEvents.path(shortId: shortId)}',
    );
    // session and version also go in the body, for the clients that cannot
    // set headers; the backend takes the header first
    final headers = {
      ...DataspikeEndpoint.sendEvents.headers(apiToken),
      dataspikeSessionHeader: '${batch['session_id']}',
      dataspikeWidgetVersionHeader: '${batch['widget_version']}',
    };
    try {
      final response = await _client
          .post(url, headers: headers, body: json.encode(batch))
          .timeout(_timeout);
      final code = response.statusCode;
      if (code == 429 || code >= 500) return false;
      // 204 is the answer, also when some events were dropped. 400 (not JSON
      // or too big) and 404 (unknown verification) do not get better by
      // sending the same batch again.
      if (code >= 400) debugPrint('Analytics batch dropped: HTTP $code');
      return true;
    } on TimeoutException {
      return false;
    } catch (e) {
      debugPrint('Analytics send error: $e');
      return false;
    }
  }
}

/// Prints the batch in debug builds and sends nothing.
class LogAnalyticsTransport implements AnalyticsTransport {
  const LogAnalyticsTransport();

  @override
  Future<bool> send(Map<String, Object?> batch) async {
    if (kDebugMode) debugPrint('Analytics batch: ${jsonEncode(batch)}');
    return true;
  }
}
