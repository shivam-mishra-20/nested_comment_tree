import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nested_comments_tree/models/comment_node.dart';
import 'package:nested_comments_tree/providers/comment_tree_provider.dart';
import 'package:nested_comments_tree/repositories/comment_repository.dart';
import 'package:nested_comments_tree/repositories/fake_comment_repository.dart';

import '../support/test_utils.dart';

Future<void> flushProviders() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeCommentRepository repo;

  setUp(() => repo = makeRepo());
  tearDown(() => repo.dispose());

  ProviderContainer makeContainer() {
    final container = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: testOverrides(repo),
    );
    addTearDown(container.dispose);
    return container;
  }

  group('optimistic replies (Phase 8)', () {
    test('appear IMMEDIATELY with a local id + pending flag, then reconcile '
        'to the server identity', () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);
      final String parentId =
          container.read(commentTreeProvider).requireValue.roots.first
              .comment.id;
      final int before =
          container.read(commentTreeProvider).requireValue.nodeCount;

      // Do NOT await: everything before the network hop is synchronous.
      final Future<CommentNode> pending = notifier.addReply(
          parentId: parentId, author: 'You', message: 'OPTIMISTIC_TOKEN');

      final CommentNode parent = notifier.findNode(parentId)!;
      final CommentNode temp = parent.children.last;
      expect(temp.comment.id, startsWith('local-'),
          reason: 'inserted before the server assigned identity');
      expect(temp.comment.message, 'OPTIMISTIC_TOKEN');
      expect(notifier.isPending(temp.comment.id), isTrue);
      expect(container.read(commentTreeProvider).value!.nodeCount,
          before + 1,
          reason: 'visible this frame — immediate insertion');

      // Server confirms: temp is reconciled away, identity becomes real.
      final CommentNode confirmed = await pending;
      expect(confirmed.comment.id, isNot(startsWith('local-')));
      expect(notifier.findNode(temp.comment.id), isNull);
      expect(notifier.findNode(confirmed.comment.id), same(confirmed));
      expect(notifier.isPending(confirmed.comment.id), isFalse);
      expect(container.read(commentTreeProvider).value!.nodeCount,
          before + 1,
          reason: 'reconciliation is net-zero: no duplicates');
    });

    test('roll back completely on failure — the tree is exactly as before',
        () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);
      final int before =
          container.read(commentTreeProvider).requireValue.nodeCount;
      final int rootsBefore =
          container.read(commentTreeProvider).requireValue.roots.length;

      repo.simulateConnectionLoss();
      final Future<CommentNode> doomed =
          notifier.addReply(author: 'You', message: 'DOOMED');
      // Optimistically present as a new root…
      expect(container.read(commentTreeProvider).value!.nodeCount,
          before + 1);
      expect(
          container.read(commentTreeProvider).requireValue.roots.last
              .comment.id,
          startsWith('local-'));

      await expectLater(doomed, throwsA(isA<RepositoryOfflineException>()));
      // …and completely gone after the rollback.
      expect(container.read(commentTreeProvider).value!.nodeCount, before);
      expect(container.read(commentTreeProvider).requireValue.roots.length,
          rootsBefore);
    });

    test('replying to a still-pending comment is rejected', () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);
      final String parentId =
          container.read(commentTreeProvider).requireValue.roots.first
              .comment.id;

      final pending = notifier.addReply(
          parentId: parentId, author: 'You', message: 'first');
      final String tempId =
          notifier.findNode(parentId)!.children.last.comment.id;
      expect(
        () => notifier.addReply(
            parentId: tempId, author: 'You', message: 'nested'),
        throwsStateError,
        reason: 'reconciliation would cascade-delete the nested reply',
      );
      await pending; // let the flow finish cleanly
    });
  });

  group('affected branch only (Phases 8+9)', () {
    test('BRANCH PROOF: a nested reply bumps ONLY its own root thread; '
        'the roots signal and other threads stay silent', () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);
      final roots = container.read(commentTreeProvider).requireValue.roots;
      final String a = roots[0].comment.id;
      final String b = roots[1].comment.id;

      int aNotifications = 0;
      int bNotifications = 0;
      int rootsNotifications = 0;
      container.listen(subtreeRevisionProvider(a), (_, _) {
        aNotifications++;
      });
      container.listen(subtreeRevisionProvider(b), (_, _) {
        bNotifications++;
      });
      container.listen(
        commentTreeProvider.select((s) => s.value?.rootsRevision),
        (_, _) => rootsNotifications++,
      );

      await notifier.addReply(
          parentId: a, author: 'You', message: 'branch probe');
      await flushProviders();

      expect(aNotifications, greaterThan(0), reason: 'A\'s thread changed');
      expect(bNotifications, 0, reason: 'B\'s thread must not be notified');
      expect(rootsNotifications, 0,
          reason: 'nested replies never touch the root-list signal');
    });

    test('BRANCH PROOF: a new top-level comment bumps the roots signal and '
        'no per-thread signal', () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);
      final String a = container
          .read(commentTreeProvider)
          .requireValue
          .roots
          .first
          .comment
          .id;

      int aNotifications = 0;
      int rootsNotifications = 0;
      container.listen(subtreeRevisionProvider(a), (_, _) {
        aNotifications++;
      });
      container.listen(
        commentTreeProvider.select((s) => s.value?.rootsRevision),
        (_, _) => rootsNotifications++,
      );

      await notifier.addReply(author: 'You', message: 'new thread');
      await flushProviders();

      expect(rootsNotifications, greaterThan(0));
      expect(aNotifications, 0);
    });

    test('expansion toggles bump neither structural signal', () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);
      final String a = container
          .read(commentTreeProvider)
          .requireValue
          .roots
          .first
          .comment
          .id;

      int aNotifications = 0;
      int rootsNotifications = 0;
      container.listen(subtreeRevisionProvider(a), (_, _) {
        aNotifications++;
      });
      container.listen(
        commentTreeProvider.select((s) => s.value?.rootsRevision),
        (_, _) => rootsNotifications++,
      );

      notifier.toggleExpansion(a);
      await flushProviders();
      notifier.toggleExpansion(a);
      await flushProviders();

      expect(aNotifications, 0,
          reason: 'expansion is a per-tile concern, not a structural one');
      expect(rootsNotifications, 0);
    });
  });
}
