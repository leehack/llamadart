import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:llamadart_chat_example/validation/speech_host.dart';
import 'package:llamadart_validation/llamadart_validation.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const profile = String.fromEnvironment('VALIDATION_PROFILE');
  testWidgets(
    'speech validation: $profile',
    (_) async {
      final run = await runMobileSpeechValidation(profile);
      binding.reportData = run.report;
      expect(
        run.report['functional_pass'],
        isTrue,
        reason: run.problems.join('\n'),
      );
      expect(run.problems, isEmpty);
    },
    timeout: Timeout(
      mobileSpeechHarnessTimeout(Platform.operatingSystem, profile),
    ),
  );
}
