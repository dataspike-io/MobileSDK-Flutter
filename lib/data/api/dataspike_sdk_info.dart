/// Version of the Dataspike Flutter SDK.
///
/// Must match `version:` in pubspec.yaml — bump both on every release.
/// Sent to the backend in the User-Agent and in [dataspikeBuildVersionHeader].
const String dataspikeSdkVersion = '1.0.4';

/// Header carrying the Flutter SDK build version (like `x-widget-version` for the web widget).
const String dataspikeBuildVersionHeader = 'x-flutter-build-version';

/// Header with the id of the current flow (`X-Session-Id` of the web widget).
const String dataspikeSessionHeader = 'x-session-id';

/// Header with the SDK version for the events endpoint (`X-Widget-Version`).
const String dataspikeWidgetVersionHeader = 'x-widget-version';
