import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nested_comments_tree/engine/comment_tree_engine.dart';
import 'package:nested_comments_tree/models/comment.dart';
import 'package:nested_comments_tree/providers/comment_tree_provider.dart';
import 'package:nested_comments_tree/ui/comments_app.dart';
import 'package:nested_comments_tree/ui/comments_screen.dart';

import '../support/test_utils.dart';

/// Phase 11 benchmarks.
///
/// Numbers are PRINTED for the optimization review; assertions are
/// deliberately generous ceilings (10–50× expected) so the suite never
/// flakes on a slow CI box — the goal is catching order-of-magnitude
/// regressions (an accidental O(n²)), not enforcing microseconds.
void main() {
  group('BENCHMARK', () {
    test('engine: 10k shuffled inserts, search, toggles, subtree removal',
        () {
      final Random rng = Random(7);
      const int total = 10000;
      final List<Comment> comments = <Comment>[
        for (int i = 0; i < total; i++)
          Comment(
            id: '$i',
            parentId:
                i == 0 || rng.nextInt(10) == 0 ? null : '${rng.nextInt(i)}',
            author: 'author-${i % 50}',
            message: 'benchmark message $i about flutter performance',
            createdAt: DateTime(2026).add(Duration(seconds: i)),
          ),
      ]..shuffle(rng);

      final engine = CommentTreeEngine();

      // ---- Insert: the O(1)-amortized claim at 10k, worst-case order.
      final Stopwatch insertWatch = Stopwatch()..start();
      comments.forEach(engine.insertComment);
      insertWatch.stop();
      expect(engine.nodeCount, total);
      expect(engine.orphanCount, 0);

      // ---- Search: the Phase 10 "linear scan is fast enough" evidence.
      final Stopwatch searchWatch = Stopwatch()..start();
      const int searchRuns = 20;
      int matches = 0;
      for (int i = 0; i < searchRuns; i++) {
        matches = engine.search('flutter').length;
      }
      searchWatch.stop();
      final double searchMs =
          searchWatch.elapsedMicroseconds / 1000 / searchRuns;

      // ---- Expansion toggles: the per-frame O(1) claim.
      final Stopwatch toggleWatch = Stopwatch()..start();
      for (int i = 0; i < 10000; i++) {
        engine.collapse('${i % total}');
        engine.expand('${i % total}');
      }
      toggleWatch.stop();

      // ---- Subtree removal of a large root.
      final int before = engine.nodeCount;
      final String bigRoot = engine
          .getRoots()
          .reduce((a, b) => a.children.length >= b.children.length ? a : b)
          .comment
          .id;
      final Stopwatch removeWatch = Stopwatch()..start();
      engine.removeComment(bigRoot);
      removeWatch.stop();
      final int removed = before - engine.nodeCount;

      // ignore_for_file: avoid_print — benchmark output is the deliverable.
      print('BENCHMARK engine @ ${total}n:');
      print('  insert (shuffled): ${insertWatch.elapsedMilliseconds} ms '
          '(${(insertWatch.elapsedMicroseconds / total).toStringAsFixed(2)} '
          'µs/insert)');
      print('  search ("flutter", $matches matches): '
          '${searchMs.toStringAsFixed(2)} ms/query');
      print('  20k expansion toggles: ${toggleWatch.elapsedMilliseconds} ms');
      print('  remove subtree ($removed nodes): '
          '${removeWatch.elapsedMicroseconds / 1000} ms');

      // Regression ceilings (generous — see file docs).
      expect(insertWatch.elapsedMilliseconds, lessThan(2000));
      expect(searchMs, lessThan(100));
      expect(toggleWatch.elapsedMilliseconds, lessThan(1000));
      expect(removeWatch.elapsedMilliseconds, lessThan(500));
    });

    testWidgets('widgets: real app @ 500 comments — first list frame and '
        'one toggle frame', (tester) async {
      // Pump durations advance a FAKE clock, so wall-clock stopwatch time
      // here is honest CPU build/layout cost, not simulated network waits.
      final repo = makeRepo(count: 500);
      addTearDown(repo.dispose);
      await tester.pumpWidget(ProviderScope(
        retry: (retryCount, error) => null,
        overrides: testOverrides(repo),
        child: const CommentsApp(),
      ));

      // First frame with data = build + layout of every visible tile.
      final Stopwatch firstFrame = Stopwatch()..start();
      await tester.pump(const Duration(milliseconds: 10)); // fetch resolves
      firstFrame.stop();
      expect(find.byType(CommentsScreen), findsOneWidget);

      // One expansion toggle = the steady-state interaction frame.
      final container = ProviderScope.containerOf(
          tester.element(find.byType(CommentsScreen)));
      final String rootId = container
          .read(commentTreeProvider)
          .requireValue
          .roots
          .first
          .comment
          .id;
      final Stopwatch toggleFrame = Stopwatch()..start();
      container.read(commentTreeProvider.notifier).toggleExpansion(rootId);
      await tester.pump();
      toggleFrame.stop();

      print('BENCHMARK widgets @ 500 comments:');
      print('  first data frame (build+layout of visible tree): '
          '${firstFrame.elapsedMilliseconds} ms');
      print('  toggle frame (one branch collapse starts): '
          '${toggleFrame.elapsedMilliseconds} ms');

      // Generous regression ceilings: the debug-mode test VM is ~5-10×
      // slower than release on-device, AND the full suite runs sharded in
      // parallel (CPU contention) — these guard order-of-magnitude
      // regressions only; the printed numbers are the real deliverable.
      expect(firstFrame.elapsedMilliseconds, lessThan(10000));
      expect(toggleFrame.elapsedMilliseconds, lessThan(2000));
    });
  });
}
