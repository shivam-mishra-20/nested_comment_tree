// Riverpod 3 exports the `Override` type from the misc sub-library.
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:nested_comments_tree/providers/comment_repository_provider.dart';
import 'package:nested_comments_tree/providers/connectivity_provider.dart';
import 'package:nested_comments_tree/repositories/fake_comment_repository.dart';

import 'fake_connectivity.dart';

/// Standard provider overrides for tests: the fast fake repository plus a
/// fake connectivity service (fresh, always-online unless one is passed).
///
/// ALWAYS use this instead of overriding `commentRepositoryProvider` alone:
/// the real `PlusConnectivityService` needs platform channels and a Flutter
/// binding, neither of which exist in pure Dart tests.
List<Override> testOverrides(
  FakeCommentRepository repo, {
  FakeConnectivityService? connectivity,
}) {
  return [
    commentRepositoryProvider.overrideWith((ref) => repo),
    connectivityServiceProvider
        .overrideWith((ref) => connectivity ?? FakeConnectivityService()),
  ];
}

/// Pumps ~60 fps frames until [ms] of fake time has passed.
///
/// Use this (not one big `pump(duration)`) whenever animations must make
/// progress: a `Ticker`'s first tick only sets its baseline (elapsed == 0),
/// so an animation started inside a single large pump barely advances.
/// Multi-frame pumping matches real rendering.
Future<void> pumpMs(WidgetTester tester, int ms) async {
  for (int elapsed = 0; elapsed < ms; elapsed += 16) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// The production repository reconfigured to millisecond timings — same
/// code paths, deterministic seed, fast suite.
FakeCommentRepository makeRepo({int count = 120, int seed = 42}) {
  return FakeCommentRepository(
    seed: seed,
    initialCommentCount: count,
    minNetworkDelay: const Duration(milliseconds: 1),
    maxNetworkDelay: const Duration(milliseconds: 2),
    minLiveInterval: const Duration(milliseconds: 15),
    maxLiveInterval: const Duration(milliseconds: 30),
    redeliveryBufferSize: 4,
  );
}

/// Polls [condition] until it holds or [timeout] elapses — avoids
/// hard-coded sleeps that flake on slow machines.
Future<void> waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final DateTime deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('waitFor: condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
