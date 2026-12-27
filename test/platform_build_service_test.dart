import 'package:flutter_test/flutter_test.dart';

import 'package:cortex_ai_agent/services/platform_build_service.dart';

void main() {
  group('Cortex build plans', () {
    test('creates Android APK command', () {
      const service = CortexBuildService();
      final plan = service.plan(CortexBuildTarget.androidApk);
      expect(plan.arguments, ['build', 'apk', '--release']);
      expect(plan.artifactHint, contains('app-release.apk'));
    });

    test('creates Windows EXE command', () {
      const service = CortexBuildService();
      final plan = service.plan(CortexBuildTarget.windowsExe);
      expect(plan.arguments, ['build', 'windows', '--release']);
    });

    test('creates iOS IPA command', () {
      const service = CortexBuildService();
      final plan = service.plan(CortexBuildTarget.iosIpa);
      expect(plan.arguments, ['build', 'ipa', '--release']);
    });
  });
}
