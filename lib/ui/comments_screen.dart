import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/comment_node.dart';
import '../providers/comment_search_provider.dart';
import '../providers/comment_tree_provider.dart';
import '../providers/connectivity_provider.dart';
import '../repositories/comment_repository.dart';
import 'comment_search_field.dart';
import 'comment_tile.dart';
import 'new_comment_sheet.dart';

/// The comments page: app bar, then loading / error / thread list.
///
/// Rebuild scoping — the single most important line here is the `select`:
/// this widget watches `AsyncValue<int>` of the **node count**, not the full
/// tree state. Node count changes only when comments are inserted, so:
///
/// * live inserts / replies  → notify (the list must show new rows);
/// * expand/collapse bumps   → `AsyncData(n) == AsyncData(n)` → dropped —
///   toggling a thread never rebuilds this screen or the `ListView`
///   (the toggled [CommentTile] rebuilds itself via its own provider).
class CommentsScreen extends ConsumerWidget {
  /// Creates the comments screen.
  const CommentsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<int> signal = ref.watch(
      commentTreeProvider.select(
        (async) => async.whenData((state) => state.nodeCount),
      ),
    );

    // Search reveal (Phase 10): whenever the match set changes, expand the
    // ancestor chains of every match so highlights are actually visible.
    // A listener (side effect), not a watch — result changes must never
    // rebuild this screen. The reveal is DEFERRED to a microtask: it bumps
    // commentTreeProvider, which searchResultsProvider depends on, and
    // writing that synchronously inside the listener would dirty the
    // results provider mid-flush ("rebuilt multiple times in one frame").
    // The loop terminates because revealing never changes the match set —
    // the recomputed results are value-equal and the listener stays quiet.
    ref.listen(searchResultsProvider, (previous, next) {
      if (next.isActive && next.matchedIds.isNotEmpty) {
        final notifier = ref.read(commentTreeProvider.notifier);
        Future<void>.microtask(() {
          if (context.mounted) {
            notifier.revealMatches(next.matchedIds);
          }
        });
      }
    });

    return Scaffold(
      appBar: AppBar(
        title: const Text('Comments'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () =>
                ref.read(commentTreeProvider.notifier).refresh(),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(84),
          child: Column(
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(12, 0, 12, 4),
                child: CommentSearchField(),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  switch (signal) {
                    AsyncData(:final value) => '$value comments · live',
                    _ => ' ',
                  },
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
      body: Column(
        children: [
          const _OfflineBanner(),
          Expanded(
            child: switch (signal) {
              AsyncData() => const _CommentList(),
              AsyncError(:final error) => _ErrorView(error: error),
              _ => const Center(child: CircularProgressIndicator()),
            },
          ),
        ],
      ),
      floatingActionButton: const _NewCommentFab(),
    );
  }
}

/// FAB for starting a new root discussion (bonus feature).
///
/// Const with a single boolean subscription — it rebuilds on connectivity
/// flips and nothing else. Disabled offline for the same reason Reply is:
/// with no connectivity there is no confirmation coming, so don't invite
/// a submission that can only fail.
class _NewCommentFab extends ConsumerWidget {
  const _NewCommentFab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool online = ref.watch(isOnlineProvider);
    return FloatingActionButton.extended(
      onPressed: online ? () => NewCommentSheet.show(context) : null,
      tooltip: online
          ? 'Start a new discussion'
          : 'Unavailable while offline',
      icon: const Icon(Icons.add_comment_outlined),
      label: const Text('New Comment'),
    );
  }
}

/// Offline banner (Phase 12). Const with its own one-boolean subscription —
/// it re-renders on connectivity flips and on absolutely nothing else.
class _OfflineBanner extends ConsumerWidget {
  const _OfflineBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool online = ref.watch(isOnlineProvider);
    if (online) {
      return const SizedBox.shrink();
    }
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.cloud_off, size: 16, color: scheme.onErrorContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'You\'re offline — showing cached comments.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The lazy root-level list.
///
/// This widget is `const`, so parent rebuilds can NEVER re-run its build
/// (identical widget instances short-circuit `Element.update`). It must
/// therefore own its structural subscription: Riverpod marks this element
/// dirty directly when the node count changes. That combination —
/// const widget + own fine-grained watch — is the strongest rebuild
/// isolation Flutter offers: the list re-renders on inserts and on
/// absolutely nothing else.
class _CommentList extends ConsumerWidget {
  const _CommentList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // rootsRevision changes ONLY when the root list itself does (root
    // added/removed). Nested inserts bump per-thread counters instead —
    // handled by each _RootThread below ("affected branch only").
    ref.watch(
      commentTreeProvider.select((async) => async.value?.rootsRevision),
    );
    // `read` for the data itself: the watch above already covers every
    // root-list change, and the roots reference is stable (Phase 5).
    final roots = ref.read(commentTreeProvider).requireValue.roots;
    if (roots.isEmpty) {
      return const _EmptyView();
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        // Responsive: comfortable reading measure on tablets/desktop,
        // edge-to-edge on phones.
        final double horizontalPadding =
            constraints.maxWidth > 840 ? (constraints.maxWidth - 760) / 2 : 8;
        return ListView.builder(
          // Bottom padding leaves clearance for the extended FAB so the
          // last thread's actions are never covered.
          padding: EdgeInsets.fromLTRB(
              horizontalPadding, 8, horizontalPadding, 88),
          // Phase 11: expansion/scroll state lives in the ENGINE, not in
          // widget State, so keep-alive bookkeeping per item is pure
          // overhead — drop it. (Repaint boundaries stay: each item paints
          // in isolation while scrolling.)
          addAutomaticKeepAlives: false,
          itemCount: roots.length,
          itemBuilder: (context, index) {
            final node = roots[index];
            return _RootThread(
              key: ValueKey('thread-${node.comment.id}'),
              node: node,
            );
          },
        );
      },
    );
  }
}

/// One root thread. Watches ONLY its own per-thread structural counter,
/// so a live reply deep inside thread X rebuilds thread X's item and
/// notifies no other thread on screen — the widget-level realization of
/// "UI updates affected branch only".
class _RootThread extends ConsumerWidget {
  const _RootThread({super.key, required this.node});

  final CommentNode node;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(subtreeRevisionProvider(node.comment.id));
    return CommentTile(
      key: ValueKey('comment-${node.comment.id}'),
      node: node,
      depth: 0,
    );
  }
}

class _ErrorView extends ConsumerWidget {
  const _ErrorView({required this.error});

  final Object error;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool offline = error is RepositoryOfflineException;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              offline ? Icons.cloud_off : Icons.error_outline,
              size: 48,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(height: 16),
            Text(
              offline
                  ? 'You appear to be offline.'
                  : 'Something went wrong loading comments.',
              style: Theme.of(context).textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () =>
                  ref.read(commentTreeProvider.notifier).refresh(),
              icon: const Icon(Icons.refresh),
              label: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyView extends StatelessWidget {
  const _EmptyView();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(
        'No comments yet — start the conversation!',
        style: Theme.of(context).textTheme.titleMedium,
      ),
    );
  }
}
