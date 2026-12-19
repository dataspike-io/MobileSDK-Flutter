import 'package:dataspikemobilesdk/analytics/analytics_step.dart';

/// `screen_id` values: screens and full screen states of the flow.
enum AnalyticsScreen {
  intro('intro'),
  introRequirementsPoi('intro_requirements_poi', AnalyticsStep.poi),
  introRequirementsPoa('intro_requirements_poa', AnalyticsStep.poa),
  // Mobile only: the screen that asks for the camera permission.
  introCameraAccess('intro_camera_access'),
  introCameraDenied('intro_camera_denied'),
  manualFields('manual_fields', AnalyticsStep.manualFields),
  poiCountry('poi_country', AnalyticsStep.poi),
  poiCamera('poi_camera', AnalyticsStep.poi),
  poiBack('poi_back', AnalyticsStep.poi),
  poiUploading('poi_uploading', AnalyticsStep.poi),
  poiError('poi_error', AnalyticsStep.poi),
  livenessIntro('liveness_intro', AnalyticsStep.liveness),
  livenessLoading('liveness_loading', AnalyticsStep.liveness),
  livenessCamera('liveness_camera', AnalyticsStep.liveness),
  livenessUploading('liveness_uploading', AnalyticsStep.liveness),
  livenessSuccess('liveness_success', AnalyticsStep.liveness),
  livenessError('liveness_error', AnalyticsStep.liveness),
  poaChoice('poa_choice', AnalyticsStep.poa),
  poaCamera('poa_camera', AnalyticsStep.poa),
  poaUploading('poa_uploading', AnalyticsStep.poa),
  finish('finish'),
  finishRedirectWarning('finish_redirect_warning'),
  expired('expired'),
  verificationError('verification_error');

  const AnalyticsScreen(this.wire, [this.step]);
  final String wire;
  final AnalyticsStep? step;

  /// A passing state of another screen: entering it is never "back".
  bool get isTransient => switch (this) {
    poiUploading ||
    poiError ||
    livenessLoading ||
    livenessUploading ||
    livenessError ||
    poaChoice ||
    poaUploading => true,
    _ => false,
  };
}
