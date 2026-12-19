/// Product events of the verification flow (FRO-542, client side).
enum AnalyticsEventName {
  screenViewed('screen_viewed'),
  stepCompleted('step_completed'),
  visibilityChanged('visibility_changed'),
  verificationStartClicked('verification_start_clicked'),
  consentShown('consent_shown'),
  consentAccepted('consent_accepted'),
  consentLearnMoreClicked('consent_learn_more_clicked'),
  cameraPermissionRequested('camera_permission_requested'),
  cameraPermissionResult('camera_permission_result'),
  captureMethodSelected('capture_method_selected'),
  photoTaken('photo_taken'),
  countrySelected('country_selected'),
  uploadStarted('upload_started'),
  uploadFinished('upload_finished'),
  livenessStartClicked('liveness_start_clicked'),
  livenessLoaded('liveness_loaded'),
  livenessAttemptFinished('liveness_attempt_finished'),
  manualFieldsContinueClicked('manual_fields_continue_clicked'),
  formValidationFailed('form_validation_failed'),
  errorShown('error_shown'),
  retryClicked('retry_clicked'),
  clientError('client_error');

  const AnalyticsEventName(this.wire);
  final String wire;
}
