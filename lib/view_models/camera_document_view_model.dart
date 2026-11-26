import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:dataspikemobilesdk/data/use_cases/uploading_image_use_case.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:image_picker/image_picker.dart';
import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:dataspikemobilesdk/domain/models/states/upload_image_state.dart';
import 'package:dataspikemobilesdk/domain/models/document_type.dart';
import 'package:dataspikemobilesdk/domain/managers/isolate_image_processing.dart';
import 'package:dataspikemobilesdk/data/models/request/image_document_request_body.dart';
import 'dart:io' show File, Platform;
import 'package:file_picker/file_picker.dart';
import 'dart:convert';
import 'package:dataspikemobilesdk/view/ui/error/error_image_bottom_sheet.dart';
import 'package:dataspikemobilesdk/data/models/errors/common_errors.dart';
import 'package:dataspikemobilesdk/domain/models/document_side.dart';
import 'package:dataspikemobilesdk/data/models/request/poi_batch_request_body.dart';
import 'package:dataspikemobilesdk/document_detector/document_pipeline_isolate.dart';
import 'package:dataspikemobilesdk/document_detector/poi_capture_session.dart';
import 'package:dataspikemobilesdk/document_detector/veracity_result.dart';

class CameraDocumentViewModel extends ChangeNotifier {
  DocumentSide side = DocumentSide.front;

  final UploadImageUseCase _setUseCase;
  final DocumentType documentType;

  CameraController? ctrl;
  late Future<void> init;
  CameraDescription? backCam;
  CameraDescription? frontCam;
  bool _useFront = false;
  final bool _allowPoiManualUploads;

  bool _isFirstSideUploaded = false;

  // Multi-frame POI (ML-402): identity documents are captured from the
  // camera stream. The on-device pipeline checks every frame, the best ones
  // go to the backend in one batch with the model predictions.
  static const PoiCaptureConfig _poiCaptureConfig = PoiCaptureConfig();
  DocumentPipelineIsolate? _poiPipeline;
  Future<void>? _poiPipelineInit;
  bool _isCapturing = false;
  bool _isDisposed = false;

  // Newer iPhones can't focus closer than ~15–20 cm, so on iOS zoom in on the
  // back camera to make the user hold the phone further from the document.
  static const double _backCameraZoom = 2.0;

  VoidCallback? onProceed;
  VoidCallback? showLoader;
  VoidCallback? hideLoader;
  VoidCallback? showChooserSheet;
  void Function(ErrorImageBottomSheetType type)? showCommonError;
  void Function(String title, String message, bool withInstruction)? showError;

  void attachCallbacks({
    VoidCallback? onProceed,
    VoidCallback? showLoader,
    VoidCallback? hideLoader,
    VoidCallback? showChooserSheet,
    void Function(ErrorImageBottomSheetType type)? showCommonError,
    void Function(String title, String message, bool withInstruction)?
    showError,
  }) {
    this.onProceed = onProceed;
    this.showLoader = showLoader;
    this.hideLoader = hideLoader;
    this.showChooserSheet = showChooserSheet;
    this.showCommonError = showCommonError;
    this.showError = showError;
  }

  CameraDocumentViewModel({
    required UploadImageUseCase setUseCase,
    required bool allowPoiManualUploads,
    required DocumentType docType,
  }) : _setUseCase = setUseCase,
       _allowPoiManualUploads = allowPoiManualUploads,
       documentType = docType {
    init = _setup();
    if (documentType == DocumentType.identity) {
      _poiPipelineInit = _initPoiPipeline();
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _poiPipeline?.dispose();
    _poiPipeline = null;
    ctrl?.dispose();
    ctrl = null;
    super.dispose();
  }

  // The models are loaded while the user frames the document. When they
  // can't be loaded, the screen falls back to the single-photo upload.
  Future<void> _initPoiPipeline() async {
    try {
      final pipeline = await DocumentPipelineIsolate.create();
      if (_isDisposed) {
        pipeline.dispose();
      } else {
        _poiPipeline = pipeline;
      }
    } catch (e) {
      debugPrint('Document pipeline init error: $e');
    }
  }

  bool get isUploadButtonVisible {
    switch (documentType) {
      case DocumentType.identity:
        return _allowPoiManualUploads;
      case DocumentType.address:
        return true;
    }
  }

  String get hint {
    switch (side) {
      case DocumentSide.front:
        return 'Take photo of front side';
      case DocumentSide.back:
        return 'Take photo of back side';
    }
  }

  Future<void> _setup() async {
    final cams = await availableCameras();
    for (final c in cams) {
      if (c.lensDirection == CameraLensDirection.back && backCam == null) {
        backCam = c;
      }
      if (c.lensDirection == CameraLensDirection.front && frontCam == null) {
        frontCam = c;
      }
    }
    final initial = backCam ?? frontCam ?? cams.first;
    ctrl = _createController(initial);
    await ctrl!.initialize();
    await ctrl!.lockCaptureOrientation(DeviceOrientation.portraitUp);
    await ctrl!.setFlashMode(FlashMode.off);
    await _applyZoom();
    notifyListeners();
  }

  // On some iPhones (48 MP sensors) ResolutionPreset.max picks a 10-bit-only
  // device format, and camera_avfoundation then crashes in
  // AVCaptureVideoDataOutput setVideoSettings: with an unsupported pixel format.
  CameraController _createController(CameraDescription desc) {
    return CameraController(
      desc,
      Platform.isIOS ? ResolutionPreset.veryHigh : ResolutionPreset.max,
      enableAudio: false,
      imageFormatGroup: Platform.isIOS ? ImageFormatGroup.bgra8888 : null,
    );
  }

  Future<void> _applyZoom() async {
    final c = ctrl!;
    if (!Platform.isIOS) return;
    if (c.description.lensDirection != CameraLensDirection.back) return;
    try {
      final max = await c.getMaxZoomLevel();
      await c.setZoomLevel(_backCameraZoom.clamp(1.0, max));
    } catch (e) {
      debugPrint('Camera zoom error: $e');
    }
  }

  Future<void> toggleCamera() async {
    if (frontCam == null && backCam == null) return;
    if (ctrl == null || !(ctrl!.value.isInitialized)) return;
    final newDesc = _useFront
        ? (backCam ?? ctrl!.description)
        : (frontCam ?? ctrl!.description);
    if (newDesc == ctrl!.description) return;
    _useFront = !_useFront;
    await ctrl?.dispose();
    ctrl = _createController(newDesc);
    try {
      await ctrl!.initialize();
      await ctrl!.lockCaptureOrientation(DeviceOrientation.portraitUp);
      await ctrl!.setFlashMode(FlashMode.off);
      await _applyZoom();
      notifyListeners();
    } catch (e) {
      debugPrint('Camera switch error: $e');
    }
  }

  Future<void> shootAndCrop(GlobalKey previewKey, Size screenSize) async {
    if (!(ctrl?.value.isInitialized ?? false)) return;
    if (_isCapturing) return;

    if (_poiPipelineInit != null) {
      _isCapturing = true;
      showLoader?.call();
      notifyListeners();
      try {
        await _poiPipelineInit;
        final pipeline = _poiPipeline;
        if (pipeline != null) {
          await _captureAndUploadPoiBatch(pipeline);
          return;
        }
      } finally {
        _isCapturing = false;
      }
      // no pipeline: single photo, as before
      hideLoader?.call();
    }

    showLoader?.call();
    notifyListeners();
    await Permission.photos.request();

    try {
      final file = await ctrl!.takePicture();
      final bytes = await file.readAsBytes();

      final rb = previewKey.currentContext!.findRenderObject() as RenderBox;
      final containerW = rb.size.width;
      final containerH = rb.size.height;

      final ps = ctrl!.value.previewSize!;
      final previewW = ps.width;
      final previewH = ps.height;

      final processed = await compute<CameraCropParams, Uint8List>(
        processCameraShotInIsolate,
        CameraCropParams(
          imageBytes: bytes,
          containerW: containerW,
          containerH: containerH,
          previewW: previewW,
          previewH: previewH,
          screenW: screenSize.width,
          screenH: screenSize.height,
          isVertical: documentType == DocumentType.address,
        ),
      );

      final result = await _setUseCase.uploadImage(
        documentType: documentType.value,
        side: _isFirstSideUploaded ? side.toRaw() : null,
        imageBytes: processed,
        ext: 'jpg',
        fileName: 'document.jpg',
      );

      hideLoader?.call();
      notifyListeners();

      if (result is UploadImageSuccess) {
        if (result.detectedTwoSideDocument && !_isFirstSideUploaded) {
          side = result.isFront ? DocumentSide.back : DocumentSide.front;
          _isFirstSideUploaded = true;
          notifyListeners();
        } else {
          onProceed?.call();
        }
      } else if (result is UploadImageError) {
        showError?.call(result.title, result.message, result.withInstruction);
      }
    } on NoInternetException {
      hideLoader?.call();
      notifyListeners();
      showCommonError?.call(ErrorImageBottomSheetType.noInternet);
    } catch (e) {
      hideLoader?.call();
      notifyListeners();
      showError?.call(
        'Processing error',
        'Failed to process the image.',
        false,
      );
    }
  }

  /// Evaluates frames of the camera stream until enough of them pass the
  /// on-device checks, or a limit of the session is hit.
  Future<PoiCaptureOutcome> _runPoiCaptureSession(
    DocumentPipelineIsolate pipeline,
  ) async {
    final camera = ctrl!;
    final sensorOrientation = camera.description.sensorOrientation;
    final session = PoiCaptureSession(config: _poiCaptureConfig);
    final watch = Stopwatch()..start();
    final done = Completer<void>();
    bool busy = false;

    void finish() {
      if (!done.isCompleted) done.complete();
    }

    final timeout = Timer(
      Duration(milliseconds: _poiCaptureConfig.maxCaptureTimeMs),
      () {
        session.expire();
        if (!busy) finish();
      },
    );

    await camera.startImageStream((image) {
      // one frame at a time: frames that arrive meanwhile are skipped
      if (busy || done.isCompleted) return;
      if (session.isComplete) {
        finish();
        return;
      }
      busy = true;
      final timestampMs = watch.elapsedMilliseconds;
      pipeline
          .evaluate(
            DocumentCameraFrame.fromCameraImage(
              image,
              sensorOrientation: sensorOrientation,
            ),
          )
          .then((frame) => session.add(frame, timestampMs: timestampMs))
          .catchError((Object e) {
            debugPrint('Document pipeline error: $e');
            session.add(
              const PoiEvaluatedFrame(
                status: VeracityStatus.unknown,
                documentFrame: {},
              ),
              timestampMs: timestampMs,
            );
          })
          .whenComplete(() {
            busy = false;
            if (session.isComplete) finish();
          });
    });

    await done.future;
    timeout.cancel();
    try {
      await camera.stopImageStream();
    } catch (e) {
      debugPrint('Camera stream stop error: $e');
    }
    return session.finish(totalCaptureTimeMs: watch.elapsedMilliseconds);
  }

  Future<void> _captureAndUploadPoiBatch(
    DocumentPipelineIsolate pipeline,
  ) async {
    try {
      final outcome = await _runPoiCaptureSession(pipeline);
      if (!outcome.hasFrames) {
        // no frame passed the on-device checks: explain why, nothing is sent
        hideLoader?.call();
        notifyListeners();
        final error = _poiClientError(outcome.mainFailStatus);
        showError?.call(error.title, error.message, error.withInstruction);
        return;
      }

      final result = await _setUseCase.uploadPoiBatch(
        request: PoiBatchRequest(
          documentType: documentType.value,
          side: _isFirstSideUploaded ? side.toRaw() : null,
          frames: outcome.frames,
          deviceMetadata: await PoiBatchDeviceMetadata.current(),
          captureConfig: _poiCaptureConfig.toBatchConfig(),
          captureStats: outcome.stats,
          fallbackInfo: outcome.fallbackInfo,
        ),
      );

      hideLoader?.call();
      notifyListeners();

      if (result is UploadImageSuccess) {
        if (result.detectedTwoSideDocument && !_isFirstSideUploaded) {
          side = result.isFront ? DocumentSide.back : DocumentSide.front;
          _isFirstSideUploaded = true;
          notifyListeners();
        } else {
          onProceed?.call();
        }
      } else if (result is UploadImageError) {
        showError?.call(result.title, result.message, result.withInstruction);
      }
    } on NoInternetException {
      hideLoader?.call();
      notifyListeners();
      showCommonError?.call(ErrorImageBottomSheetType.noInternet);
    } catch (e) {
      debugPrint('POI batch capture error: $e');
      hideLoader?.call();
      notifyListeners();
      showError?.call(
        'Processing error',
        'Failed to process the image.',
        false,
      );
    }
  }

  // On-device statuses reuse the texts of the matching backend errors.
  UploadImageError _poiClientError(VeracityStatus? status) {
    final code = switch (status) {
      VeracityStatus.scanProvided => ERROR_CODE_DOCUMENT_IS_SCAN,
      VeracityStatus.incorrectLayout => ERROR_CODE_INCORRECT_DOCUMENT_LAYOUT,
      VeracityStatus.alignmentError => ERROR_CODE_DOCUMENT_NOT_FLAT,
      VeracityStatus.poorQuality => ERROR_CODE_POOR_DOCUMENT_QUALITY,
      _ => ERROR_CODE_DOCUMENT_NOT_RECOGNIZED,
    };
    return UploadImageError(code: code, message: '');
  }

  Future<void> pickButtonTap() async {
    switch (documentType) {
      case DocumentType.identity:
        await pickAndUploadImage();
        break;
      case DocumentType.address:
        showChooserSheet?.call();
        break;
    }
  }

  Future<void> pickAndUploadImage() async {
    final picker = ImagePicker();
    showLoader?.call();
    notifyListeners();

    final XFile? picked = await picker.pickImage(source: ImageSource.gallery);
    if (picked == null) {
      hideLoader?.call();
      notifyListeners();
      return;
    }

    final Uint8List raw = await picked.readAsBytes();

    final Uint8List processed = await compute<GalleryProcessParams, Uint8List>(
      processGalleryImageInIsolate,
      GalleryProcessParams(imageBytes: raw),
    );

    try {
      final result = await _setUseCase.uploadImage(
        documentType: documentType.value,
        side: _isFirstSideUploaded ? side.toRaw() : null,
        imageBytes: processed,
        ext: 'jpg',
        fileName: 'document.jpg',
      );

      hideLoader?.call();
      notifyListeners();

      if (result is UploadImageSuccess) {
        if (result.detectedTwoSideDocument && !_isFirstSideUploaded) {
          side = result.isFront ? DocumentSide.back : DocumentSide.front;
          _isFirstSideUploaded = true;
          notifyListeners();
        } else {
          onProceed?.call();
        }
      } else if (result is UploadImageError) {
        showError?.call(result.title, result.message, result.withInstruction);
      }
    } on NoInternetException {
      hideLoader?.call();
      notifyListeners();
      showCommonError?.call(ErrorImageBottomSheetType.noInternet);
    } catch (e) {
      hideLoader?.call();
      notifyListeners();
      showError?.call(
        'Processing error',
        'Failed to process the image.',
        false,
      );
    }
  }

  Future<void> pickAndUploadDocument() async {
    showLoader?.call();
    notifyListeners();

    final FilePickerResult? result = await FilePicker.platform.pickFiles(
      allowMultiple: false,
      type: FileType.custom,
      allowedExtensions: documentType == DocumentType.address
          ? ['jpg', 'jpeg', 'png', 'heic', 'pdf']
          : ['jpg', 'jpeg', 'png', 'heic'],
      withData: true,
    );

    if (result == null || result.files.isEmpty) {
      hideLoader?.call();
      notifyListeners();
      return;
    }

    final PlatformFile f = result.files.first;
    final String ext = (f.extension ?? '').toLowerCase();

    final Uint8List bytes = f.bytes ?? await File(f.path!).readAsBytes();

    const imgExts = {'jpg', 'jpeg', 'png', 'heic'};
    final bool isImage = imgExts.contains(ext);

    Uint8List uploadBytes = bytes;

    if (isImage) {
      uploadBytes = await compute<GalleryProcessParams, Uint8List>(
        processGalleryImageInIsolate,
        GalleryProcessParams(imageBytes: bytes),
      );
    }

    try {
      final result = isImage
          ? await _setUseCase.uploadImage(
              documentType: documentType.value,
              side: _isFirstSideUploaded ? side.toRaw() : null,
              imageBytes: uploadBytes,
              ext: 'jpg',
              fileName: 'document.jpg',
            )
          : await _setUseCase.uploadDocument(
              body: ImageDocumentRequestBody(
                encodedFileContent: base64Encode(uploadBytes),
                documentType: documentType.value,
              ),
            );

      hideLoader?.call();
      notifyListeners();

      if (result is UploadImageSuccess) {
        if (result.detectedTwoSideDocument && !_isFirstSideUploaded) {
          side = result.isFront ? DocumentSide.back : DocumentSide.front;
          _isFirstSideUploaded = true;
          notifyListeners();
        } else {
          onProceed?.call();
        }
      } else if (result is UploadImageError) {
        showError?.call(result.title, result.message, result.withInstruction);
      }
    } on NoInternetException {
      hideLoader?.call();
      notifyListeners();
      showCommonError?.call(ErrorImageBottomSheetType.noInternet);
    } catch (e) {
      hideLoader?.call();
      notifyListeners();
      showError?.call(
        'Processing error',
        'Failed to process the document.',
        false,
      );
    }
  }
}
