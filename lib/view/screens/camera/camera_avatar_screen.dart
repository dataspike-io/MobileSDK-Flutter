import 'package:dataspikemobilesdk/analytics/analytics.dart';
import 'package:dataspikemobilesdk/analytics/track_screen.dart';
import 'package:dataspikemobilesdk/domain/models/avatar_detection_status.dart';
import 'package:dataspikemobilesdk/view/ui/camera/detection/face_detector_view.dart';
import 'package:dataspikemobilesdk/dependencies_provider/dataspike_injector.dart';
import 'package:dataspikemobilesdk/domain/models/states/upload_image_state_v2.dart';
import 'package:dataspikemobilesdk/face_detector/captured_frames_scorer.dart';
import 'package:dataspikemobilesdk/view/ui/camera/detection/captured_frames_scores_sheet.dart';
import 'package:flutter/material.dart';
import 'package:dataspikemobilesdk/res/colors/app_colors.dart';
import 'package:dataspikemobilesdk/view/ui/loader.dart';
import 'package:dataspikemobilesdk/view/ui/top_bar.dart';
import '/view_models/factory/dataspike_view_model_factory.dart';
import 'package:dataspikemobilesdk/view_models/camera_avatar_view_model.dart';
import '/main/coordinator/coordinator.dart';
import 'package:dataspikemobilesdk/view/ui/camera/error_bottom_sheet.dart';
import 'package:dataspikemobilesdk/domain/models/instruction_type.dart';
import 'package:dataspikemobilesdk/view/ui/error/error_image_bottom_sheet.dart';

class LiveAvatarCamera extends StatefulWidget {
  const LiveAvatarCamera({super.key});

  @override
  State<LiveAvatarCamera> createState() => _LiveAvatarCameraState();
}

class _LiveAvatarCameraState extends State<LiveAvatarCamera> {
  late final CameraAvatarViewModel viewModel;
  final _faceDetectorKey = GlobalKey<FaceDetectorViewState>();

  @override
  void initState() {
    viewModel = DataspikeViewModelFactory().create<CameraAvatarViewModel>();
    viewModel.attachCallbacks(
      onProceed: () => proceedNext(),
      showLoader: showLoader,
      hideLoader: hideLoader,
      showError: (title, msg, instruction) =>
          showError(title, msg, instruction),
      showErrorV2: (status) =>
          showErrorV2(status),
      showCommonError: (type) => _showCommonError(type),
      showCapturedFrameScores: _showCapturedFrameScores,
    );
    super.initState();
  }

  @override
  void dispose() {
    viewModel.dispose();
    super.dispose();
  }

  void proceedNext() {
    if (!mounted) return;
    _faceDetectorKey.currentState?.setSuccessStatus();
    Analytics.instance.screen(AnalyticsScreen.livenessSuccess);

    Future.delayed(const Duration(seconds: 3), () {
      if (!mounted) return;

      DataspikeCoordinator.proceedNext(
        context,
        after: DataspikeStep.selfieCamera,
      );
    });
  }

  void showLoader() async {
    if (!mounted) return;
    showDialog(
      context: context,
      useRootNavigator: true,
      barrierDismissible: false,
      barrierColor: AppColors.slateGray,
      builder: (_) =>
          Align(alignment: const Alignment(0, -0.15), child: const Loader()),
    );
  }

  void hideLoader() {
    if (!mounted) return;
    final rootNav = Navigator.of(context, rootNavigator: true);
    rootNav.pop();
  }

  void showError(String title, String message, bool withInstruction) {
    if (!mounted) return;
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      isDismissible: true,
      enableDrag: true,
      backgroundColor: AppColors.clear,
      barrierColor: AppColors.clear,
      builder: (_) => ErrorBottomSheet(
        title: title,
        message: message,
        instruction: withInstruction ? InstructionType.liveness : null,
      ),
    ).then((_) => { 
      _faceDetectorKey.currentState?.removeStatus()
    });
  }

  void showErrorV2(AvatarDetectionStatus? status) {
    if (!mounted) return;

    if (status != null) {
      _faceDetectorKey.currentState?.setExternalError(status);
    } else {
      _faceDetectorKey.currentState?.removeStatus();
    }
  }

  // Debug: shown instead of the regular result. After a server pass the flow
  // continues as usual; otherwise detection restarts for another attempt.
  void _showCapturedFrameScores(
    List<CapturedFrameScore> frames,
    UploadImageStateV2? serverResult,
  ) {
    if (!mounted) return;
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: AppColors.clear,
      builder: (_) => CapturedFramesScoresSheet(
        frames: frames,
        serverResult: serverResult,
      ),
    ).then((_) {
      if (!mounted) return;
      if (serverResult is UploadImageSuccessV2) {
        proceedNext();
      } else {
        _faceDetectorKey.currentState?.removeStatus();
      }
    });
  }

  void _showCommonError(ErrorImageBottomSheetType type) {
    if (!mounted) return;
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      isDismissible: true,
      enableDrag: true,
      backgroundColor: AppColors.clear,
      barrierColor: AppColors.clear,
      builder: (_) => ErrorImageBottomSheet(
        type: type,
        onContinue: () {
          Navigator.of(context, rootNavigator: true).pop();
        },
      ),
    ).then((_) => { 
      _faceDetectorKey.currentState?.removeStatus()
    });
  }

  @override
  Widget build(BuildContext context) {
    return TrackScreen(
      screen: () => _faceDetectorKey.currentState?.isPipelineReady == true
          ? AnalyticsScreen.livenessCamera
          : AnalyticsScreen.livenessLoading,
      child: _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: AppColors.white,
        body: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.max,
            children: [
              TopBar(hasTimer: true),
              Expanded(
                child: FaceDetectorView(
                  key: _faceDetectorKey,
                  showMlScores: DataspikeInjector.component.showMlScores,
                  livenessDryRun: DataspikeInjector.component.livenessDryRun,
                  showCapturedFrameScores:
                      DataspikeInjector.component.showCapturedFrameScores,
                  onShootCallback:
                      (imageBytes, previewKeySize, screenSize, previewSize) =>
                          viewModel.shootAndCropV2(
                            imageBytes,
                            previewKeySize,
                            screenSize,
                            previewSize,
                          ),
                ),
              ),
              const SizedBox(height: 10),
            ],
          ),
        ),
      ),
    );
  }
}
