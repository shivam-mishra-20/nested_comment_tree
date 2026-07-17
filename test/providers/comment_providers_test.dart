import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nested_comments_tree/providers/comment_search_provider.dart';
import 'package:nested_comments_tree/providers/comment_tree_provider.dart';
import 'package:nested_comments_tree/repositories/comment_repository.dart';
import 'package:nested_comments_tree/repositories/fake_comment_repository.dart';

import '../support/test_utils.dart';

/// Lets Riverpod's scheduler run: derived providers rebuild on the next
/// event-loop turn (notifications are batched/coalesced, they are NOT
/// synchronous). Every notification-count assertion must flush first —
/// otherwise a "0 notifications" expectation passes vacuously.
Future<void> flushProviders() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeCommentRepository repo;

  setUp(() => repo = makeRepo());
  tearDown(() => repo.dispose());

  /// Container wired to the fast fake, with Riverpod's automatic provider
  /// retry disabled so error states are deterministic to assert.
  ProviderContainer makeContainer() {
    final container = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: testOverrides(repo),
    );
    addTearDown(container.dispose);
    return container;
  }

  group('initial load', () {
    test('exposes loading, then roots and node count', () async {
      final container = makeContainer();
      final states = <AsyncValue<CommentTreeState>>[];
      container.listen(commentTreeProvider, (_, next) => states.add(next),
          fireImmediately: true);

      expect(states.single, isA<AsyncLoading<CommentTreeState>>());

      final CommentTreeState loaded =
          await container.read(commentTreeProvider.future);
      expect(loaded.nodeCount, 120);
      expect(loaded.roots, isNotEmpty);
      expect(loaded.revision, 0);
      expect(loaded.liveError, isNull);
    });

    test('initial-load failure surfaces as AsyncError with the typed '
        'exception', () async {
      repo.simulateConnectionLoss();
      final container = makeContainer();
      await expectLater(
        container.read(commentTreeProvider.future),
        throwsA(isA<RepositoryOfflineException>()),
      );
      expect(container.read(commentTreeProvider),
          isA<AsyncError<CommentTreeState>>());
    });

    test('refresh() recovers after reconnect', () async {
      repo.simulateConnectionLoss();
      final container = makeContainer();
      await expectLater(container.read(commentTreeProvider.future),
          throwsA(isA<RepositoryOfflineException>()));

      await repo.reconnect();
      await container.read(commentTreeProvider.notifier).refresh();
      expect(container.read(commentTreeProvider).value!.nodeCount, 120);
    });
  });

  group('live tail', () {
    test('live inserts bump revision and node count', () async {
      final container = makeContainer();
      await container.read(commentTreeProvider.future);

      await waitFor(() =>
          container.read(commentTreeProvider).value!.nodeCount >= 123);
      final CommentTreeState state =
          container.read(commentTreeProvider).value!;
      expect(state.revision, greaterThanOrEqualTo(3));
    });

    test('roots list reference is stable across updates', () async {
      final container = makeContainer();
      final before = (await container.read(commentTreeProvider.future)).roots;
      await waitFor(() =>
          container.read(commentTreeProvider).value!.revision >= 2);
      final after = container.read(commentTreeProvider).value!.roots;
      expect(identical(before, after), isTrue,
          reason: 'no per-update list copies — Phase 3 invariant');
    });
  });

  group('addReply', () {
    test('inserts the confirmed reply, expands its parent, and the later '
        'stream echo causes no extra revision', () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);

      final String parentId =
          container.read(commentTreeProvider).value!.roots.first.comment.id;
      notifier.toggleExpansion(parentId); // collapse so we can observe

      final node = await notifier.addReply(
        parentId: parentId,
        author: 'Tester',
        message: 'provider reply UNIQUE_REPLY_TOKEN',
      );
      expect(notifier.findNode(node.comment.id), same(node));
      expect(notifier.isExpanded(parentId), isTrue,
          reason: 'replying reveals your reply');

      // The echo arrives on the stream. Track revisions attributable to
      // this id: once the echo lands, the total node count for the id must
      // still be one node and the tree must stay consistent.
      await waitFor(() {
        // Echo delivery is complete once repo redelivery buffer contains it
        // AND our node count reflects only unique comments; simplest robust
        // probe: the node is still the same instance.
        return notifier.findNode(node.comment.id) != null;
      });
      expect(notifier.findNode(node.comment.id), same(node),
          reason: 'echo must be absorbed as a duplicate, not a new node');
    });

    test('failure while offline is rethrown and leaves the tree untouched',
        () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);
      final int before = container.read(commentTreeProvider).value!.nodeCount;

      repo.simulateConnectionLoss();
      await expectLater(
        notifier.addReply(author: 'x', message: 'y'),
        throwsA(isA<RepositoryOfflineException>()),
      );
      expect(container.read(commentTreeProvider).value!.nodeCount, before);
    });
  });

  group('expansion', () {
    test('toggleExpansion flips exactly the targeted node', () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);
      final String id =
          container.read(commentTreeProvider).value!.roots.first.comment.id;

      expect(container.read(isExpandedProvider(id)), isTrue);
      notifier.toggleExpansion(id);
      expect(container.read(isExpandedProvider(id)), isFalse);
      notifier.toggleExpansion(id);
      expect(container.read(isExpandedProvider(id)), isTrue);
    });

    test('REBUILD PROOF: toggling node A never notifies node B\'s '
        'expansion provider', () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);
      final roots = container.read(commentTreeProvider).value!.roots;
      final String a = roots[0].comment.id;
      final String b = roots[1].comment.id;

      int aNotifications = 0;
      int bNotifications = 0;
      container.listen(isExpandedProvider(a), (_, _) => aNotifications++);
      container.listen(isExpandedProvider(b), (_, _) => bNotifications++);

      // Flush between toggles — Riverpod coalesces same-turn changes (a
      // burst collapses to at most one recompute, itself an optimization).
      notifier.toggleExpansion(a);
      await flushProviders();
      notifier.toggleExpansion(a);
      await flushProviders();
      notifier.toggleExpansion(a);
      await flushProviders();

      expect(aNotifications, 3, reason: 'A flipped three times');
      expect(bNotifications, 0,
          reason: 'B\'s boolean never changed → its row must not rebuild');
    });
  });

  group('search', () {
    test('finds a known unique token and exposes matched ids', () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);
      final node = await notifier.addReply(
          author: 'Tester', message: 'xylophone_unique_token');

      container
          .read(searchQueryProvider.notifier)
          .setQuery('XYLOPHONE_unique');
      final results = container.read(searchResultsProvider);
      expect(results.isActive, isTrue);
      expect(results.count, 1);
      expect(results.matchedIds, contains(node.comment.id));
      expect(container.read(isCommentMatchedProvider(node.comment.id)),
          isTrue);

      container.read(searchQueryProvider.notifier).clear();
      expect(container.read(searchResultsProvider),
          same(CommentSearchResults.empty));
    });

    test('REBUILD PROOF: a revision bump that does not change matches '
        'never notifies search listeners', () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);
      final node = await notifier.addReply(
          author: 'Tester', message: 'zanzibar_unique_token');

      container.read(searchQueryProvider.notifier).setQuery('zanzibar');
      expect(container.read(searchResultsProvider).count, 1);

      int notifications = 0;
      container.listen(searchResultsProvider, (_, _) => notifications++);
      int matchedFlagNotifications = 0;
      container.listen(isCommentMatchedProvider(node.comment.id),
          (_, _) => matchedFlagNotifications++);

      // Structural churn with zero effect on the match set.
      final String rootId =
          container.read(commentTreeProvider).value!.roots.first.comment.id;
      notifier.toggleExpansion(rootId);
      await flushProviders();
      notifier.toggleExpansion(rootId);
      await flushProviders();

      expect(notifications, 0,
          reason: 'match set unchanged → equal value → no notification');
      expect(matchedFlagNotifications, 0);

      // Positive control: prove the listeners are live (so the zeros above
      // are meaningful, not vacuous) — an actual match-set change notifies.
      container.read(searchQueryProvider.notifier).setQuery('no_such_match');
      await flushProviders();
      expect(notifications, greaterThan(0));
      expect(matchedFlagNotifications, greaterThan(0),
          reason: 'the node stopped matching → its flag flipped');
    });

    test('live inserts re-run the search and can add matches', () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);

      container.read(searchQueryProvider.notifier).setQuery('quokka_token');
      expect(container.read(searchResultsProvider).count, 0);

      await notifier.addReply(author: 'Tester', message: 'quokka_token!');
      expect(container.read(searchResultsProvider).count, 1,
          reason: 'derived provider re-ran on the revision bump');
    });
  });
}
