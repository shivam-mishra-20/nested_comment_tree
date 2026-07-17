import 'package:flutter_test/flutter_test.dart';
import 'package:nested_comments_tree/engine/comment_tree_engine.dart';
import 'package:nested_comments_tree/models/comment.dart';
import 'package:nested_comments_tree/repositories/comment_repository.dart';
import 'package:nested_comments_tree/repositories/fake_comment_repository.dart';

import '../support/test_utils.dart';

void main() {
  late FakeCommentRepository repo;

  setUp(() => repo = makeRepo());
  tearDown(() => repo.dispose());

  group('dataset generation', () {
    test('produces the configured count with multiple roots', () async {
      final comments = await repo.fetchInitialComments();
      expect(comments, hasLength(120));
      expect(comments.where((c) => c.parentId == null).length,
          greaterThanOrEqualTo(2));
      // Ids are unique (a duplicate here would silently mask engine bugs).
      expect(comments.map((c) => c.id).toSet(), hasLength(120));
    });

    test('contains genuinely deep reply chains', () async {
      final comments = await repo.fetchInitialComments();
      final byId = {for (final c in comments) c.id: c};
      int depthOf(Comment c) {
        int depth = 0;
        for (String? p = c.parentId; p != null; p = byId[p]!.parentId) {
          depth++;
        }
        return depth;
      }

      final int maxDepth = comments.map(depthOf).reduce((a, b) => a > b ? a : b);
      expect(maxDepth, greaterThanOrEqualTo(10),
          reason: 'deep nesting must be exercised by the dataset');
    });

    test('every non-root references a parent that exists in the dataset',
        () async {
      final comments = await repo.fetchInitialComments();
      final ids = comments.map((c) => c.id).toSet();
      for (final c in comments) {
        if (c.parentId != null) {
          expect(ids, contains(c.parentId));
        }
      }
    });

    test('children are always newer than their parents', () async {
      final comments = await repo.fetchInitialComments();
      final byId = {for (final c in comments) c.id: c};
      for (final c in comments) {
        final parent = byId[c.parentId];
        if (parent != null) {
          expect(c.createdAt.isAfter(parent.createdAt), isTrue);
        }
      }
    });
  });

  group('delivery order', () {
    test('is randomized: both parent-first and child-first pairs occur',
        () async {
      final comments = await repo.fetchInitialComments();
      final position = <String, int>{
        for (int i = 0; i < comments.length; i++) comments[i].id: i,
      };
      bool sawParentFirst = false;
      bool sawChildFirst = false;
      for (final c in comments) {
        final String? parentId = c.parentId;
        if (parentId == null) continue;
        if (position[parentId]! < position[c.id]!) {
          sawParentFirst = true;
        } else {
          sawChildFirst = true;
        }
      }
      expect(sawParentFirst, isTrue);
      expect(sawChildFirst, isTrue,
          reason: 'the assignment requires child-before-parent delivery');
    });

    test('is deterministic for the same seed', () async {
      final other = makeRepo(); // same default seed as `repo`
      addTearDown(other.dispose);
      final a = (await repo.fetchInitialComments()).map((c) => c.id).toList();
      final b = (await other.fetchInitialComments()).map((c) => c.id).toList();
      expect(a, equals(b));
    });
  });

  group('live feed', () {
    test('every push is (or becomes) consistent with server state', () async {
      await repo.fetchInitialComments();
      final events = <Comment>[];
      final sub = repo.liveComments.listen(events.add);
      addTearDown(sub.cancel);

      await waitFor(() => events.length >= 8);
      // Freeze what we've seen — the feed keeps flowing during the awaits
      // below, and later events may legitimately postdate the re-fetch.
      final List<Comment> seen = List.of(events);
      // Live rows become server state: a later snapshot contains every
      // pushed comment AND every referenced parent (delivery order may be
      // scrambled, server-side consistency never is).
      final laterIds =
          (await repo.fetchInitialComments()).map((c) => c.id).toSet();
      for (final c in seen) {
        expect(laterIds, contains(c.id));
        if (c.parentId != null) {
          expect(laterIds, contains(c.parentId));
        }
      }
    });

    test('emits child-before-parent pairs (Phase 9 out-of-order arrivals)',
        () async {
      final Set<String> known =
          (await repo.fetchInitialComments()).map((c) => c.id).toSet();
      bool sawChildBeforeParent = false;
      final sub = repo.liveComments.listen((c) {
        final String? parentId = c.parentId;
        if (parentId != null && !known.contains(parentId)) {
          // At the moment of arrival, this comment's parent has never been
          // delivered — exactly the parking-lot path the engine must take.
          sawChildBeforeParent = true;
        }
        known.add(c.id);
      });
      addTearDown(sub.cancel);

      await waitFor(() => sawChildBeforeParent);
    });

    test('emits deep replies (nesting depth ≥ 5)', () async {
      await repo.fetchInitialComments();
      final events = <Comment>[];
      final sub = repo.liveComments.listen(events.add);
      addTearDown(sub.cancel);
      await waitFor(() => events.length >= 20);

      // Compute depths against the authoritative server snapshot.
      final all = await repo.fetchInitialComments();
      final byId = {for (final c in all) c.id: c};
      int depthOf(String id) {
        int depth = 0;
        for (String? p = byId[id]!.parentId; p != null; p = byId[p]!.parentId) {
          depth++;
        }
        return depth;
      }

      final int deepest = List.of(events)
          .map((c) => depthOf(c.id))
          .reduce((a, b) => a > b ? a : b);
      expect(deepest, greaterThanOrEqualTo(5),
          reason: 'live traffic must exercise deep branches');
    });

    test('emits nothing while nobody listens (timer lifecycle)', () async {
      // No listener: wait several intervals, then subscribe and confirm the
      // first event arrives only after subscription (no buffered backlog).
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final events = <Comment>[];
      final sub = repo.liveComments.listen(events.add);
      addTearDown(sub.cancel);
      expect(events, isEmpty);
      await waitFor(() => events.isNotEmpty);
    });
  });

  group('addReply', () {
    test('assigns a server id, echoes on the stream', () async {
      final roots = (await repo.fetchInitialComments())
          .where((c) => c.parentId == null)
          .toList();
      final events = <Comment>[];
      final sub = repo.liveComments.listen(events.add);
      addTearDown(sub.cancel);

      final reply = await repo.addReply(
        parentId: roots.first.id,
        author: 'Tester',
        message: 'A reply from the test suite',
      );
      expect(reply.parentId, roots.first.id);
      expect(reply.author, 'Tester');
      // Echoed to all clients, including the author (duplicate by contract).
      await waitFor(() => events.any((c) => c.id == reply.id));
    });

    test('rejects an unknown parent (server 404 analogue)', () {
      expect(
        () => repo.addReply(parentId: 'ghost', author: 'x', message: 'y'),
        throwsArgumentError,
      );
    });

    test('replies are included in subsequent snapshots', () async {
      // No parentId → a new top-level comment.
      final reply = await repo.addReply(author: 'x', message: 'y');
      final snapshot = await repo.fetchInitialComments();
      expect(snapshot.map((c) => c.id), contains(reply.id));
    });
  });

  group('connection loss & reconnect', () {
    test('requests fail typed while offline', () async {
      repo.simulateConnectionLoss();
      expect(repo.fetchInitialComments(),
          throwsA(isA<RepositoryOfflineException>()));
      expect(repo.addReply(author: 'x', message: 'y'),
          throwsA(isA<RepositoryOfflineException>()));
    });

    test('live feed is silent while offline', () async {
      final events = <Comment>[];
      final sub = repo.liveComments.listen(events.add);
      addTearDown(sub.cancel);
      await waitFor(() => events.length >= 2);

      repo.simulateConnectionLoss();
      final int frozenAt = events.length;
      // 5× the max live interval: emphatically longer than any timer.
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(events.length, frozenAt);
    });

    test('reconnect re-delivers the recent buffer (at-least-once), then '
        'resumes fresh pushes', () async {
      final events = <Comment>[];
      final sub = repo.liveComments.listen(events.add);
      addTearDown(sub.cancel);
      await waitFor(() => events.length >= 3);

      repo.simulateConnectionLoss();
      final int frozenAt = events.length;
      await repo.reconnect();
      // Redelivery is synchronous on reconnect; events arrive via the
      // stream's async delivery — wait for them.
      final int redelivered = frozenAt < 4 ? frozenAt : 4; // buffer size 4
      await waitFor(() => events.length >= frozenAt + redelivered);

      // The redelivered records are byte-for-byte the most recent pushes —
      // i.e. genuine duplicates, exactly what the engine must tolerate.
      final beforeIds = events
          .sublist(frozenAt - redelivered, frozenAt)
          .map((c) => c.id)
          .toList();
      final afterIds = events
          .sublist(frozenAt, frozenAt + redelivered)
          .map((c) => c.id)
          .toList();
      expect(afterIds, equals(beforeIds));

      // And the feed is alive again: a brand-new push eventually arrives.
      await waitFor(() =>
          events.map((c) => c.id).toSet().length > frozenAt);
      expect(repo.isConnected, isTrue);
    });
  });

  group('integration: repository feeding the Phase 3 engine', () {
    test('random-order snapshot + live tail + duplicate echoes converge to '
        'a consistent tree', () async {
      final engine = CommentTreeEngine();

      // 1. Snapshot in randomized order — engine must fully converge.
      final snapshot = await repo.fetchInitialComments();
      snapshot.forEach(engine.insertComment);
      expect(engine.nodeCount, 120);
      expect(engine.orphanCount, 0);

      // 2. Live tail wired straight into the engine.
      final events = <Comment>[];
      final sub = repo.liveComments.listen((c) {
        events.add(c);
        engine.insertComment(c);
      });
      addTearDown(sub.cancel);

      // 3. A user reply: inserted from the return value AND echoed on the
      //    stream — the engine must count it exactly once.
      final reply = await repo.addReply(
        parentId: snapshot.first.id,
        author: 'Tester',
        message: 'integration reply',
      );
      engine.insertComment(reply);
      await waitFor(() => events.any((c) => c.id == reply.id));

      // 4. Let live traffic flow (including out-of-order pairs), then stop
      //    the feed and audit a FROZEN engine — the orphan condition is
      //    part of the wait because a pair is momentarily parked between
      //    its child and parent deliveries.
      await waitFor(() => events.length >= 5 && engine.orphanCount == 0);
      await sub.cancel();
      final int uniqueLiveIds = events.map((c) => c.id).toSet().length;
      expect(engine.nodeCount, 120 + uniqueLiveIds);
      expect(engine.orphanCount, 0,
          reason: 'every parked child was adopted');
    });
  });
}
