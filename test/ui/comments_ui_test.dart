import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nested_comments_tree/providers/comment_tree_provider.dart';
import 'package:nested_comments_tree/repositories/fake_comment_repository.dart';
import 'package:nested_comments_tree/ui/comment_tile.dart';
import 'package:nested_comments_tree/ui/comments_app.dart';
import 'package:nested_comments_tree/ui/comments_screen.dart';
import 'package:nested_comments_tree/ui/relative_time.dart';

import '../support/test_utils.dart';

/// App under test with the fast fake injected and Riverpod's automatic
/// retry disabled (error states must be deterministic to assert).
Widget buildApp(FakeCommentRepository repo) {
  return ProviderScope(
    retry: (retryCount, error) => null,
    overrides: testOverrides(repo),
    child: const CommentsApp(),
  );
}

/// Widget tests run inside FakeAsync: `tester.pump(duration)` advances the
/// fake clock, which is what completes the repo's simulated network delays
/// (1–2 ms) and drives its live timers (15–30 ms).
void main() {
  group('relativeTime', () {
    final DateTime now = DateTime(2026, 7, 16, 12);
    test('formats each magnitude compactly', () {
      expect(relativeTime(now.subtract(const Duration(seconds: 30)), now: now),
          'now');
      expect(relativeTime(now.subtract(const Duration(minutes: 5)), now: now),
          '5m');
      expect(relativeTime(now.subtract(const Duration(hours: 3)), now: now),
          '3h');
      expect(relativeTime(now.subtract(const Duration(days: 2)), now: now),
          '2d');
      expect(relativeTime(now.subtract(const Duration(days: 21)), now: now),
          '3w');
    });
  });

  group('CommentsScreen', () {
    testWidgets('shows a loading spinner, then the recursive thread list',
        (tester) async {
      final repo = makeRepo(count: 30);
      addTearDown(repo.dispose);
      await tester.pumpWidget(buildApp(repo));

      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 10)); // network delay
      expect(find.byType(CommentTile), findsWidgets);
      expect(find.textContaining('comments · live'), findsOneWidget);
    });

    testWidgets('initial-load failure shows the offline view; retry recovers',
        (tester) async {
      final repo = makeRepo(count: 30);
      addTearDown(repo.dispose);
      repo.simulateConnectionLoss();

      await tester.pumpWidget(buildApp(repo));
      await tester.pump(const Duration(milliseconds: 10));
      expect(find.text('You appear to be offline.'), findsOneWidget);

      final reconnect = repo.reconnect();
      await tester.pump(const Duration(milliseconds: 10));
      await reconnect;

      await tester.tap(find.text('Try again'));
      await tester.pump(const Duration(milliseconds: 10)); // refetch
      await tester.pump();
      expect(find.byType(CommentTile), findsWidgets);
    });
  });

  group('CommentTile recursion', () {
    testWidgets('collapse unbuilds the subtree; expand rebuilds it',
        (tester) async {
      final repo = makeRepo(count: 30);
      addTearDown(repo.dispose);
      await tester.pumpWidget(buildApp(repo));
      await tester.pump(const Duration(milliseconds: 10));

      // Guarantee the first (top-of-screen) root has a child we can track.
      final container = ProviderScope.containerOf(
          tester.element(find.byType(CommentsScreen)));
      final notifier = container.read(commentTreeProvider.notifier);
      final String rootId =
          container.read(commentTreeProvider).requireValue.roots.first
              .comment.id;
      final pendingReply = notifier.addReply(
          parentId: rootId, author: 'Probe', message: 'CHILD_MARKER_XYZ');
      await tester.pump(const Duration(milliseconds: 10)); // network delay
      await pendingReply;
      await tester.pump();
      expect(find.text('CHILD_MARKER_XYZ'), findsOneWidget);

      final rootTile = find.byKey(ValueKey('comment-$rootId'));

      // Collapse. (First match is the root's own button — parents build
      // before their descendants.)
      await tester.tap(find
          .descendant(of: rootTile, matching: find.text('Hide replies'))
          .first);
      await tester.pump(); // provider flush → animation starts
      // Mid-animation the subtree must still be built (it is shrinking).
      await pumpMs(tester, 100);
      expect(find.text('CHILD_MARKER_XYZ'), findsOneWidget,
          reason: 'children stay built while the close animation runs');
      // After the animation, GONE from the element tree — not merely
      // invisible (Phase 6 invariant, preserved by Phase 7's animation).
      await pumpMs(tester, 250);
      expect(find.text('CHILD_MARKER_XYZ'), findsNothing);

      // Expand again: rebuilt on demand, revealed by the animation.
      await tester.tap(find
          .descendant(of: rootTile, matching: find.textContaining('repl'))
          .first);
      await pumpMs(tester, 300);
      expect(find.text('CHILD_MARKER_XYZ'), findsOneWidget);
    });

    testWidgets('inline reply: composer opens in place; the reply appears '
        'IMMEDIATELY (optimistic) and then confirms', (tester) async {
      final repo = makeRepo(count: 30);
      addTearDown(repo.dispose);
      await tester.pumpWidget(buildApp(repo));
      await tester.pump(const Duration(milliseconds: 10));

      // NOTE: the app bar's search field is also a TextField, and Scaffold
      // places body before appBar in the element tree — target the
      // composer by key, never by position.
      const replyInput = ValueKey('reply-input');
      await tester.tap(find.text('Reply').first);
      await tester.pump();
      expect(find.byKey(replyInput), findsOneWidget,
          reason: 'inline composer, no modal route');
      expect(find.text('Cancel'), findsOneWidget);

      await tester.enterText(find.byKey(replyInput), 'An optimistic reply');
      await tester.tap(find.byTooltip('Send'));
      await tester.pump(); // NOTE: zero time advanced — server has NOT replied
      expect(find.text('An optimistic reply'), findsOneWidget,
          reason: 'immediate insertion — visible before the server responds');
      expect(find.text('Sending…'), findsOneWidget);
      expect(find.byKey(replyInput), findsNothing,
          reason: 'composer closed on submit');

      await tester.pump(const Duration(milliseconds: 10)); // confirmation
      await tester.pump();
      expect(find.text('An optimistic reply'), findsOneWidget,
          reason: 'reconciled, not duplicated');
      expect(find.text('Sending…'), findsNothing);
    });

    testWidgets('failed reply rolls back and Retry resends it after '
        'reconnecting', (tester) async {
      final repo = makeRepo(count: 30);
      addTearDown(repo.dispose);
      await tester.pumpWidget(buildApp(repo));
      await tester.pump(const Duration(milliseconds: 10));

      repo.simulateConnectionLoss();
      await tester.tap(find.text('Reply').first);
      await tester.pump();
      await tester.enterText(
          find.byKey(const ValueKey('reply-input')), 'DOOMED_REPLY');
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      expect(find.text('DOOMED_REPLY'), findsOneWidget); // optimistic

      await tester.pump(const Duration(milliseconds: 10)); // failure lands
      // Let the snackbar's entrance animation finish — a mid-animation
      // SnackBarAction cannot receive taps.
      await pumpMs(tester, 300);
      expect(find.text('DOOMED_REPLY'), findsNothing,
          reason: 'rolled back — the tree is exactly as before');
      expect(find.text('You are offline — your reply was not sent.'),
          findsOneWidget);

      final reconnect = repo.reconnect();
      await tester.pump(const Duration(milliseconds: 10));
      await reconnect;

      await tester.tap(find.text('Retry'));
      await tester.pump(); // optimistic again
      expect(find.text('DOOMED_REPLY'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 10)); // confirmed
      await tester.pump();
      expect(find.text('DOOMED_REPLY'), findsOneWidget);
    });
  });
}
