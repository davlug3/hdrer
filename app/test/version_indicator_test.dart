import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/main.dart' show VersionIndicator;
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  testWidgets('shows installed version and build number', (tester) async {
    PackageInfo.setMockInitialValues(
      appName: 'HDRer',
      packageName: 'com.hdrer.hdrer_studio',
      version: '0.1.1',
      buildNumber: '87',
      buildSignature: '',
    );
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: VersionIndicator())),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('v0.1.1 · build 87'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
