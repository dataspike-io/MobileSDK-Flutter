import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:dataspikemobilesdk/data/models/request/poi_batch_request_body.dart';
import 'package:dataspikemobilesdk/document_detector/document_scores.dart';
import 'package:dataspikemobilesdk/domain/models/states/upload_image_state.dart';
import 'package:dataspikemobilesdk/view/ui/camera/detection/ml_scores_overlay.dart';
import 'package:dataspikemobilesdk/view/ui/camera/document_scores_overlay.dart';

/// Debug: shown instead of the regular result when
/// `DataspikeDependencies.showDocumentFrameScores` is on — the on-device
/// scores of every captured frame plus the server verdict.
class CapturedDocumentScoresSheet extends StatelessWidget {
  const CapturedDocumentScoresSheet({
    super.key,
    required this.frames,
    required this.serverResult,
  });

  final List<PoiBatchFrame> frames;

  /// Null when nothing was sent (dry run).
  final UploadImageState? serverResult;

  bool get _passed => serverResult is UploadImageSuccess;

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.of(context).size.height * 0.9;
    return Container(
      height: height,
      decoration: const BoxDecoration(
        color: Color(0xFF1E1E1E),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                'Final scores · ${frames.length} frames',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: MlScoresPanel(child: _ServerVerdict(serverResult)),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                itemCount: frames.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (_, i) => _FrameCard(index: i, frame: frames[i]),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(_passed ? 'Continue' : 'Try again'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ServerVerdict extends StatelessWidget {
  const _ServerVerdict(this.result);

  final UploadImageState? result;

  @override
  Widget build(BuildContext context) {
    final r = result;
    final List<InlineSpan> spans;
    if (r == null) {
      spans = [
        MlScoresDetails.label('server  '),
        MlScoresDetails.value('not sent (dry run)'),
      ];
    } else if (r is UploadImageSuccess) {
      spans = [
        MlScoresDetails.label('server  '),
        MlScoresDetails.check('passed', true),
        MlScoresDetails.label(
          '  ${r.detectedDocumentType} ${r.detectedDocumentSide.name}',
        ),
      ];
    } else if (r is UploadImageError) {
      spans = [
        MlScoresDetails.label('server  '),
        MlScoresDetails.error('rejected ${r.code}'),
        MlScoresDetails.label('  ${r.title}'),
      ];
    } else {
      spans = [
        MlScoresDetails.label('server  '),
        MlScoresDetails.error('unexpected response'),
      ];
    }
    return MlScoresDetails.row(spans);
  }
}

class _FrameCard extends StatelessWidget {
  const _FrameCard({required this.index, required this.frame});

  final int index;
  final PoiBatchFrame frame;

  @override
  Widget build(BuildContext context) {
    final scores = DocumentFrameScores.fromDocumentFrame(frame.documentFrame);
    return MlScoresPanel(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.memory(
              Uint8List.fromList(frame.fileBytes),
              width: 72,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MlScoresDetails.row([
                  MlScoresDetails.value('frame ${index + 1}'),
                  MlScoresDetails.label('  ${frame.frameId}'),
                ]),
                DocumentScoresDetails(scores: scores),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
