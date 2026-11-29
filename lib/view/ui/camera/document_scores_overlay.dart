import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:dataspikemobilesdk/document_detector/document_scores.dart';
import 'package:dataspikemobilesdk/view/ui/camera/detection/ml_scores_overlay.dart';

/// Debug panel over the document camera with the on-device scores of the
/// latest analysed frame and the thresholds they are checked against.
/// Enabled with `DataspikeDependencies.showDocumentMlScores`; red values fail their
/// check (same look as the selfie panel).
class DocumentScoresOverlay extends StatelessWidget {
  const DocumentScoresOverlay({super.key, required this.scores});

  final ValueListenable<DocumentScoresSnapshot?> scores;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ValueListenableBuilder<DocumentScoresSnapshot?>(
        valueListenable: scores,
        builder: (context, s, _) {
          return MlScoresPanel(
            child: s == null
                ? const Text('ML scores: waiting for first frame…')
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _header(s),
                      DocumentScoresDetails(scores: s.scores),
                      if (s.note != null)
                        MlScoresDetails.row([MlScoresDetails.error(s.note!)]),
                    ],
                  ),
          );
        },
      ),
    );
  }

  Widget _header(DocumentScoresSnapshot s) {
    final t = s.updatedAt;
    String two(int v) => v.toString().padLeft(2, '0');
    final time =
        '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.'
        '${(t.millisecond ~/ 100)}';
    final progress = s.accepted == null ? '–' : '${s.accepted}/${s.target}';
    return MlScoresDetails.row([
      MlScoresDetails.value('#${s.frameNumber}'),
      MlScoresDetails.label('  $time  '),
      MlScoresDetails.value(
        '${(s.scores.processingMs ?? 0).toStringAsFixed(0)} ms',
      ),
      MlScoresDetails.label('  ok '),
      MlScoresDetails.value(progress),
    ]);
  }
}

/// Score lines of one analysed document frame: each value next to its
/// threshold, green when it passes and red when it fails. Expects to sit
/// inside an [MlScoresPanel].
class DocumentScoresDetails extends StatelessWidget {
  const DocumentScoresDetails({super.key, required this.scores});

  final DocumentFrameScores scores;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: _lines(),
    );
  }

  static String _f(double v, int digits) => v.toStringAsFixed(digits);

  List<Widget> _lines() {
    final s = scores;
    final size = s.frameWidth == null ? '' : '${s.frameWidth}×${s.frameHeight}';
    return [
      MlScoresDetails.row([
        MlScoresDetails.label('status '),
        MlScoresDetails.check(s.status, s.status == 'Ok'),
        if (size.isNotEmpty) MlScoresDetails.label('  $size'),
        if (s.rotationDegrees != null)
          MlScoresDetails.label('  turn ${s.rotationDegrees}°'),
      ]),
      MlScoresDetails.row(
        s.scanScore == null
            ? [MlScoresDetails.label('scan   not reached')]
            : [
                MlScoresDetails.label('scan   '),
                MlScoresDetails.check(_f(s.scanScore!, 3), s.scanPassed),
                MlScoresDetails.label(' ≤${s.scanThreshold ?? '?'}'),
              ],
      ),
      ..._documentLines(s),
      MlScoresDetails.row(
        s.nnScore == null
            ? [MlScoresDetails.label('iqa    not reached')]
            : [
                MlScoresDetails.label('iqa    nn '),
                MlScoresDetails.check(_f(s.nnScore!, 3), s.qualityPassed),
                MlScoresDetails.label(' ≤${s.nnThreshold ?? '?'}  ref '),
                // a blank document is not rejected for low quality
                MlScoresDetails.check(
                  _f(s.referenceInterval ?? 0, 0),
                  s.referencePassed,
                ),
                MlScoresDetails.label(' ≥${s.referenceThreshold ?? '?'}'),
              ],
      ),
    ];
  }

  List<Widget> _documentLines(DocumentFrameScores s) {
    final detections = s.detections;
    if (detections == null) {
      return [
        MlScoresDetails.row([MlScoresDetails.label('doc    not reached')]),
      ];
    }
    if (detections.isEmpty) {
      return [
        MlScoresDetails.row([
          MlScoresDetails.label('doc    '),
          MlScoresDetails.error('no document'),
        ]),
      ];
    }
    return [
      MlScoresDetails.row([
        MlScoresDetails.label('doc    '),
        MlScoresDetails.value(s.documentType ?? '?'),
        MlScoresDetails.label('  ${s.documentSide ?? ''}'),
      ]),
      MlScoresDetails.row([
        MlScoresDetails.label('dets   '),
        MlScoresDetails.value(
          detections.map((d) => '${d.label} ${_f(d.confidence, 2)}').join(', '),
        ),
      ]),
    ];
  }
}
