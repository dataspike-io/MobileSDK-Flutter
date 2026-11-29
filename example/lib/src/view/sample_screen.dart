import 'package:flutter/material.dart';
import 'package:dataspikemobilesdk/main/models/dataspike_dependencies.dart';
import '../view_models/input_view_model.dart';
import '../view_models/view_model_factory.dart';
import '../view/models/new_verification_ui_state.dart';
import '../dependencies_provider/sample_app_injector.dart';
import '../dependencies_provider/model/sample_app_dependencies.dart';

class DependenciesInputScreen extends StatefulWidget {
  final void Function(BuildContext context, DataspikeDependencies deps)
  onSubmit;

  const DependenciesInputScreen({super.key, required this.onSubmit});

  @override
  State<DependenciesInputScreen> createState() =>
      _DependenciesInputScreenState();
}

class _DependenciesInputScreenState extends State<DependenciesInputScreen> {
  final _apiTokenController = TextEditingController();
  final _shortIdController = TextEditingController();
  bool _isDebug = false;
  bool _showMlScores = false;
  bool _livenessOnly = false;
  bool _livenessDryRun = false;
  bool _showCapturedFrameScores = false;
  bool _showDocumentMlScores = false;
  bool _showDocumentFrameScores = false;
  bool _documentOnly = false;
  bool _documentDryRun = false;

  late final InputViewModel viewModel;

  @override
  void initState() {
    super.initState();
    SampleAppInjector.setComponent(SampleAppDependencies.dependencies);
    viewModel = InputViewModelFactory().create<InputViewModel>();
    _apiTokenController.text = viewModel.dependencies.dsApiToken;
    _shortIdController.text = viewModel.dependencies.shortId;
    _isDebug = viewModel.dependencies.isDebug;
    viewModel.addListener(_onViewModelChanged);
  }

  @override
  void dispose() {
    _apiTokenController.dispose();
    _shortIdController.dispose();
    viewModel.removeListener(_onViewModelChanged);
    super.dispose();
  }

  void _onViewModelChanged() {
    final state = viewModel.verificationState;
    if (state is NewVerificationUiSuccess) {
      _startDataspikeFlow(
        shortId: state.shortId,
        apiToken: _apiTokenController.text.trim(),
        isDebug: _isDebug,
      );
    } else if (state is NewVerificationUiError) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${state.details}: ${state.error}'),
          duration: const Duration(seconds: 4),
        ),
      );
    }
  }

  void _startDataspikeFlow({
    required String shortId,
    required String apiToken,
    required bool isDebug,
  }) {
    final deps = DataspikeDependencies(
      isDebug: _isDebug,
      dsApiToken: apiToken,
      shortId: shortId,
      showMlScores: _showMlScores,
      livenessOnly: _livenessOnly,
      livenessDryRun: _livenessDryRun,
      showCapturedFrameScores: _showCapturedFrameScores,
      showDocumentMlScores: _showDocumentMlScores,
      showDocumentFrameScores: _showDocumentFrameScores,
      documentOnly: _documentOnly,
      documentDryRun: _documentDryRun,
    );
    widget.onSubmit(context, deps);
  }

  void _submit() {
    viewModel.createVerification();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Enter Dependencies')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _apiTokenController,
              decoration: const InputDecoration(
                labelText: 'API Token',
                border: OutlineInputBorder(),
              ),
              onChanged: (value) {
                viewModel.onApiTokenChanged(value);
                setState(() {});
              },
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _shortIdController,
              decoration: const InputDecoration(
                labelText: 'Short ID (optional)',
                border: OutlineInputBorder(),
              ),
              onChanged: (value) {
                viewModel.onShortIdChanged(value);
                setState(() {});
              },
            ),
            const SizedBox(height: 16),
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Checkbox(
                          value: _isDebug,
                          onChanged: (v) {
                            viewModel.onIsDebugChanged(v ?? false);
                            setState(() => _isDebug = v ?? false);
                          },
                        ),
                        const Text('Debug mode'),
                      ],
                    ),
                    Row(
                      children: [
                        Checkbox(
                          value: _showMlScores,
                          onChanged: (v) =>
                              setState(() => _showMlScores = v ?? false),
                        ),
                        const Text('Show ML scores'),
                      ],
                    ),
                    Row(
                      children: [
                        Checkbox(
                          value: _livenessOnly,
                          onChanged: (v) =>
                              setState(() => _livenessOnly = v ?? false),
                        ),
                        const Text('Liveness only'),
                      ],
                    ),
                    Row(
                      children: [
                        Checkbox(
                          value: _livenessDryRun,
                          onChanged: (v) =>
                              setState(() => _livenessDryRun = v ?? false),
                        ),
                        const Text('Liveness dry run (no upload)'),
                      ],
                    ),
                    Row(
                      children: [
                        Checkbox(
                          value: _showCapturedFrameScores,
                          onChanged: (v) => setState(
                            () => _showCapturedFrameScores = v ?? false,
                          ),
                        ),
                        const Text('Show final scores (4 photos)'),
                      ],
                    ),
                    Row(
                      children: [
                        Checkbox(
                          value: _showDocumentMlScores,
                          onChanged: (v) => setState(
                            () => _showDocumentMlScores = v ?? false,
                          ),
                        ),
                        const Text('Show ML scores (document)'),
                      ],
                    ),
                    Row(
                      children: [
                        Checkbox(
                          value: _showDocumentFrameScores,
                          onChanged: (v) => setState(
                            () => _showDocumentFrameScores = v ?? false,
                          ),
                        ),
                        const Text('Show final scores (document frames)'),
                      ],
                    ),
                    Row(
                      children: [
                        Checkbox(
                          value: _documentOnly,
                          onChanged: (v) =>
                              setState(() => _documentOnly = v ?? false),
                        ),
                        const Text('Document only'),
                      ],
                    ),
                    Row(
                      children: [
                        Checkbox(
                          value: _documentDryRun,
                          onChanged: (v) =>
                              setState(() => _documentDryRun = v ?? false),
                        ),
                        const Text('Document dry run (no upload)'),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _apiTokenController.text.isNotEmpty ? _submit : null,
                child: const Text('Start Verification'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
