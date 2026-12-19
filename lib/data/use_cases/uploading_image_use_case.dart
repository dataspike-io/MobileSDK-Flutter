import 'package:dataspikemobilesdk/analytics/analytics.dart';
import 'package:dataspikemobilesdk/data/models/errors/common_errors.dart';
import 'package:dataspikemobilesdk/data/repository/dataspike_repository.dart';
import 'package:dataspikemobilesdk/domain/models/states/upload_image_state.dart';
import 'package:dataspikemobilesdk/data/models/request/image_document_request_body.dart';
import 'package:dataspikemobilesdk/data/models/request/image_selfie_v2_request_body.dart';
import 'package:dataspikemobilesdk/data/models/request/poi_batch_request_body.dart';
import 'package:dataspikemobilesdk/domain/models/states/upload_image_state_v2.dart';

class UploadImageUseCase {
  final IDataspikeRepository dataspikeRepository;

  UploadImageUseCase({required this.dataspikeRepository});

  Future<UploadImageState> uploadImage({
    required String documentType,
    String? side,
    required List<int> imageBytes,
    required String ext,
    required String fileName,
  }) async {
    return _tracked(
      sizeBytes: imageBytes.length,
      format: ext,
      side: side,
      errorCode: _errorCode,
      send: () => dataspikeRepository.uploadImage(
        documentType: documentType,
        side: side,
        imageBytes: imageBytes,
        ext: ext,
        fileName: fileName,
        extraFields: Analytics.instance.uploadFields,
      ),
    );
  }

  Future<UploadImageStateV2> uploadImageV2({
    required List<LivenessBatchFrame> frames,
  }) async {
    return _tracked(
      sizeBytes: frames.fold(0, (sum, f) => sum + f.fileBytes.length),
      format: 'jpg',
      errorCode: (state) => state is UploadImageErrorV2 ? state.code : null,
      send: () => dataspikeRepository.uploadImageV2(frames: frames),
    );
  }

  Future<UploadImageState> uploadPoiBatch({
    required PoiBatchRequest request,
  }) async {
    return _tracked(
      sizeBytes: request.frames.fold(0, (sum, f) => sum + f.fileBytes.length),
      format: 'jpg',
      side: request.side,
      errorCode: _errorCode,
      send: () => dataspikeRepository.uploadPoiBatch(
        request: request,
        extraFields: Analytics.instance.uploadFields,
      ),
    );
  }

  Future<UploadImageState> uploadDocument({
    required ImageDocumentRequestBody body,
  }) async {
    return _tracked(
      sizeBytes: body.encodedFileContent.length * 3 ~/ 4,
      format: 'pdf',
      errorCode: _errorCode,
      send: () => dataspikeRepository.uploadDocument(body: body),
    );
  }

  static int? _errorCode(UploadImageState state) =>
      state is UploadImageError ? state.code : null;

  Future<T> _tracked<T>({
    required Future<T> Function() send,
    required int? Function(T state) errorCode,
    required int sizeBytes,
    required String format,
    String? side,
  }) async {
    final sideField = {if (side != null) 'side': side};
    Analytics.instance.track(
      AnalyticsEventName.uploadStarted,
      payload: {'size_bytes': sizeBytes, 'format': format, ...sideField},
    );
    final clock = Stopwatch()..start();
    void finished(String result, {int? code}) => Analytics.instance.track(
      AnalyticsEventName.uploadFinished,
      errorCode: code?.toString(),
      payload: {
        'duration_ms': clock.elapsedMilliseconds,
        'result': result,
        ...sideField,
      },
    );
    try {
      final state = await send();
      final code = errorCode(state);
      finished(code == null ? 'success' : 'error', code: code);
      return state;
    } on NoInternetException {
      finished('network_error');
      rethrow;
    }
  }
}
