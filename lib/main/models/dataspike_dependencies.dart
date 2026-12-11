class DataspikeDependencies {
  final bool isDebug;
  final String dsApiToken;
  final String shortId;

  /// Debug: show the raw on-device ML scores over the selfie camera.
  final bool showMlScores;

  /// Debug: after loading the verification go straight to the selfie camera,
  /// skipping onboarding, personal data, documents and instructions.
  final bool livenessOnly;

  /// Debug: run the liveness checks without uploading anything. Reaching
  /// the green state only shows it; no frames are captured or sent and
  /// detection keeps running.
  final bool livenessDryRun;

  /// Debug: after the 4 liveness photos are taken, show their on-device ML
  /// scores (and the server verdict, unless [livenessDryRun]) instead of the
  /// regular result screen.
  final bool showCapturedFrameScores;

  /// Debug: show the raw on-device ML scores over the identity document
  /// camera.
  final bool showDocumentMlScores;

  /// Debug: after the document frames are captured, show their on-device ML
  /// scores (and the server verdict, unless [documentDryRun]) instead of the
  /// regular result.
  final bool showDocumentFrameScores;

  /// Debug: after loading the verification go straight to the identity
  /// document camera, skipping onboarding, personal data and the rest.
  final bool documentOnly;

  /// Debug: capture documents without uploading anything. The frames are
  /// only scored (see [showDocumentFrameScores]); detection keeps running.
  final bool documentDryRun;

  const DataspikeDependencies({
    required this.isDebug,
    required this.dsApiToken,
    required this.shortId,
    this.showMlScores = false,
    this.livenessOnly = false,
    this.livenessDryRun = false,
    this.showCapturedFrameScores = false,
    this.showDocumentMlScores = false,
    this.showDocumentFrameScores = false,
    this.documentOnly = false,
    this.documentDryRun = false,
  });
}