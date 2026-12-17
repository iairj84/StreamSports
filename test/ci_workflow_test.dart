import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// AUD-009/AUD-011: the privacy audit and tools tests must gate every push,
/// and CI must analyze and test with the Flutter version releases build with.
void main() {
  final ci = File('.github/workflows/ci.yaml').readAsStringSync();
  final agents = File('AGENTS.md').readAsStringSync();

  test('CI uses the release Flutter version', () {
    expect(ci, contains('FLUTTER_VERSION: 3.47.7'));
    expect(agents, contains('Flutter 3.47.7'));
  });

  test('CI runs the privacy audit and the tools unit tests', () {
    expect(ci, contains('python3 tools/audit_repository.py'));
    expect(ci, contains('python3 -m unittest discover -s tools/tests'));
  });
}
