import 'dart:async';

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/comment_tree_engine.dart';
import '../models/comment.dart';
import '../models/comment_node.dart';
import '../repositories/comment_repository.dart';
import 'comment_repository_provider.dart';
import 'connectivity_provider.dart';

/// Immutable signal published by [CommentTreeNotifier].
///
/// Deliberately NOT a copy of the tree: the engine mutates nodes in place
/// (Phase 3's "never rebuild" invariant), so this state carries monotonic
/// counters that make each structural transaction observable, plus stable
/// references into the engine ([roots] is the engine's cached unmodifiable
/// view — the same object for the provider's lifetime).
///
/// Three change signals with distinct audiences (rebuild scoping):
///
/// * [revision]      — ANY change; drives fine-grained family providers.
/// * [rootsRevision] — the root LIST changed; the outer ListView's signal.
/// * per-branch counters (see `subtreeRevisionProvider`) — a specific root
///   thread changed internally; each thread watches only its own.
@immutable
class CommentTreeState {
  /// Creates a tree-state signal.
  const CommentTreeState({
    required this.revision,
    required this.rootsRevision,
    required this.roots,
    required this.nodeCount,
    this.liveError,
  });

  /// Monotonic counter for ANY change (structure, expansion, pending).
  final int revision;

  /// Monotonic counter for changes to the root list itself (root
  /// added/removed). NOT bumped by nested inserts or expansion.
  final int rootsRevision;

  /// The engine's live, unmodifiable root-node view (reference-stable).
  final List<CommentNode> roots;

  /// Total nodes currently indexed by the engine.
  final int nodeCount;

  /// Non-fatal live-feed error (the snapshot stays usable), or `null`.
  /// Fatal initial-load errors surface as [AsyncError] instead.
  final String? liveError;

  static const Object _unset = Object();

  /// Copy with [liveError] explicitly clearable via `liveError: null`.
  CommentTreeState copyWith({
    int? revision,
    int? rootsRevision,
    int? nodeCount,
    Object? liveError = _unset,
  }) {
    return CommentTreeState(
      revision: revision ?? this.revision,
      rootsRevision: rootsRevision ?? this.rootsRevision,
      roots: roots,
      nodeCount: nodeCount ?? this.nodeCount,
      liveError:
          identical(liveError, _unset) ? this.liveError : liveError as String?,
    );
  }

  @override
  bool operator ==(Object other) {
    // [roots] is excluded: it is the same live view reference on every
    // state this notifier ever publishes, so it carries no change signal.
    return other is CommentTreeState &&
        other.revision == revision &&
        other.rootsRevision == rootsRevision &&
        other.nodeCount == nodeCount &&
        other.liveError == liveError;
  }

  @override
  int get hashCode =>
      Object.hash(revision, rootsRevision, nodeCount, liveError);
}

/// Owns the [CommentTreeEngine] and is its ONLY writer (single-writer
/// principle): loads the snapshot, applies the live tail, and executes user
/// intents (reply, expand/collapse). Everything else in the app observes.
class CommentTreeNotifier extends AsyncNotifier<CommentTreeState> {
  // All reassigned fresh on every build() so a refresh/retry starts clean
  // regardless of whether Riverpod reuses this notifier instance.
  CommentTreeEngine _engine = CommentTreeEngine();
  StreamSubscription<Comment>? _subscription;
  StreamSubscription<bool>? _connectivitySubscription;

  /// Device connectivity as THIS notifier last observed it (optimistic
  /// before the first event). Owned here — not read from `isOnlineProvider`
  /// — see the comment on the subscription in [build].
  bool _deviceOnline = true;

  /// Per-root-thread change counters — the "affected branch only" signal.
  Map<String, int> _subtreeRevisions = <String, int>{};
  int _rootsRevision = 0;

  /// Ids of optimistic replies awaiting server confirmation.
  Set<String> _pendingIds = <String>{};
  int _localIdCounter = 0;

  @override
  Future<CommentTreeState> build() async {
    final CommentRepository repository = ref.watch(commentRepositoryProvider);

    // Rebuild hygiene: drop the previous generation's subscriptions and
    // tree before loading the new one.
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(_connectivitySubscription?.cancel());
    _connectivitySubscription = null;
    _engine = CommentTreeEngine();
    _subtreeRevisions = <String, int>{};
    _pendingIds = <String>{};
    _rootsRevision = 0;
    ref.onDispose(() {
      _subscription?.cancel();
      _connectivitySubscription?.cancel();
    });

    // 1. Snapshot (throws → AsyncError; Riverpod's retry/refresh re-runs us).
    final List<Comment> snapshot = await repository.fetchInitialComments();
    snapshot.forEach(_engine.insertComment);

    // 2. Live tail. Subscribed after the snapshot lands so the engine's
    //    out-of-order tolerance covers any overlap between the two.
    _subscription = repository.liveComments
        .listen(_onLiveComment, onError: _onLiveError);

    // 3. Device connectivity (Phase 12): pause the tail while offline —
    //    "disable updates" — and resume + auto-reconnect when back. The
    //    engine's idempotency absorbs anything re-delivered on reconnect.
    //
    //    Deliberately a RAW stream subscription (like the repo tail), NOT
    //    `ref.listen(isOnlineProvider)`: Riverpod 3 pauses providers that
    //    have no active listeners, and this notifier is often only `read`.
    //    Auto-reconnect is application-layer behavior — it must never
    //    depend on some widget happening to watch the connectivity
    //    provider chain. `isOnlineProvider` remains the UI-facing signal.
    _connectivitySubscription = ref
        .watch(connectivityServiceProvider)
        .onStatusChanged
        .listen(_onConnectivityChanged);

    return CommentTreeState(
      revision: 0,
      rootsRevision: 0,
      roots: _engine.getRoots(),
      nodeCount: _engine.nodeCount,
    );
  }

  // ---------------------------------------------------------------------
  // User intents
  // ---------------------------------------------------------------------

  /// Optimistic reply: appears in the tree IMMEDIATELY, is reconciled with
  /// the server-confirmed record, and rolls back on failure.
  ///
  /// Flow (each step O(1)/O(depth), one branch bump per step):
  /// 1. Insert a temporary `local-N` comment (parent auto-expands) and
  ///    mark it pending — the UI shows it this frame.
  /// 2. Send to the repository. The server assigns real identity.
  /// 3. On confirmation: remove the temp node, insert the confirmed one.
  ///    If the stream echo won the race, the insert deduplicates — either
  ///    ordering converges (engine idempotency).
  /// 4. On failure: remove the temp node and rethrow so the UI can offer
  ///    retry. The tree is exactly as before.
  Future<CommentNode> addReply({
    String? parentId,
    required String author,
    required String message,
  }) async {
    if (parentId != null && _pendingIds.contains(parentId)) {
      // Replying to an unconfirmed comment would be cascade-deleted by its
      // own reconciliation. The UI hides the affordance; this is defense.
      throw StateError('Cannot reply to a comment that is still sending');
    }
    if (!_deviceOnline) {
      // Fail fast BEFORE the optimistic insert: with no connectivity there
      // is no confirmation coming, so showing the reply would be a lie.
      // (The UI disables the affordance too; this is defense.)
      throw const RepositoryOfflineException(
          'addReply: device reports no connectivity');
    }
    final CommentRepository repository = ref.read(commentRepositoryProvider);

    // (1) Immediate local insert.
    final Comment temp = Comment(
      id: 'local-${_localIdCounter++}',
      parentId: parentId,
      author: author,
      message: message,
      createdAt: DateTime.now(),
    );
    final CommentNode tempNode = _engine.addReply(temp);
    _pendingIds.add(temp.id);
    // The affected branch is fixed for the whole flow: the parent's root
    // thread (or the root list, for top-level replies).
    final String? branchRootId =
        parentId == null ? null : _attachedRootIdOf(tempNode);
    _noteBranchChanged(branchRootId);
    _bump();

    try {
      // (2) Server round-trip.
      final Comment confirmed = await repository.addReply(
        parentId: parentId,
        author: author,
        message: message,
      );
      // (3) Reconcile temp → confirmed.
      _pendingIds.remove(temp.id);
      _engine.removeComment(temp.id);
      final CommentNode node = _engine.insertComment(confirmed);
      if (parentId != null) {
        _engine.expand(parentId); // keep the thread revealed
      }
      _noteBranchChanged(branchRootId);
      _bump();
      return node;
    } catch (_) {
      // (4) Rollback — the optimistic insert vanishes.
      _pendingIds.remove(temp.id);
      _engine.removeComment(temp.id);
      _noteBranchChanged(branchRootId);
      _bump();
      rethrow;
    }
  }

  /// Toggles the expansion of [id]; no-op (and no rebuild) if unknown.
  /// Bumps neither the roots nor any branch signal — expansion is a
  /// per-tile concern handled by `isExpandedProvider`.
  void toggleExpansion(String id) {
    final CommentNode? node = _engine.findNode(id);
    if (node == null) {
      return;
    }
    final bool changed =
        node.isExpanded ? _engine.collapse(id) : _engine.expand(id);
    if (changed) {
      _bump();
    }
  }

  /// Batch reveal for search (Phase 10): expands the ancestor chains of
  /// every match so highlights are visible. ONE revision bump for the whole
  /// batch; tiles whose expansion boolean didn't actually flip are dropped
  /// by value gating, so the cost is O(matches × depth) walks and exactly
  /// the newly-revealed rows rebuild.
  void revealMatches(Iterable<String> ids) {
    bool anyFound = false;
    for (final String id in ids) {
      anyFound = _engine.expandPathTo(id) || anyFound;
    }
    if (anyFound) {
      _bump();
    }
  }

  /// Asks the repository to re-establish live delivery (call when
  /// connectivity returns). Re-delivered duplicates are absorbed silently.
  Future<void> reconnect() async {
    await ref.read(commentRepositoryProvider).reconnect();
    if (!ref.mounted) {
      return; // disposed while the handshake was in flight
    }
    final CommentTreeState? current = state.value;
    if (current?.liveError != null) {
      state = AsyncData(current!.copyWith(liveError: null));
    }
  }

  /// Full re-sync: discards the tree and reloads the snapshot.
  Future<void> refresh() async {
    ref.invalidateSelf();
    await future;
  }

  // ---------------------------------------------------------------------
  // Engine reads (widgets/providers observe, never mutate)
  // ---------------------------------------------------------------------

  /// O(1) node lookup — see [CommentTreeEngine.findNode].
  CommentNode? findNode(String id) => _engine.findNode(id);

  /// Whether [id]'s children are shown. Unknown ids report `true` (the
  /// engine's default) so rows never flicker while a node materializes.
  bool isExpanded(String id) => _engine.findNode(id)?.isExpanded ?? true;

  /// Whether [id] is an optimistic reply still awaiting confirmation.
  bool isPending(String id) => _pendingIds.contains(id);

  /// Change counter for the root thread [rootId] — consumed by
  /// `subtreeRevisionProvider`.
  int subtreeRevisionOf(String rootId) => _subtreeRevisions[rootId] ?? 0;

  /// Case-insensitive search over the attached tree — engine passthrough
  /// consumed by `searchResultsProvider`.
  List<CommentNode> search(String query) => _engine.search(query);

  // ---------------------------------------------------------------------
  // Live tail
  // ---------------------------------------------------------------------

  void _onLiveComment(Comment comment) {
    // Duplicate suppression BEFORE any bump: re-deliveries (reconnect
    // catch-up, our own addReply echo) carry zero new information and must
    // cause zero rebuilds.
    if (_engine.findNode(comment.id) != null) {
      _engine.insertComment(comment); // idempotent no-op, keeps one path
      return;
    }
    final CommentNode node = _engine.insertComment(comment);
    if (comment.parentId == null) {
      _noteBranchChanged(null); // new root thread → root list changed
    } else {
      final String? rootId = _attachedRootIdOf(node);
      if (rootId != null) {
        _noteBranchChanged(rootId);
      }
      // else: parked child-before-parent — invisible, nothing to refresh.
      // Its branch is bumped when the parent arrives and adopts it.
    }
    _bump();
  }

  void _onConnectivityChanged(bool online) {
    if (online == _deviceOnline) {
      return;
    }
    _deviceOnline = online;
    if (online) {
      _subscription?.resume();
      unawaited(reconnect());
    } else {
      _subscription?.pause();
    }
  }

  void _onLiveError(Object error, StackTrace stackTrace) {
    if (!ref.mounted) {
      return;
    }
    final CommentTreeState? current = state.value;
    if (current == null) {
      return;
    }
    // Non-fatal: the snapshot remains browsable; the UI can offer reconnect.
    state = AsyncData(current.copyWith(liveError: error.toString()));
  }

  // ---------------------------------------------------------------------
  // Change-signal plumbing
  // ---------------------------------------------------------------------

  /// Root-ancestor id of an ATTACHED node, `null` if the node is parked or
  /// quarantined (invisible — nothing on screen can be affected). O(depth).
  String? _attachedRootIdOf(CommentNode node) {
    CommentNode current = node;
    while (current.parent != null) {
      current = current.parent!;
    }
    return current.comment.parentId == null ? current.comment.id : null;
  }

  /// Records WHERE a structural change happened: `null` means the root
  /// list itself changed; otherwise only [rootId]'s thread is dirty.
  void _noteBranchChanged(String? rootId) {
    if (rootId == null) {
      _rootsRevision++;
    } else {
      _subtreeRevisions[rootId] = (_subtreeRevisions[rootId] ?? 0) + 1;
    }
  }

  /// Publishes one revision increment for the transaction that just
  /// completed. Exactly one bump per transaction — never per node.
  void _bump() {
    if (!ref.mounted) {
      // A continuation (reply confirmation, rollback) landed after this
      // provider was disposed — the engine mutation is harmless garbage;
      // publishing would throw.
      return;
    }
    final CommentTreeState? current = state.value;
    if (current == null) {
      // Not ready yet: build() will publish a state reflecting the engine.
      return;
    }
    state = AsyncData(current.copyWith(
      revision: current.revision + 1,
      rootsRevision: _rootsRevision,
      nodeCount: _engine.nodeCount,
    ));
  }
}

/// The application-layer root: tree data, loading, and fatal errors as an
/// [AsyncValue], mutations via the notifier.
final commentTreeProvider =
    AsyncNotifierProvider<CommentTreeNotifier, CommentTreeState>(
        CommentTreeNotifier.new);

/// Per-row expansion flag.
///
/// Recomputes on every revision (an O(1) lookup) but notifies its row ONLY
/// when the boolean flips — toggling one node rebuilds one row, not the
/// list. `autoDispose` reclaims instances for scrolled-away rows.
final isExpandedProvider = Provider.autoDispose.family<bool, String>(
  (ref, String id) {
    ref.watch(commentTreeProvider); // revision-driven recompute
    return ref.read(commentTreeProvider.notifier).isExpanded(id);
  },
);

/// Per-row "optimistic reply awaiting confirmation" flag. Only tiles with
/// `local-` ids ever watch this (see CommentTile) — confirmed comments
/// never pay for it.
final isPendingProvider = Provider.autoDispose.family<bool, String>(
  (ref, String id) {
    ref.watch(commentTreeProvider);
    return ref.read(commentTreeProvider.notifier).isPending(id);
  },
);

/// Per-root-thread structural counter — THE "affected branch only" signal.
///
/// Each root item in the list watches exactly its own instance: a live
/// reply deep inside thread X notifies thread X's item and nobody else.
/// Value-equality gating means unrelated revision bumps are dropped.
final subtreeRevisionProvider = Provider.autoDispose.family<int, String>(
  (ref, String rootId) {
    ref.watch(commentTreeProvider);
    return ref.read(commentTreeProvider.notifier).subtreeRevisionOf(rootId);
  },
);
