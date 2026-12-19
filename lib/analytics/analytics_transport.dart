import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Delivers a batch of events. Returns false when it has to be sent again.
abstract class AnalyticsTransport {
  Future<bool> send(Map<String, Object?> batch);
}

/// Placeholder until the backend has an events endpoint (FRO-542): nothing
/// leaves the device, the batch is only printed in debug builds.
class LogAnalyticsTransport implements AnalyticsTransport {
  const LogAnalyticsTransport();

  @override
  Future<bool> send(Map<String, Object?> batch) async {
    if (kDebugMode) debugPrint('Analytics batch: ${jsonEncode(batch)}');
    return true;
  }
}
