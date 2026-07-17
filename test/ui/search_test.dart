import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nested_comments_tree/providers/comment_search_provider.dart';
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

/// Pumps app + initial load, seeds a searchable reply under the first
/// root, and returns (container, rootId).
Future<(ProviderContainer, String)> pumpSeededApp(
  WidgetTester tester,
  FakeCommentRepository repo, {
  required String message,
  String author = 'Probe',
}) async {
  await tester.pumpWidget(buildApp(repo));
  await tester.pump(const Duration(milliseconds: 10));
  final container = ProviderScope.containerOf(
      tester.element(find.byType(CommentsScreen)));
  final notifier = container.read(commentTreeProvider.notifier);
  final String rootId =
      container.read(commentTreeProvider).requireValue.roots.first.comment.id;
  final pending =
      notifier.addReply(parentId: rootId, author: author, message: message);
  await tester.pump(const Duration(milliseconds: 10));
  await pending;
  await tester.pump();
  return (container, rootId);
}

void main() {
  group('search (Phase 10)', () {
    testWidgets('typing is debounced: the query applies once, 300 ms after '
        'the LAST keystroke', (tester) async {
      final repo = makeRepo(count: 30);
      addTearDown(repo.dispose);
      final (container, _) = await pumpSeededApp(tester, repo,
          message: 'xylographic_token here');

      // Three keystrokes 100 ms apart: each one resets the debounce timer.
      for (final String partial in ['xy', 'xylo', 'xylographic_token']) {
        await tester.enterText(find.byType(TextField), partial);
        await tester.pump(const Duration(milliseconds: 100));
        expect(container.read(searchQueryProvider), '',
            reason: 'no settled query while still typing');
      }

      await pumpMs(tester, 350); // debounce window elapses once
      expect(container.read(searchQueryProvider), 'xylographic_token');
      expect(find.text('1 match'), findsOneWidget);
    });

    testWidgets('matches are highlighted with marked spans', (tester) async {
      final repo = makeRepo(count: 30);
      addTearDown(repo.dispose);
      await pumpSeededApp(tester, repo, message: 'quixotic_token appears');

      await tester.enterText(find.byType(TextField), 'QUIXOTIC_token');
      await pumpMs(tester, 400);

      // The matched message must contain a descendant span carrying the
      // highlight background (case-insensitive match). Note: Text.rich
      // wraps the provided span in an outer TextSpan, so we search the
      // span TREE rather than counting direct children.
      bool hasHighlightMark(InlineSpan root) {
        bool found = false;
        root.visitChildren((span) {
          if (span.style?.backgroundColor != null) {
            found = true;
            return false; // stop visiting
          }
          return true;
        });
        return found;
      }

      final bool highlighted =
          tester.widgetList<RichText>(find.byType(RichText)).any((rich) =>
              rich.text.toPlainText().contains('quixotic_token') &&
              hasHighlightMark(rich.text));
      expect(highlighted, isTrue);
    });

    testWidgets('author matches count too', (tester) async {
      final repo = makeRepo(count: 30);
      addTearDown(repo.dispose);
      await pumpSeededApp(tester, repo,
          message: 'plain content', author: 'Zanthor');

      await tester.enterText(find.byType(TextField), 'zanthor');
      await pumpMs(tester, 400);
      expect(find.text('1 match'), findsOneWidget);
    });

    testWidgets('a match buried in a collapsed thread is revealed '
        '(ancestor chain expands)', (tester) async {
      final repo = makeRepo(count: 30);
      addTearDown(repo.dispose);
      final (container, rootId) = await pumpSeededApp(tester, repo,
          message: 'buried_treasure_token');

      // Collapse the thread that contains the match.
      container.read(commentTreeProvider.notifier).toggleExpansion(rootId);
      await pumpMs(tester, 350);
      expect(find.text('buried_treasure_token'), findsNothing);

      await tester.enterText(find.byType(TextField), 'buried_treasure');
      await pumpMs(tester, 450); // debounce + reveal + expand animation
      expect(find.text('buried_treasure_token'), findsOneWidget,
          reason: 'searching must expand the ancestor chain of matches');
    });

    testWidgets('clearing the search removes highlights and count',
        (tester) async {
      final repo = makeRepo(count: 30);
      addTearDown(repo.dispose);
      final (container, _) = await pumpSeededApp(tester, repo,
          message: 'ephemeral_token');

      await tester.enterText(find.byType(TextField), 'ephemeral_token');
      await pumpMs(tester, 400);
      expect(find.text('1 match'), findsOneWidget);

      await tester.tap(find.byTooltip('Clear search'));
      await tester.pump();
      expect(container.read(searchQueryProvider), '');
      expect(find.text('1 match'), findsNothing);
    });
  });
}
