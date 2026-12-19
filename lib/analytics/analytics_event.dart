import 'package:dataspikemobilesdk/analytics/analytics_event_name.dart';
import 'package:dataspikemobilesdk/analytics/analytics_screen.dart';
import 'package:dataspikemobilesdk/analytics/analytics_step.dart';

export 'package:dataspikemobilesdk/analytics/analytics_event_name.dart';
export 'package:dataspikemobilesdk/analytics/analytics_screen.dart';
export 'package:dataspikemobilesdk/analytics/analytics_step.dart';

/// One element of the `events` array. Must never carry personal data.
class AnalyticsEvent {
  final String eventId;
  final AnalyticsEventName name;
  final int seq;
  final DateTime clientTs;
  final AnalyticsScreen? screen;
  final AnalyticsStep? step;
  final String? errorCode;
  final Map<String, Object?> payload;

  const AnalyticsEvent({
    required this.eventId,
    required this.name,
    required this.seq,
    required this.clientTs,
    this.screen,
    this.step,
    this.errorCode,
    this.payload = const {},
  });

  Map<String, Object?> toJson() => {
    'event_id': eventId,
    'name': name.wire,
    'seq': seq,
    'client_ts': clientTs.toUtc().toIso8601String(),
    if (step != null) 'step': step!.wire,
    if (screen != null) 'screen_id': screen!.wire,
    if (errorCode != null) 'error_code': errorCode,
    'payload': payload,
  };
}
