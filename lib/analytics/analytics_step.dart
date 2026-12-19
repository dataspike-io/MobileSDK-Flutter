/// Verification step an event belongs to.
enum AnalyticsStep {
  manualFields('manual_fields'),
  poi('poi'),
  liveness('liveness'),
  poa('poa');

  const AnalyticsStep(this.wire);
  final String wire;
}
