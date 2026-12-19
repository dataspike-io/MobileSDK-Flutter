import 'package:dataspikemobilesdk/face_detector/face_pipeline_isolate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // There is no TFLite library on the test host, so the models cannot load.
  test('create fails when the models cannot be loaded', () async {
    await expectLater(FacePipelineIsolate.create(), throwsException);
  }, timeout: const Timeout(Duration(seconds: 20)));
}
