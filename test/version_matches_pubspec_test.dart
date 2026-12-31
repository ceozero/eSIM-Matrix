import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nlpa2/version.dart';

/// lib/version.dart is what the app displays as compile-time defaults, and
/// pubspec.yaml is what the release tag and the platform build numbers come
/// from. Always update both together via `python3 scripts/release_version.py bump`
/// so a release cannot ship tagged one version while reporting another.
void main() {
  test('the displayed version matches pubspec', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final declared = RegExp(
      r'^version:\s*(\S+)\+(\S+)\s*$',
      multiLine: true,
    ).firstMatch(pubspec);

    expect(
      declared,
      isNotNull,
      reason: 'pubspec.yaml must declare "version: <name>+<build>"',
    );

    expect(
      kAppVersion,
      declared!.group(1),
      reason: 'lib/version.dart is stale; run '
          '`python3 scripts/release_version.py bump` rather than editing '
          'pubspec.yaml alone',
    );
    expect(
      kAppBuildNumber,
      declared.group(2),
      reason: 'lib/version.dart build number is stale; run '
          '`python3 scripts/release_version.py bump`',
    );
  });
}
