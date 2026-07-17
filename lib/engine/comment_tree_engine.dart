import 'dart:collection';

import '../models/comment.dart';
import '../models/comment_node.dart';

/// In-memory graph synchronization engine for the nested comment tree.
///
/// Consumes a stream of flat [Comment] records arriving in **arbitrary
/// order** (parent after child, child after parent, duplicates, deletions)
/// and maintains a live, always-consistent tree of [CommentNode]s using
/// **incremental mutations only** — the tree is never rebuilt.
///
/// ## Data structures
///
/// * [_nodes] — primary index, `id → node`. Gives O(1) lookup, O(1)
///   duplicate detection and O(1) parent resolution at insertion time.
/// * [_waitingChildren] — the "parking lot", `missingParentId → orphans`.
///   Children that arrive before their parent are parked here, keyed by the
///   id of the parent they are waiting for. When that parent finally
///   arrives, its entire brood is adopted with a single map lookup.
/// * [_rootNodes] — top-level comments in arrival order; the render entry
///   point.
///
/// ## Invariants (hold after every public operation)
///
/// 1. Every node is indexed in [_nodes] exactly once (no duplicates).
/// 2. A node is in exactly one structural state:
///    attached (reachable from [_rootNodes]), parked (in
///    [_waitingChildren]), or quarantined (corrupt cyclic data — indexed
///    but deliberately unattached, see [attachWaitingChildren]).
/// 3. `child.parent.children.contains(child)` for every attached child —
///    parent/child links are always wired in both directions or neither.
/// 4. The attached tree is acyclic.
///
/// ## Complexity
///
/// | operation           | time                                    |
/// |---------------------|-----------------------------------------|
/// | [insertComment]     | O(1) amortized                          |
/// | [findNode]          | O(1)                                    |
/// | [updateComment]     | O(1)                                    |
/// | [expand]/[collapse] | O(1)                                    |
/// | [removeComment]     | O(subtree size + sibling count)         |
/// | [search]            | O(n · query length)                     |
///
/// This class is deliberately framework-free (pure Dart) and performs no
/// change notification — the application layer wraps it and decides when
/// to notify listeners. Single responsibility: structural consistency.
class CommentTreeEngine {
  /// Primary index: comment id → its node. See class docs.
  final Map<String, CommentNode> _nodes = <String, CommentNode>{};

  /// Parking lot: id of a parent that has NOT arrived yet → the children
  /// already waiting for it, in arrival order. An entry exists only while
  /// the parent is missing; it is consumed atomically on the parent's
  /// arrival (see [attachWaitingChildren]) or purged on deletion.
  final Map<String, List<CommentNode>> _waitingChildren =
      <String, List<CommentNode>>{};

  /// Top-level comments in arrival order.
  final List<CommentNode> _rootNodes = <CommentNode>[];

  /// Cached unmodifiable *view* over [_rootNodes]. A view, not a copy:
  /// callers always observe the live list, and repeated [getRoots] calls
  /// allocate nothing.
  late final List<CommentNode> _rootsView =
      UnmodifiableListView<CommentNode>(_rootNodes);

  // ---------------------------------------------------------------------
  // Reads
  // ---------------------------------------------------------------------

  /// The top-level comments in arrival order, as an unmodifiable view.
  List<CommentNode> getRoots() => _rootsView;

  /// O(1) lookup of the node for [id], or `null` if unknown.
  ///
  /// Note: a non-null result may still be parked/quarantined (not yet part
  /// of the visible tree) — see class invariant 2.
  CommentNode? findNode(String id) => _nodes[id];

  /// Total number of indexed nodes (attached + parked + quarantined).
  int get nodeCount => _nodes.length;

  /// Number of nodes currently parked waiting for a parent. Diagnostic:
  /// on a healthy, fully-delivered dataset this converges to 0.
  int get orphanCount =>
      _waitingChildren.values.fold(0, (sum, list) => sum + list.length);

  // ---------------------------------------------------------------------
  // Insertion — the heart of the engine
  // ---------------------------------------------------------------------

  /// Inserts [comment] into the tree, tolerating any arrival order.
  ///
  /// Algorithm:
  /// 1. Reject corrupt self-referencing records (`id == parentId`) — such
  ///    a record would otherwise park itself waiting for itself, forever.
  /// 2. Idempotency: if the id is already indexed, return the existing
  ///    node untouched. Live feeds re-deliver records; a re-delivery must
  ///    never clobber local state (expansion, applied edits). Explicit
  ///    edits go through [updateComment].
  /// 3. Create + index the node — O(1).
  /// 4. Link it structurally — O(1) in all three cases:
  ///    a. no parentId            → root, appended to [_rootNodes];
  ///    b. parent already indexed → wired parent ⇄ child immediately;
  ///    c. parent not yet arrived → parked under the missing parent's id.
  ///       The node stays invisible (not a root) until adopted, so the UI
  ///       never shows it in a temporarily-wrong position.
  /// 5. Adopt any children that were already parked waiting for THIS id
  ///    ([attachWaitingChildren]). Each node in the stream is parked at
  ///    most once and adopted at most once, so adoption is O(1) amortized
  ///    per node regardless of how out-of-order the stream is.
  ///
  /// Returns the node for [comment.id] (existing one on duplicates).
  CommentNode insertComment(Comment comment) {
    assert(comment.id.isNotEmpty, 'comment.id must be a non-empty id');

    // (1) A self-parenting record can never be attached and would deadlock
    // the parking lot. This is corrupt data — fail fast so the layer above
    // (repository) can decide to drop/log it.
    if (comment.parentId == comment.id) {
      throw ArgumentError.value(
        comment.id,
        'comment',
        'A comment cannot be its own parent',
      );
    }

    // (2) Idempotent duplicate handling.
    final CommentNode? existing = _nodes[comment.id];
    if (existing != null) {
      return existing;
    }

    // (3) Create and index.
    final CommentNode node = CommentNode(comment: comment);
    _nodes[comment.id] = node;

    // (4) Structural linking.
    final String? parentId = comment.parentId;
    if (parentId == null) {
      _rootNodes.add(node); // (4a) top-level comment.
    } else {
      final CommentNode? parent = _nodes[parentId];
      if (parent != null) {
        _link(parent, node); // (4b) parent already here.
      } else {
        // (4c) Parent hasn't arrived yet — park until it does.
        _waitingChildren
            .putIfAbsent(parentId, () => <CommentNode>[])
            .add(node);
      }
    }

    // (5) This node may itself be the long-awaited parent of earlier
    // arrivals — adopt them now.
    attachWaitingChildren(node);
    return node;
  }

  /// Inserts a user-authored reply.
  ///
  /// Semantically stricter than [insertComment]: a user replies to a
  /// comment that is on screen, so the parent MUST already exist — an
  /// unknown parent here is a programming error, not an ordering artifact.
  /// The parent is auto-expanded so the new reply is immediately visible.
  ///
  /// Structural work is delegated to [insertComment] (DRY — one linking
  /// algorithm in the whole engine).
  CommentNode addReply(Comment reply) {
    final String? parentId = reply.parentId;
    if (parentId != null) {
      final CommentNode? parent = _nodes[parentId];
      if (parent == null) {
        throw StateError(
          'addReply: parent "$parentId" is not in the tree. '
          'Out-of-order feed records must use insertComment().',
        );
      }
      // Product rule: replying reveals your reply.
      parent.isExpanded = true;
    }
    return insertComment(reply);
  }

  /// Adopts every node parked waiting for [parent]'s id.
  ///
  /// Called automatically by [insertComment]; public because it is part of
  /// the engine's specified surface and useful in tests.
  ///
  /// Cycle guard: with a parking lot, a corrupt record set can construct a
  /// cycle in as few as three records (A waits for B; B arrives claiming a
  /// descendant of A as its parent; adopting A under B closes the loop).
  /// Before wiring, we walk [parent]'s ancestor chain (O(depth)); if the
  /// orphan appears there, adoption would create a cycle, so the orphan is
  /// left **quarantined** — indexed but unattached — rather than
  /// corrupting the visible tree or looping traversals forever. The real
  /// fix for such data belongs server-side; the engine's job is to never
  /// render a lie.
  void attachWaitingChildren(CommentNode parent) {
    // Atomically consume the parking-lot entry for this id (if any).
    final List<CommentNode>? waiting =
        _waitingChildren.remove(parent.comment.id);
    if (waiting == null) {
      return;
    }
    for (final CommentNode orphan in waiting) {
      if (_isSelfOrAncestorOf(orphan, parent)) {
        // Corrupt cyclic data — quarantine (skip) this orphan.
        continue;
      }
      _link(parent, orphan);
    }
  }

  // ---------------------------------------------------------------------
  // Mutation
  // ---------------------------------------------------------------------

  /// Applies an edit to the comment with [id] **in place**.
  ///
  /// The node object, its position, its children and its expansion state
  /// are all preserved — only the immutable [Comment] payload is swapped
  /// for a new value. Identity ([Comment.id]) and structure
  /// ([Comment.parentId]) are deliberately not editable: re-parenting is
  /// modeled as remove + insert, keeping this operation trivially O(1).
  ///
  /// Returns the updated node, or `null` if [id] is unknown.
  CommentNode? updateComment(String id, {String? author, String? message}) {
    final CommentNode? node = _nodes[id];
    if (node == null) {
      return null;
    }
    node.comment = node.comment.copyWith(author: author, message: message);
    return node;
  }

  /// Removes the comment with [id] **and its entire subtree**.
  ///
  /// Subtree removal (rather than re-parenting grandchildren) matches
  /// mainstream comment systems; "[deleted]" tombstones are a policy the
  /// repository layer can implement via [updateComment] instead.
  ///
  /// Handles every structural state:
  /// * attached  — unlinked from its parent's children (or from roots);
  /// * parked    — removed from its parking-lot entry;
  /// * not-yet-arrived — children already parked under [id] are purged so
  ///   they cannot leak while waiting for a parent that will never come.
  ///
  /// The cascade also purges parking-lot entries keyed by every removed
  /// descendant, for the same reason.
  ///
  /// Returns `true` if any state changed. O(subtree + sibling count).
  bool removeComment(String id) {
    final CommentNode? node = _nodes[id];

    if (node == null) {
      // The comment itself never arrived — but children may already be
      // parked waiting for it. A deletion means they are unreachable
      // forever; purge them and their subtrees.
      final List<CommentNode>? waiting = _waitingChildren.remove(id);
      if (waiting == null) {
        return false;
      }
      for (final CommentNode orphan in waiting) {
        _unindexSubtree(orphan);
      }
      return true;
    }

    // Detach the node from whichever container currently holds it.
    final CommentNode? parent = node.parent;
    if (parent != null) {
      parent.children.remove(node); // O(sibling count)
      node.parent = null;
    } else if (!_rootNodes.remove(node)) {
      // Not attached and not a root → it is parked (or quarantined).
      // If parked, remove it from its parking-lot entry.
      final String? waitingFor = node.comment.parentId;
      if (waitingFor != null) {
        final List<CommentNode>? bucket = _waitingChildren[waitingFor];
        bucket?.remove(node);
        if (bucket != null && bucket.isEmpty) {
          _waitingChildren.remove(waitingFor);
        }
      }
    }

    _unindexSubtree(node);
    return true;
  }

  /// Removes [root] and every descendant from [_nodes], plus any
  /// parking-lot entries keyed by a removed id (children still waiting
  /// for a node that is now gone must not leak).
  ///
  /// Iterative DFS with an explicit stack — no recursion, so unlimited
  /// nesting depth can never overflow the call stack.
  void _unindexSubtree(CommentNode root) {
    final List<CommentNode> stack = <CommentNode>[root];
    while (stack.isNotEmpty) {
      final CommentNode current = stack.removeLast();
      _nodes.remove(current.comment.id);
      stack.addAll(current.children);
      // Orphans parked under this (now removed) id will never be adopted —
      // purge their subtrees too.
      final List<CommentNode>? parked =
          _waitingChildren.remove(current.comment.id);
      if (parked != null) {
        stack.addAll(parked);
      }
    }
  }

  // ---------------------------------------------------------------------
  // Search
  // ---------------------------------------------------------------------

  /// Case-insensitive substring search over message and author.
  ///
  /// Parked/quarantined nodes are excluded — the UI cannot scroll to or
  /// highlight a node that is not part of the visible tree.
  ///
  /// O(n · query length) linear scan. Fine for the target scale (500–10k
  /// comments); for orders of magnitude beyond that, swap the scan for an
  /// incrementally-maintained inverted index without changing this
  /// signature.
  List<CommentNode> search(String query) {
    final String q = query.trim().toLowerCase();
    if (q.isEmpty) {
      return const <CommentNode>[];
    }
    final List<CommentNode> results = <CommentNode>[];
    for (final CommentNode node in _nodes.values) {
      final Comment c = node.comment;
      final bool matches = c.message.toLowerCase().contains(q) ||
          c.author.toLowerCase().contains(q);
      if (matches && _isAttached(node)) {
        results.add(node);
      }
    }
    return results;
  }

  // ---------------------------------------------------------------------
  // Expansion state
  // ---------------------------------------------------------------------

  /// Shows the children of [id]. Returns `false` if [id] is unknown.
  bool expand(String id) => _setExpanded(id, true);

  /// Hides the children of [id]. Returns `false` if [id] is unknown.
  bool collapse(String id) => _setExpanded(id, false);

  /// Expands every ancestor of [id] so the node is revealed — used when
  /// jumping to a search match inside a collapsed thread. O(depth).
  ///
  /// Returns `false` if [id] is unknown.
  bool expandPathTo(String id) {
    final CommentNode? node = _nodes[id];
    if (node == null) {
      return false;
    }
    CommentNode? ancestor = node.parent;
    while (ancestor != null) {
      ancestor.isExpanded = true;
      ancestor = ancestor.parent;
    }
    return true;
  }

  // ---------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------

  bool _setExpanded(String id, bool value) {
    final CommentNode? node = _nodes[id];
    if (node == null) {
      return false;
    }
    node.isExpanded = value;
    return true;
  }

  /// Wires [parent] ⇄ [child] in both directions (invariant 3).
  void _link(CommentNode parent, CommentNode child) {
    assert(child.parent == null, 'node is already attached');
    child.parent = parent;
    parent.children.add(child);
  }

  /// Whether [candidate] is [node] itself or one of [node]'s ancestors.
  /// Walks the parent chain upward — O(depth).
  bool _isSelfOrAncestorOf(CommentNode candidate, CommentNode node) {
    CommentNode? current = node;
    while (current != null) {
      if (identical(current, candidate)) {
        return true;
      }
      current = current.parent;
    }
    return false;
  }

  /// A node is attached iff the top of its parent chain is a true root
  /// (a comment with no parentId). A parked/quarantined node's chain tops
  /// out at a node that *wants* a parent but has none. O(depth).
  bool _isAttached(CommentNode node) {
    CommentNode current = node;
    while (current.parent != null) {
      current = current.parent!;
    }
    return current.comment.parentId == null;
  }
}
