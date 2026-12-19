// Drives the document and selfie view models against a fake backend and checks
// the events. The camera itself and the on-device models are not involved.

import 'package:dataspikemobilesdk/analytics/analytics.dart';
import 'package:dataspikemobilesdk/analytics/analytics_transport.dart';
import 'package:dataspikemobilesdk/data/repository/dataspike_repository.dart';
import 'package:dataspikemobilesdk/data/use_cases/uploading_image_use_case.dart';
import 'package:dataspikemobilesdk/dependencies_provider/dataspike_injector.dart';
import 'package:dataspikemobilesdk/domain/models/document_side.dart';
import 'package:dataspikemobilesdk/domain/models/document_type.dart';
import 'package:dataspikemobilesdk/domain/models/states/upload_image_state.dart';
import 'package:dataspikemobilesdk/domain/models/states/upload_image_state_v2.dart';
import 'package:dataspikemobilesdk/face_detector/models/captured_frame.dart';
import 'package:dataspikemobilesdk/main/models/dataspike_dependencies.dart';
import 'package:dataspikemobilesdk/view_models/camera_avatar_view_model.dart';
import 'package:dataspikemobilesdk/view_models/camera_document_view_model.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
// the platform behind image_picker, replaced to "pick" a picture
// ignore: depend_on_referenced_packages
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

class _Transport implements AnalyticsTransport {
  final events = <Map<String, Object?>>[];

  @override
  Future<bool> send(Map<String, Object?> batch) async {
    events.addAll((batch['events'] as List).cast<Map<String, Object?>>());
    return true;
  }

  List<String> get log => [
    for (final e in events)
      [
        e['name'],
        e['screen_id'],
        (e['payload'] as Map)['side'] ?? (e['payload'] as Map)['result'],
      ].nonNulls.join(' '),
  ];
}

class _Repository implements IDataspikeRepository {
  final uploads = <UploadImageState>[];
  UploadImageStateV2? selfie;
  final uploadFields = <Map<String, String>>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    switch (invocation.memberName) {
      case #uploadImage:
        uploadFields.add(
          invocation.namedArguments[#extraFields] as Map<String, String>,
        );
        return Future<UploadImageState>.value(uploads.removeAt(0));
      case #uploadImageV2:
        return Future<UploadImageStateV2>.value(selfie);
    }
    return super.noSuchMethod(invocation);
  }
}

class _Picker extends ImagePickerPlatform {
  final Uint8List jpeg = img.encodeJpg(img.Image(width: 40, height: 40));

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => XFile.fromData(jpeg);
}

UploadImageSuccess _accepted(DocumentSide side, {required bool twoSided}) =>
    UploadImageSuccess(
      documentId: 'id',
      detectedDocumentType: 'id_card',
      detectedDocumentSide: side,
      detectedTwoSideDocument: twoSided,
      detectedCountry: 'RS',
      errors: const [],
      limitReached: false,
    );

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final analytics = Analytics.instance;
  late _Transport transport;
  late _Repository repository;

  setUp(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/permissions/methods'),
      (call) async => 1,
    );
    DataspikeInjector.setComponent(
      const DataspikeDependencies(
        isDebug: true,
        dsApiToken: 'token',
        shortId: 'short',
      ),
    );
    ImagePickerPlatform.instance = _Picker();
    repository = _Repository();
    transport = _Transport();
    analytics.start(verificationId: 'short', transport: transport);
  });
  tearDown(analytics.stop);

  CameraDocumentViewModel documentViewModel() {
    final viewModel = CameraDocumentViewModel(
      setUseCase: UploadImageUseCase(dataspikeRepository: repository),
      allowPoiManualUploads: true,
      docType: DocumentType.identity,
    );
    viewModel.init.ignore(); // there is no camera here
    analytics.screen(viewModel.cameraScreen);
    return viewModel;
  }

  test('a two-sided document from the gallery', () async {
    repository.uploads.addAll([
      _accepted(DocumentSide.front, twoSided: true),
      _accepted(DocumentSide.back, twoSided: true),
    ]);
    var proceeded = 0;
    final viewModel = documentViewModel()
      ..attachCallbacks(onProceed: () => proceeded++);

    await viewModel.pickAndUploadImage();
    await viewModel.pickAndUploadImage();
    await analytics.flush();

    expect(proceeded, 1);
    expect(repository.uploadFields, [
      {'capture_method': 'file', 'screen_id': 'poi_uploading'},
      {'capture_method': 'file', 'screen_id': 'poi_uploading'},
    ]);
    expect(transport.log, [
      'screen_viewed poi_camera',
      'capture_method_selected poi_camera',
      'screen_viewed poi_uploading',
      'upload_started poi_uploading',
      'upload_finished poi_uploading success',
      'step_completed poi_uploading front',
      'screen_viewed poi_back',
      'capture_method_selected poi_back',
      'screen_viewed poi_uploading',
      'upload_started poi_uploading back',
      'upload_finished poi_uploading back',
      'step_completed poi_uploading back',
      'step_completed poi_uploading',
    ]);
  });

  test('a rejected document', () async {
    repository.uploads.add(UploadImageError(code: 1012, message: 'scan'));
    await documentViewModel().pickAndUploadImage();
    await analytics.flush();

    expect(transport.log, [
      'screen_viewed poi_camera',
      'capture_method_selected poi_camera',
      'screen_viewed poi_uploading',
      'upload_started poi_uploading',
      'upload_finished poi_uploading error',
      'screen_viewed poi_error',
      'error_shown poi_error',
    ]);
    expect(transport.events.last['error_code'], '1012');
  });

  Future<void> takeSelfie(UploadImageStateV2 answer) async {
    repository.selfie = answer;
    final viewModel = CameraAvatarViewModel(
      setUseCase: UploadImageUseCase(dataspikeRepository: repository),
    );
    analytics.screen(AnalyticsScreen.livenessCamera);
    analytics.liveness.start();
    final frame = CapturedFrame(
      rgbaBytes: Uint8List(100 * 200 * 4),
      width: 100,
      height: 200,
    );
    await viewModel.shootAndCropV2(
      [frame, frame, frame, frame],
      const Size(100, 200),
      const Size(100, 200),
      const Size(200, 100),
    );
    await analytics.flush();
  }

  test('an accepted selfie', () async {
    await takeSelfie(
      UploadImageSuccessV2(
        documentIds: const ['id'],
        detectedDocumentType: 'selfie',
      ),
    );

    expect(transport.log, [
      'screen_viewed liveness_camera',
      'screen_viewed liveness_uploading',
      'upload_started liveness_uploading',
      'upload_finished liveness_uploading success',
      'liveness_attempt_finished liveness_uploading success',
      'step_completed liveness_uploading',
    ]);
  });

  test('a rejected selfie', () async {
    await takeSelfie(
      UploadImageErrorV2(code: 5021, message: 'mask', framesErrors: const []),
    );

    expect(transport.log, [
      'screen_viewed liveness_camera',
      'screen_viewed liveness_uploading',
      'upload_started liveness_uploading',
      'upload_finished liveness_uploading error',
      'liveness_attempt_finished liveness_uploading rejected',
      'screen_viewed liveness_error',
      'error_shown liveness_error',
    ]);
  });
}
