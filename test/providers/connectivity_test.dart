import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nested_comments_tree/providers/comment_tree_provider.dart';
import 'package:nested_comments_tree/providers/connectivity_provider.dart';
import 'package:nested_comments_tree/repositories/comment_repository.dart';
import 'package:nested_comments_tree/repositories/fake_comment_repository.dart';

import '../support/fake_connectivity.dart';
import '../support/test_utils.dart';

Future<void> flushProviders() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeCommentRepository repo;
  late FakeConnectivityService connectivity;

  setUp(() {
    repo = makeRepo();
    connectivity = FakeConnectivityService();
  });
  tearDown(() async {
    await repo.dispose();
    await connectivity.dispose();
  });

  ProviderContainer makeContainer() {
    final container = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: testOverrides(repo, connectivity: connectivity),
    );
    addTearDown(container.dispose);
    return container;
  }

  group('connectivity (Phase 12)', () {
    test('isOnline is optimistic before any event', () {
      final container = makeContainer();
      expect(container.read(isOnlineProvider), isTrue);
    });

    test('device-offline PAUSES live updates; restore resumes them and '
        'preserves tree state', () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);
      final String rootId = container
          .read(commentTreeProvider)
          .requireValue
          .roots
          .first
          .comment
          .id;
      notifier.toggleExpansion(rootId); // state that must survive

      // Note: the fake repo keeps emitting (it is in-process) — which is
      // exactly what lets us isolate the PAUSE: no events may be applied.
      // The notifier reacts via its own RAW stream subscription (broadcast
      // delivery = one microtask), so a single flush is deterministic.
      // `isOnlineProvider` is deliberately NOT asserted here: it is the
      // UI-facing signal and only live while widgets watch it — covered by
      // the connectivity widget test.
      connectivity.emit(false);
      await flushProviders();
      final int frozen = container.read(commentTreeProvider).value!.nodeCount;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(container.read(commentTreeProvider).value!.nodeCount, frozen,
          reason: 'updates disabled while offline');

      connectivity.emit(true);
      await flushProviders();
      await waitFor(() =>
          container.read(commentTreeProvider).value!.nodeCount > frozen);
      expect(notifier.isExpanded(rootId), isFalse,
          reason: 'state restoration: expansion survived the outage');
    });

    test('device restore AUTO-RECONNECTS a dropped repository connection',
        () async {
      final container = makeContainer();
      await container.read(commentTreeProvider.future);

      repo.simulateConnectionLoss();
      connectivity.emit(false);
      await flushProviders();
      expect(repo.isConnected, isFalse);

      connectivity.emit(true);
      await flushProviders();
      await waitFor(() => repo.isConnected,
          timeout: const Duration(seconds: 2));
    });

    test('addReply fails fast while offline — no optimistic insert to roll '
        'back', () async {
      final container = makeContainer();
      final notifier = container.read(commentTreeProvider.notifier);
      await container.read(commentTreeProvider.future);

      connectivity.emit(false);
      await flushProviders();
      final int before = container.read(commentTreeProvider).value!.nodeCount;

      final future = notifier.addReply(author: 'You', message: 'nope');
      expect(container.read(commentTreeProvider).value!.nodeCount, before,
          reason: 'guard runs BEFORE the optimistic insert');
      await expectLater(future, throwsA(isA<RepositoryOfflineException>()));
    });
  });
}
