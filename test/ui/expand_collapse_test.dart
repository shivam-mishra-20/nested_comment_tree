import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nested_comments_tree/providers/comment_tree_provider.dart';
import 'package:nested_comments_tree/repositories/fake_comment_repository.dart';
import 'package:nested_comments_tree/ui/comments_app.dart';
import 'package:nested_comments_tree/ui/comments_screen.dart';

import '../support/test_utils.dart';

Widget buildApp(FakeCommentRepository repo) {
  return ProviderScope(
    retry: (retryCount, error) => null,
    overrides: testOverrides(repo),
    child: const CommentsApp(),
  );
}

/// Pumps app + initial load; returns the container for provider access.
Future<ProviderContainer> pumpLoadedApp(
  WidgetTester tester,
  FakeCommentRepository repo,
) async {
  await tester.pumpWidget(buildApp(repo));
  await tester.pump(const Duration(milliseconds: 10));
  return ProviderScope.containerOf(
      tester.element(find.byType(CommentsScreen)));
}

/// Seeds a child with a trackable message under the given root (defaults
/// to the first, top-of-screen root) and returns that root's id.
Future<String> seedMarkedChild(
  WidgetTester tester,
  ProviderContainer container,
  String marker, {
  int rootIndex = 0,
}) async {
  final notifier = container.read(commentTreeProvider.notifier);
  final String rootId = container
      .read(commentTreeProvider)
      .requireValue
      .roots[rootIndex]
      .comment
      .id;
  final pending =
      notifier.addReply(parentId: rootId, author: 'Probe', message: marker);
  await tester.pump(const Duration(milliseconds: 10));
  await pending;
  await tester.pump();
  return rootId;
}

void main() {
  group('animated expand/collapse', () {
    testWidgets(
        'idle animation cost is zero: no active tickers at rest, some '
        'during the animation, none after', (tester) async {
      final repo = makeRepo(count: 30);
      addTearDown(repo.dispose);
      final container = await pumpLoadedApp(tester, repo);
      final rootId = await seedMarkedChild(tester, container, 'TICKER_PROBE');

      // At rest: many _ExpandableReplies exist, zero tickers active.
      expect(tester.binding.transientCallbackCount, 0,
          reason: 'dormant tickers must schedule no frames');

      container.read(commentTreeProvider.notifier).toggleExpansion(rootId);
      await tester.pump(); // provider flush → animation starts
      await pumpMs(tester, 60); // mid-animation
      expect(tester.binding.transientCallbackCount, greaterThan(0),
          reason: 'exactly the toggled branch is animating');

      await pumpMs(tester, 300); // finish
      expect(tester.binding.transientCallbackCount, 0,
          reason: 'animation over → back to zero per-frame work');
    });

    testWidgets('independence: collapsing one root leaves its sibling '
        'expanded, with children built', (tester) async {
      final repo = makeRepo(count: 30);
      addTearDown(repo.dispose);
      final container = await pumpLoadedApp(tester, repo);
      final notifier = container.read(commentTreeProvider.notifier);

      final String a =
          await seedMarkedChild(tester, container, 'MARKER_UNDER_A');
      final String b = await seedMarkedChild(
          tester, container, 'MARKER_UNDER_B',
          rootIndex: 1);
      expect(find.text('MARKER_UNDER_A'), findsOneWidget);

      // Collapse A. Its (large) subtree vanishes, which also pulls B's
      // thread up into the viewport.
      notifier.toggleExpansion(a);
      await pumpMs(tester, 350);

      expect(find.text('MARKER_UNDER_A'), findsNothing);
      expect(notifier.isExpanded(b), isTrue,
          reason: 'sibling expansion state untouched');
      expect(find.text('MARKER_UNDER_B'), findsOneWidget,
          reason: 'sibling subtree still built and visible');
    });

    testWidgets('interrupted collapse: re-expanding mid-animation never '
        'unbuilds the subtree', (tester) async {
      final repo = makeRepo(count: 30);
      addTearDown(repo.dispose);
      final container = await pumpLoadedApp(tester, repo);
      final rootId =
          await seedMarkedChild(tester, container, 'INTERRUPT_PROBE');
      final notifier = container.read(commentTreeProvider.notifier);

      notifier.toggleExpansion(rootId); // start closing
      await tester.pump(); // flush → reverse() begins
      await pumpMs(tester, 80); // ~40% closed
      expect(find.text('INTERRUPT_PROBE'), findsOneWidget);

      notifier.toggleExpansion(rootId); // change of heart mid-animation
      await pumpMs(tester, 400); // settle fully open

      expect(find.text('INTERRUPT_PROBE'), findsOneWidget,
          reason: 'AnimationStatus never reached dismissed');
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('state survives scrolling away and back (engine-owned, '
        'not widget-owned)', (tester) async {
      final repo = makeRepo(count: 150);
      addTearDown(repo.dispose);
      final container = await pumpLoadedApp(tester, repo);
      final rootId =
          await seedMarkedChild(tester, container, 'SURVIVAL_PROBE');
      final notifier = container.read(commentTreeProvider.notifier);

      // Collapse the top root, then scroll far away and back.
      notifier.toggleExpansion(rootId);
      await tester.pump();
      await pumpMs(tester, 350);
      expect(find.text('SURVIVAL_PROBE'), findsNothing);

      await tester.fling(
          find.byType(ListView), const Offset(0, -4000), 4000);
      await pumpMs(tester, 2000); // let the ballistic scroll fully settle
      await tester.fling(
          find.byType(ListView), const Offset(0, 6000), 6000);
      await pumpMs(tester, 2000);

      // The tile's ELEMENT was destroyed and recreated by the ListView —
      // but expansion state lives in the engine, so it survives, and the
      // recreated tile syncs instantly without animating.
      expect(notifier.isExpanded(rootId), isFalse);
      expect(find.text('SURVIVAL_PROBE'), findsNothing);
      expect(tester.binding.transientCallbackCount, 0,
          reason: 'restoring persisted state must not fire animations');
    });

    testWidgets('stress: 500 comments — load, fling-scroll, toggle a large '
        'thread, all without errors', (tester) async {
      final repo = makeRepo(count: 500);
      addTearDown(repo.dispose);
      final container = await pumpLoadedApp(tester, repo);
      final notifier = container.read(commentTreeProvider.notifier);
      expect(
          container.read(commentTreeProvider).requireValue.nodeCount,
          greaterThanOrEqualTo(500));

      // Scroll hard through the list and back.
      await tester.fling(
          find.byType(ListView), const Offset(0, -8000), 8000);
      await pumpMs(tester, 2500);
      await tester.fling(
          find.byType(ListView), const Offset(0, 10000), 10000);
      await pumpMs(tester, 2500);

      // Toggle the first root closed and open again, animated.
      final String bigRoot = container
          .read(commentTreeProvider)
          .requireValue
          .roots
          .first
          .comment
          .id;
      notifier.toggleExpansion(bigRoot);
      await pumpMs(tester, 350);
      notifier.toggleExpansion(bigRoot);
      await pumpMs(tester, 350);

      expect(tester.takeException(), isNull);
      expect(tester.binding.transientCallbackCount, 0);
    });
  });
}
