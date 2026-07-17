import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nested_comments_tree/models/comment_node.dart';
import 'package:nested_comments_tree/providers/comment_tree_provider.dart';
import 'package:nested_comments_tree/repositories/fake_comment_repository.dart';
import 'package:nested_comments_tree/ui/comments_app.dart';
import 'package:nested_comments_tree/ui/comments_screen.dart';

import '../support/fake_connectivity.dart';
import '../support/test_utils.dart';

Widget buildApp(FakeCommentRepository repo,
    {FakeConnectivityService? connectivity}) {
  return ProviderScope(
    retry: (retryCount, error) => null,
    overrides: testOverrides(repo, connectivity: connectivity),
    child: const CommentsApp(),
  );
}

/// Tiny dataset AND a quiet live feed: these tests assert on the tile of a
/// bottom-of-list root, so live inserts (which would grow the list past
/// the viewport during animation pumps) are deferred beyond test duration.
FakeCommentRepository quietRepo() {
  return FakeCommentRepository(
    initialCommentCount: 5,
    minNetworkDelay: const Duration(milliseconds: 1),
    maxNetworkDelay: const Duration(milliseconds: 2),
    minLiveInterval: const Duration(seconds: 60),
    maxLiveInterval: const Duration(seconds: 90),
  );
}

/// Opens the app (small dataset so a new BOTTOM root is inside the
/// viewport), taps the FAB and waits for the sheet to settle.
Future<ProviderContainer> openSheet(
  WidgetTester tester,
  FakeCommentRepository repo,
) async {
  // Tall viewport: these tests assert on the tile of a BOTTOM-of-list root;
  // at the default 800×600 the seed tree alone fills the window and the new
  // root's tile would never be built by the lazy ListView.
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(buildApp(repo));
  await tester.pump(const Duration(milliseconds: 10)); // initial fetch
  await tester.tap(find.text('New Comment'));
  await tester.pump();
  await pumpMs(tester, 400); // sheet entrance animation
  return ProviderScope.containerOf(
      tester.element(find.byType(CommentsScreen)));
}

void main() {
  group('new root comment (bonus)', () {
    testWidgets('empty submission is blocked: both validation errors show '
        'and the sheet stays open', (tester) async {
      final repo = quietRepo();
      addTearDown(repo.dispose);
      await openSheet(tester, repo);

      await tester.tap(find.text('Post'));
      await tester.pump();

      expect(find.text('Please enter your name'), findsOneWidget);
      expect(find.text('Please write a comment'), findsOneWidget);
      expect(find.byKey(const ValueKey('author-input')), findsOneWidget,
          reason: 'sheet must not close on invalid input');
    });

    testWidgets('valid submission: optimistic ROOT appears immediately '
        '(trimmed), sheet closes, server confirms exactly one comment',
        (tester) async {
      final repo = quietRepo();
      addTearDown(repo.dispose);
      final container = await openSheet(tester, repo);
      final notifier = container.read(commentTreeProvider.notifier);
      final int rootsBefore =
          container.read(commentTreeProvider).requireValue.roots.length;

      await tester.enterText(
          find.byKey(const ValueKey('author-input')), '  Grace Hopper  ');
      await tester.enterText(find.byKey(const ValueKey('message-input')),
          '  A brand new discussion!  ');
      await tester.tap(find.text('Post'));
      await tester.pump(); // zero time advanced — server has NOT replied

      // Optimistic state, asserted at the provider (the closing sheet's
      // TextField still holds the raw text, so finders would be ambiguous
      // this frame — a lesson encoded from the inline-composer tests).
      final roots = container.read(commentTreeProvider).requireValue.roots;
      expect(roots.length, rootsBefore + 1);
      final CommentNode optimistic = roots.last;
      expect(optimistic.comment.parentId, isNull, reason: 'a true ROOT');
      expect(optimistic.comment.author, 'Grace Hopper',
          reason: 'whitespace trimmed');
      expect(optimistic.comment.message, 'A brand new discussion!');
      expect(optimistic.comment.id, startsWith('local-'));
      expect(notifier.isPending(optimistic.comment.id), isTrue);

      // Let the sheet finish closing and the server confirm + reconcile.
      await tester.pump(const Duration(milliseconds: 10));
      await pumpMs(tester, 400);

      expect(find.byKey(const ValueKey('author-input')), findsNothing,
          reason: 'sheet closed after successful submission');
      expect(find.text('A brand new discussion!'), findsOneWidget,
          reason: 'visible in the tree, not duplicated by the echo');
      expect(find.text('Grace Hopper'), findsOneWidget);
      expect(find.text('Sending…'), findsNothing);
      final CommentNode confirmed =
          container.read(commentTreeProvider).requireValue.roots.last;
      expect(confirmed.comment.id, isNot(startsWith('local-')),
          reason: 'reconciled to the server-assigned identity');
      expect(container.read(commentTreeProvider).requireValue.roots.length,
          rootsBefore + 1);
    });

    testWidgets('rapid double-tap on Post submits exactly once',
        (tester) async {
      final repo = quietRepo();
      addTearDown(repo.dispose);
      final container = await openSheet(tester, repo);
      final int rootsBefore =
          container.read(commentTreeProvider).requireValue.roots.length;

      await tester.enterText(
          find.byKey(const ValueKey('author-input')), 'Impatient');
      await tester.enterText(
          find.byKey(const ValueKey('message-input')), 'DOUBLE_TAP_PROBE');
      await tester.tap(find.text('Post'));
      // Second tap lands before any frame is pumped — the guard eats it.
      await tester.tap(find.text('Post'), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 10));
      await pumpMs(tester, 400);

      expect(find.text('DOUBLE_TAP_PROBE'), findsOneWidget);
      expect(container.read(commentTreeProvider).requireValue.roots.length,
          rootsBefore + 1,
          reason: 'exactly one root was created');
    });

    testWidgets('FAB is disabled while offline and recovers with '
        'connectivity', (tester) async {
      final repo = quietRepo();
      final connectivity = FakeConnectivityService();
      addTearDown(repo.dispose);
      addTearDown(connectivity.dispose);
      await tester
          .pumpWidget(buildApp(repo, connectivity: connectivity));
      await tester.pump(const Duration(milliseconds: 10));

      FloatingActionButton fab() => tester
          .widget<FloatingActionButton>(find.byType(FloatingActionButton));
      expect(fab().onPressed, isNotNull);

      connectivity.emit(false);
      await tester.pump();
      await tester.pump();
      expect(fab().onPressed, isNull,
          reason: 'no confirmation can come while offline');

      connectivity.emit(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10)); // reconnect delay
      expect(fab().onPressed, isNotNull);
    });
  });
}
