import 'package:dataspikemobilesdk/analytics/analytics.dart';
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
import 'package:dataspikemobilesdk/dependencies_provider/dataspike_injector.dart';
import 'package:dataspikemobilesdk/document_detector/document_scores.dart';
import 'package:dataspikemobilesdk/document_detector/poi_auto_capture.dart';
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
  // camera stream, automatically: there is no shutter button. The on-device
  // pipeline checks every frame, the best ones go to the backend in one batch
  // with the model predictions.
  static const PoiCaptureConfig _poiCaptureConfig = PoiCaptureConfig();

  // After the first side the user needs a moment to turn the document over.
  static const Duration _secondSideDelay = Duration(seconds: 3);

  DocumentPipelineIsolate? _poiPipeline;
  bool _poiInitFailed = false;
  bool _isDisposed = false;

  late final PoiAutoCapture _auto = PoiAutoCapture(config: _poiCaptureConfig);
  final Stopwatch _autoClock = Stopwatch();
  bool _autoPaused = true;
  bool _autoBusy = false;
  Timer? _resumeTimer;

  // The frame corners turn green while a good frame of a document is seen;
  // the colour is held a moment so that it doesn't blink between frames.
  static const int _foundHoldMs = 1500;
  bool _documentFound = false;
  int _lastOkMs = -1000000;

  bool get documentFound => _documentFound;

  // Debug: the live scores panel (`showDocumentMlScores`).
  final ValueNotifier<DocumentScoresSnapshot?> scores = ValueNotifier(null);
  int _scoreFrameNumber = 0;

  // The hint follows the status of the analysed frames; it changes only when
  // a status repeats, so that it doesn't flicker frame to frame.
  String? _liveHint;
  VeracityStatus? _hintStatus;
  int _hintStreak = 0;

  // Newer iPhones can't focus closer than ~15–20 cm, so on iOS zoom in on the
  // back camera to make the user hold the phone further from the document.
  static const double _backCameraZoom = 2.0;

  VoidCallback? onProceed;
  VoidCallback? showLoader;
  VoidCallback? hideLoader;
  VoidCallback? showChooserSheet;

  /// Debug (`showDocumentFrameScores`): replaces the regular result handling.
  /// [serverResult] is null when nothing was sent (dry run).
  void Function(List<PoiBatchFrame> frames, UploadImageState? serverResult)?
  showCapturedScores;
  void Function(ErrorImageBottomSheetType type)? showCommonError;
  void Function(String title, String message, bool withInstruction)? showError;

  void attachCallbacks({
    VoidCallback? onProceed,
    VoidCallback? showLoader,
    VoidCallback? hideLoader,
    VoidCallback? showChooserSheet,
    void Function(List<PoiBatchFrame> frames, UploadImageState? serverResult)?
    showCapturedScores,
    void Function(ErrorImageBottomSheetType type)? showCommonError,
    void Function(String title, String message, bool withInstruction)?
    showError,
  }) {
    this.onProceed = onProceed;
    this.showLoader = showLoader;
    this.hideLoader = hideLoader;
    this.showChooserSheet = showChooserSheet;
    this.showCapturedScores = showCapturedScores;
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
      unawaited(_initPoiPipeline());
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _autoPaused = true;
    _resumeTimer?.cancel();
    scores.dispose();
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
        return;
      }
      _poiPipeline = pipeline;
    } catch (e) {
      debugPrint('Document pipeline init error: $e');
      _poiInitFailed = true;
      notifyListeners();
      return;
    }
    try {
      await init;
    } catch (_) {
      return; // no camera: the screen handles it
    }
    resumeAutoCapture();
  }

  /// Identity documents are captured automatically while the models work;
  /// without them the screen falls back to the shutter button.
  bool get isAutoCapture =>
      documentType == DocumentType.identity && !_poiInitFailed;

  bool get isUploadButtonVisible {
    switch (documentType) {
      case DocumentType.identity:
        return _allowPoiManualUploads;
      case DocumentType.address:
        return true;
    }
  }

  String get hint {
    if (isAutoCapture) return _liveHint ?? _searchHint;
    switch (side) {
      case DocumentSide.front:
        return 'Take photo of front side';
      case DocumentSide.back:
        return 'Take photo of back side';
    }
  }

  // Texts of the statuses: the "English Widget" column of the error sheet
  // the product team sent for ML-402 (same as the web widget).
  static const String _hintNotFound = 'Place the document inside the frame';
  static const String _hintScan =
      'This looks like a scan. Photograph the physical document.';
  static const String _hintLayout =
      'Make sure all 4 corners of the document are in the frame.';
  static const String _hintAlign =
      'Hold the document flat, without tilting the camera.';
  static const String _hintQuality =
      'The photo is blurry or dark. Hold steady.';
  static const String _hintUnknown = 'Something went wrong. Please try again.';

  // The back side is asked for only after the first one was uploaded.
  String get _searchHint => _isFirstSideUploaded && side == DocumentSide.back
      ? 'Now show the back side'
      : _hintNotFound;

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
    _autoPaused = true;
    await ctrl?.dispose();
    ctrl = _createController(newDesc);
    try {
      await ctrl!.initialize();
      await ctrl!.lockCaptureOrientation(DeviceOrientation.portraitUp);
      await ctrl!.setFlashMode(FlashMode.off);
      await _applyZoom();
      notifyListeners();
      resumeAutoCapture();
    } catch (e) {
      debugPrint('Camera switch error: $e');
    }
  }

  Future<void> shootAndCrop(GlobalKey previewKey, Size screenSize) async {
    if (!(ctrl?.value.isInitialized ?? false)) return;

    showLoader?.call();
    notifyListeners();
    await Permission.photos.request();

    try {
      _trackCapture('camera');
      final file = await ctrl!.takePicture();
      _trackPhotoTaken();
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

      _trackUploading();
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
        _handleUploadSuccess(result);
      } else if (result is UploadImageError) {
        _reportUploadError(result);
        showError?.call(result.title, result.message, result.withInstruction);
      }
    } on NoInternetException {
      hideLoader?.call();
      notifyListeners();
      _reportNetworkError();
      showCommonError?.call(ErrorImageBottomSheetType.noInternet);
    } catch (e) {
      hideLoader?.call();
      notifyListeners();
      _reportProcessingError();
      showError?.call(
        'Processing error',
        'Failed to process the image.',
        false,
      );
    }
  }

  /// Starts (or restarts) the automatic analysis of the camera stream after
  /// [delay]. Called when the camera is ready and after everything that
  /// paused it: an upload, an error sheet, the app going to the background.
  void resumeAutoCapture({Duration delay = Duration.zero}) {
    if (!isAutoCapture || _isDisposed) return;
    _resumeTimer?.cancel();
    _autoPaused = true;
    void go() {
      if (_isDisposed) return;
      _auto.reset();
      _liveHint = null;
      _hintStatus = null;
      _hintStreak = 0;
      _documentFound = false;
      _lastOkMs = -1000000;
      _autoClock
        ..reset()
        ..start();
      _autoPaused = false;
      _ensureAutoStream();
      notifyListeners();
    }

    if (delay == Duration.zero) {
      go();
    } else {
      notifyListeners();
      _resumeTimer = Timer(delay, go);
    }
  }

  void pauseAutoCapture() {
    _resumeTimer?.cancel();
    _autoPaused = true;
    _auto.reset();
    _setFound(false);
  }

  void _ensureAutoStream() {
    final camera = ctrl;
    final pipeline = _poiPipeline;
    if (camera == null || pipeline == null) return;
    if (!camera.value.isInitialized || camera.value.isStreamingImages) return;
    camera
        .startImageStream((image) => _onAutoFrame(image, camera, pipeline))
        .catchError((Object e) {
          debugPrint('Camera stream start error: $e');
        });
  }

  void _onAutoFrame(
    CameraImage image,
    CameraController camera,
    DocumentPipelineIsolate pipeline,
  ) {
    // one frame at a time: frames that arrive meanwhile are skipped
    if (_autoPaused || _autoBusy || _isDisposed) return;
    _autoBusy = true;
    final now = _autoClock.elapsedMilliseconds;
    pipeline
        .evaluate(
          DocumentCameraFrame.fromCameraImage(
            image,
            sensorOrientation: camera.description.sensorOrientation,
          ),
        )
        .then<void>((frame) {
          if (!_autoPaused && !_isDisposed) _onAutoResult(frame, now);
        })
        .catchError((Object e) {
          debugPrint('Document pipeline error: $e');
          if (!_autoPaused && !_isDisposed) {
            _onAutoResult(
              const PoiEvaluatedFrame(
                status: VeracityStatus.unknown,
                documentFrame: {},
              ),
              now,
            );
          }
        })
        .whenComplete(() => _autoBusy = false);
  }

  void _onAutoResult(PoiEvaluatedFrame frame, int nowMs) {
    // second side: the first one is still in front of the camera
    if (_isOtherSide(frame)) {
      _auto.reset();
      _publishScores(frame, null, note: 'other side of the document');
      _setFound(false);
      _setHint('Turn the document over');
      return;
    }
    if (frame.status == VeracityStatus.ok) _lastOkMs = nowMs;
    _setFound(nowMs - _lastOkMs < _foundHoldMs);
    final update = _auto.add(frame, nowMs: nowMs);
    _publishScores(frame, _auto.isCapturing ? update.accepted : null);
    if (update.outcome != null) {
      _autoPaused = true;
      unawaited(_uploadAutoOutcome(update.outcome!));
      return;
    }
    _showLiveHint(update);
  }

  bool _isOtherSide(PoiEvaluatedFrame frame) {
    if (!_isFirstSideUploaded) return false;
    final document = frame.documentFrame['document'];
    final detected = document is Map ? document['document_side'] : null;
    if (detected is! String) return false;
    final d = detected.toLowerCase();
    return (d == 'front' || d == 'back') && d != side.toRaw();
  }

  String? _hintFor(PoiAutoUpdate update) {
    switch (update.status) {
      case VeracityStatus.ok:
        return 'Hold still';
      case VeracityStatus.documentNotFound:
        return _searchHint;
      case VeracityStatus.scanProvided:
        return _hintScan;
      case VeracityStatus.incorrectLayout:
        return _hintLayout;
      case VeracityStatus.alignmentError:
        return _hintAlign;
      case VeracityStatus.poorQuality:
        return _hintQuality;
      case VeracityStatus.unknown:
        return _hintUnknown;
    }
  }

  void _showLiveHint(PoiAutoUpdate update) {
    final text = _hintFor(update);
    if (text == null) return;
    if (update.status == _hintStatus) {
      _hintStreak++;
    } else {
      _hintStatus = update.status;
      _hintStreak = 1;
    }
    final immediate = _liveHint == null || update.status == VeracityStatus.ok;
    if (!immediate && _hintStreak < 2) return;
    _setHint(text);
  }

  void _publishScores(PoiEvaluatedFrame frame, int? accepted, {String? note}) {
    if (!DataspikeInjector.component.showDocumentMlScores) return;
    scores.value = DocumentScoresSnapshot(
      frameNumber: ++_scoreFrameNumber,
      updatedAt: DateTime.now(),
      scores: DocumentFrameScores.fromDocumentFrame(frame.documentFrame),
      accepted: accepted,
      target: _poiCaptureConfig.targetFrames,
      note: note,
    );
  }

  void _setFound(bool found) {
    if (found == _documentFound) return;
    _documentFound = found;
    notifyListeners();
  }

  void _setHint(String text) {
    if (text == _liveHint) return;
    _liveHint = text;
    notifyListeners();
  }

  /// Sends the frames the automatic capture selected. The stream stays paused
  /// until the result is handled: the screen resumes it when an error sheet
  /// is closed, and after the first side of a two-sided document.
  Future<void> _uploadAutoOutcome(PoiCaptureOutcome outcome) async {
    final debug = DataspikeInjector.component;
    if (debug.documentDryRun) {
      // Debug dry run: the frames are only scored, never sent.
      if (debug.showDocumentFrameScores) {
        showCapturedScores?.call(outcome.frames, null);
      } else {
        _setHint('Captured (dry run, nothing sent)');
        resumeAutoCapture(delay: const Duration(seconds: 2));
      }
      return;
    }

    _trackCapture('camera');
    _trackPhotoTaken();
    showLoader?.call();
    notifyListeners();
    try {
      _trackUploading();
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

      if (debug.showDocumentFrameScores) {
        // Debug: the scores and the server verdict replace the regular result.
        showCapturedScores?.call(outcome.frames, result);
        return;
      }

      if (result is UploadImageSuccess) {
        _handleUploadSuccess(result);
      } else if (result is UploadImageError) {
        _reportUploadError(result);
        showError?.call(result.title, result.message, result.withInstruction);
      }
    } on NoInternetException {
      hideLoader?.call();
      notifyListeners();
      _reportNetworkError();
      showCommonError?.call(ErrorImageBottomSheetType.noInternet);
    } catch (e) {
      debugPrint('POI batch capture error: $e');
      hideLoader?.call();
      notifyListeners();
      _reportProcessingError();
      showError?.call(
        'Processing error',
        'Failed to process the image.',
        false,
      );
    }
  }

  /// The screen of the camera itself, without loaders and sheets on top.
  AnalyticsScreen get cameraScreen {
    if (documentType == DocumentType.address) return AnalyticsScreen.poaCamera;
    return _isFirstSideUploaded && side == DocumentSide.back
        ? AnalyticsScreen.poiBack
        : AnalyticsScreen.poiCamera;
  }

  void _trackUploading() => Analytics.instance.screen(
    documentType == DocumentType.address
        ? AnalyticsScreen.poaUploading
        : AnalyticsScreen.poiUploading,
  );

  void _trackCapture(String method) => Analytics.instance.track(
    AnalyticsEventName.captureMethodSelected,
    payload: {'method': method},
  );

  void _trackPhotoTaken() => Analytics.instance.track(
    AnalyticsEventName.photoTaken,
    payload: {if (documentType == DocumentType.identity) 'side': side.toRaw()},
  );

  // Proof of address has no error screen of its own.
  void _trackErrorScreen() {
    if (documentType == DocumentType.identity) {
      Analytics.instance.screen(AnalyticsScreen.poiError);
    }
  }

  void _reportUploadError(UploadImageError error) {
    _trackErrorScreen();
    Analytics.instance.errorShown('${error.code}', fromServer: true);
  }

  void _reportNetworkError() {
    Analytics.instance.clientError('network');
    Analytics.instance.errorShown('network', fromServer: false);
  }

  void _reportProcessingError() {
    Analytics.instance.clientError('render');
    _trackErrorScreen();
    Analytics.instance.errorShown('processing_failed', fromServer: false);
  }

  void _trackStepCompleted(UploadImageSuccess result, bool waitsForOtherSide) {
    if (documentType == DocumentType.address) {
      Analytics.instance.stepCompleted(AnalyticsStep.poa);
      return;
    }
    final uploaded = _isFirstSideUploaded
        ? side.toRaw()
        : (result.isFront ? 'front' : 'back');
    Analytics.instance.stepCompleted(AnalyticsStep.poi, side: uploaded);
    if (!waitsForOtherSide) {
      Analytics.instance.stepCompleted(AnalyticsStep.poi);
    }
  }

  void _handleUploadSuccess(UploadImageSuccess result) {
    _trackStepCompleted(
      result,
      result.detectedTwoSideDocument && !_isFirstSideUploaded,
    );
    if (result.detectedTwoSideDocument && !_isFirstSideUploaded) {
      side = result.isFront ? DocumentSide.back : DocumentSide.front;
      _isFirstSideUploaded = true;
      Analytics.instance.screen(cameraScreen);
      notifyListeners();
      resumeAutoCapture(delay: _secondSideDelay);
    } else {
      onProceed?.call();
    }
  }

  /// Debug: the captured-frame scores sheet was closed. After a server pass
  /// the flow continues as usual, otherwise the capture starts over.
  void finishScoresReview(UploadImageState? serverResult) {
    if (serverResult is UploadImageSuccess) {
      _handleUploadSuccess(serverResult);
    } else {
      resumeAutoCapture();
    }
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
    pauseAutoCapture();
    showLoader?.call();
    notifyListeners();

    final XFile? picked = await Analytics.instance.duringSystemPicker(
      () => picker.pickImage(source: ImageSource.gallery),
    );
    if (picked == null) {
      hideLoader?.call();
      notifyListeners();
      resumeAutoCapture();
      return;
    }

    _trackCapture('file');
    final Uint8List raw = await picked.readAsBytes();

    final Uint8List processed = await compute<GalleryProcessParams, Uint8List>(
      processGalleryImageInIsolate,
      GalleryProcessParams(imageBytes: raw),
    );

    try {
      _trackUploading();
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
        _handleUploadSuccess(result);
      } else if (result is UploadImageError) {
        _reportUploadError(result);
        showError?.call(result.title, result.message, result.withInstruction);
      }
    } on NoInternetException {
      hideLoader?.call();
      notifyListeners();
      _reportNetworkError();
      showCommonError?.call(ErrorImageBottomSheetType.noInternet);
    } catch (e) {
      hideLoader?.call();
      notifyListeners();
      _reportProcessingError();
      showError?.call(
        'Processing error',
        'Failed to process the image.',
        false,
      );
    }
  }

  Future<void> pickAndUploadDocument() async {
    pauseAutoCapture();
    showLoader?.call();
    notifyListeners();

    final FilePickerResult? result = await Analytics.instance
        .duringSystemPicker(
          () => FilePicker.platform.pickFiles(
      allowMultiple: false,
      type: FileType.custom,
      allowedExtensions: documentType == DocumentType.address
          ? ['jpg', 'jpeg', 'png', 'heic', 'pdf']
          : ['jpg', 'jpeg', 'png', 'heic'],
      withData: true,
          ),
        );

    if (result == null || result.files.isEmpty) {
      hideLoader?.call();
      notifyListeners();
      resumeAutoCapture();
      return;
    }

    _trackCapture('file');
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
      _trackUploading();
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
        _handleUploadSuccess(result);
      } else if (result is UploadImageError) {
        _reportUploadError(result);
        showError?.call(result.title, result.message, result.withInstruction);
      }
    } on NoInternetException {
      hideLoader?.call();
      notifyListeners();
      _reportNetworkError();
      showCommonError?.call(ErrorImageBottomSheetType.noInternet);
    } catch (e) {
      hideLoader?.call();
      notifyListeners();
      _reportProcessingError();
      showError?.call(
        'Processing error',
        'Failed to process the document.',
        false,
      );
    }
  }
}
