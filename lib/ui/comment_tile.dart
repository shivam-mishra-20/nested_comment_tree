import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/comment.dart';
import '../models/comment_node.dart';
import '../providers/active_reply_provider.dart';
import '../providers/comment_search_provider.dart';
import '../providers/comment_tree_provider.dart';
import '../providers/connectivity_provider.dart';
import '../repositories/comment_repository.dart';
import 'relative_time.dart';

/// One comment and — recursively — its replies.
///
/// ## Recursion & laziness
///
/// The widget tree mirrors the data tree: an expanded tile builds a column
/// of child [CommentTile]s (each one indent level deeper). Two things keep
/// this cheap at 500+ comments:
///
/// * a **collapsed** branch does not build its children at all — not
///   hidden, *never constructed*;
/// * a **leaf** tile watches nothing; a branch tile watches exactly one
///   provider — its own `isExpandedProvider(id)` boolean — so toggling one
///   thread rebuilds one subtree while every sibling stays untouched.
///
/// ## No business logic
///
/// The tile renders a [CommentNode] and forwards intents (toggle, reply)
/// to the notifier. It computes nothing about the tree.
class CommentTile extends ConsumerWidget {
  /// Creates a tile for [node] rendered [depth] levels deep.
  const CommentTile({super.key, required this.node, required this.depth});

  /// The node to render (reference-stable across rebuilds — Phase 3).
  final CommentNode node;

  /// Nesting level, root = 0. Drives indentation only.
  final int depth;

  /// Indent added per nesting level…
  static const double _indentWidth = 14;

  /// …until this level: unlimited *data* depth must not squeeze text off a
  /// 360 px phone, so deeper levels continue flat along the thread guide.
  static const int _maxIndentLevels = 8;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Comment comment = node.comment;
    final bool hasReplies = node.children.isNotEmpty;
    // Deliberately conditional: leaf tiles create no expansion
    // subscription, and only optimistic `local-` tiles ever pay for the
    // pending watch — confirmed comments skip it entirely.
    final bool isExpanded =
        hasReplies && ref.watch(isExpandedProvider(comment.id));
    final bool isPending = comment.id.startsWith('local-') &&
        ref.watch(isPendingProvider(comment.id));
    final bool isComposing = ref.watch(isComposingProvider(comment.id));
    final bool isOnline = ref.watch(isOnlineProvider);
    // Highlight scoping (Phase 10): every tile carries the match boolean;
    // ONLY matched tiles additionally subscribe to the query text needed
    // to compute highlight spans.
    final bool isMatched = ref.watch(isCommentMatchedProvider(comment.id));
    final String highlight = isMatched
        ? ref.watch(searchResultsProvider
            .select((CommentSearchResults r) => r.normalizedQuery))
        : '';
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Avatar(author: comment.author),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Author · timestamp
                    Row(
                      children: [
                        Flexible(
                          child: _HighlightedText(
                            text: comment.author,
                            highlight: highlight,
                            style: text.titleSmall,
                            highlightColor: scheme.tertiaryContainer,
                            maxLines: 1,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          relativeTime(comment.createdAt),
                          style: text.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    _HighlightedText(
                      text: comment.message,
                      highlight: highlight,
                      style: text.bodyMedium,
                      highlightColor: scheme.tertiaryContainer,
                    ),
                    // Actions — or the pending indicator while an
                    // optimistic reply awaits confirmation (no replying to
                    // unconfirmed comments: reconciliation would
                    // cascade-delete the nested reply).
                    if (isPending)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            const SizedBox.square(
                              dimension: 10,
                              child:
                                  CircularProgressIndicator(strokeWidth: 1.5),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'Sending…',
                              style: text.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      )
                    else
                      Row(
                        children: [
                          _ActionButton(
                            icon: isComposing ? Icons.close : Icons.reply,
                            label: isComposing ? 'Cancel' : 'Reply',
                            // Disabled while offline (Phase 12): there is
                            // no confirmation coming, so don't invite one.
                            onPressed: isOnline
                                ? () => ref
                                    .read(activeReplyTargetProvider.notifier)
                                    .toggleFor(comment.id)
                                : null,
                          ),
                          if (hasReplies)
                            _ActionButton(
                              icon: isExpanded
                                  ? Icons.expand_less
                                  : Icons.expand_more,
                              label: isExpanded
                                  ? 'Hide replies'
                                  : _repliesLabel(node.children.length),
                              onPressed: () => ref
                                  .read(commentTreeProvider.notifier)
                                  .toggleExpansion(comment.id),
                            ),
                        ],
                      ),
                    // The inline composer (Phase 8): lives INSIDE the tile,
                    // so replying works identically at any nesting depth.
                    if (isComposing)
                      _InlineReplyComposer(
                        key: ValueKey('composer-${comment.id}'),
                        parentId: comment.id,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        // The recursion, behind the animated gate. A branch fully collapsed
        // at rest never builds this block (SizedBox.shrink inside).
        if (hasReplies)
          _ExpandableReplies(
            expanded: isExpanded,
            builder: (context) => Padding(
              padding: EdgeInsets.only(
                left: depth < _maxIndentLevels ? _indentWidth : 0,
              ),
              child: DecoratedBox(
                // Thread guide: keeps deep flat levels visually connected.
                decoration: BoxDecoration(
                  border: Border(
                    left:
                        BorderSide(color: scheme.outlineVariant, width: 1.5),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final CommentNode child in node.children)
                        CommentTile(
                          // Stable identity → element reuse across rebuilds.
                          key: ValueKey('comment-${child.comment.id}'),
                          node: child,
                          depth: depth + 1,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  static String _repliesLabel(int count) =>
      count == 1 ? '1 reply' : '$count replies';
}

/// Message/author text with case-insensitive [highlight] occurrences
/// marked (Phase 10).
///
/// Fast path first: when [highlight] is empty — every unmatched tile —
/// this is a plain [Text] with zero span computation or extra allocation.
/// Only matched tiles pay the span-building cost, and only while a search
/// is active.
class _HighlightedText extends StatelessWidget {
  const _HighlightedText({
    required this.text,
    required this.highlight,
    required this.style,
    required this.highlightColor,
    this.maxLines,
  });

  final String text;

  /// Normalized (trimmed, lower-cased) query; empty = no highlighting.
  final String highlight;
  final TextStyle? style;
  final Color highlightColor;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    if (highlight.isEmpty) {
      return Text(
        text,
        style: style,
        maxLines: maxLines,
        overflow: maxLines != null ? TextOverflow.ellipsis : null,
      );
    }
    final String lower = text.toLowerCase();
    final List<TextSpan> spans = <TextSpan>[];
    final TextStyle? mark = style?.copyWith(
      backgroundColor: highlightColor,
      fontWeight: FontWeight.w600,
    );
    int cursor = 0;
    for (int hit = lower.indexOf(highlight);
        hit != -1;
        hit = lower.indexOf(highlight, cursor)) {
      if (hit > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, hit)));
      }
      cursor = hit + highlight.length;
      spans.add(TextSpan(text: text.substring(hit, cursor), style: mark));
    }
    if (spans.isEmpty) {
      // Matched on the OTHER field (e.g. author matched, this is the
      // message) — render plain.
      return Text(
        text,
        style: style,
        maxLines: maxLines,
        overflow: maxLines != null ? TextOverflow.ellipsis : null,
      );
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return Text.rich(
      TextSpan(style: style, children: spans),
      maxLines: maxLines,
      overflow: maxLines != null ? TextOverflow.ellipsis : null,
    );
  }
}

/// Deterministic per-author avatar: initials on a color derived from the
/// author's name, adjusted for light/dark contrast.
class _Avatar extends StatelessWidget {
  const _Avatar({required this.author});

  final String author;

  @override
  Widget build(BuildContext context) {
    final MaterialColor palette =
        Colors.primaries[author.hashCode.abs() % Colors.primaries.length];
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    return CircleAvatar(
      radius: 16,
      backgroundColor: dark ? palette.shade700 : palette.shade100,
      foregroundColor: dark ? Colors.white : palette.shade900,
      child: Text(
        _initials(author),
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }

  static String _initials(String name) {
    final List<String> parts =
        name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) {
      return '?';
    }
    final String first = parts.first[0];
    final String second = parts.length > 1 ? parts[1][0] : '';
    return (first + second).toUpperCase();
  }
}

/// Inline reply composer (Phase 8), shown under the comment being
/// answered.
///
/// Pure presentation: gathers text and forwards ONE intent
/// (`notifier.addReply`). The optimistic insert, reconciliation and
/// rollback all happen in the application layer. The composer closes the
/// moment the reply is submitted — the optimistic tile in the tree IS the
/// visible draft. On failure the snackbar's Retry re-submits the exact
/// same payload, so text is never silently lost.
class _InlineReplyComposer extends ConsumerStatefulWidget {
  const _InlineReplyComposer({super.key, required this.parentId});

  final String parentId;

  @override
  ConsumerState<_InlineReplyComposer> createState() =>
      _InlineReplyComposerState();
}

class _InlineReplyComposerState extends ConsumerState<_InlineReplyComposer> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _send() {
    final String message = _controller.text.trim();
    if (message.isEmpty) {
      return;
    }
    // Capture everything needed AFTER this widget is disposed (closing the
    // composer unmounts us before the request completes).
    final CommentTreeNotifier notifier =
        ref.read(commentTreeProvider.notifier);
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final String parentId = widget.parentId;
    ref.read(activeReplyTargetProvider.notifier).close();

    Future<void> submit() async {
      try {
        await notifier.addReply(
            parentId: parentId, author: 'You', message: message);
      } on Exception catch (error) {
        messenger.showSnackBar(SnackBar(
          content: Text(
            error is RepositoryOfflineException
                ? 'You are offline — your reply was not sent.'
                : 'Could not send your reply.',
          ),
          action: SnackBarAction(
            label: 'Retry',
            onPressed: () => unawaited(submit()),
          ),
        ));
      }
    }

    unawaited(submit());
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8, right: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('reply-input'),
              controller: _controller,
              autofocus: true,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              onSubmitted: (_) => _send(),
              decoration: const InputDecoration(
                hintText: 'Write a reply…',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            tooltip: 'Send',
            onPressed: _send,
            icon: const Icon(Icons.send, size: 18),
          ),
        ],
      ),
    );
  }
}

/// Expand/collapse timing: short enough to feel instant, long enough to
/// communicate what moved.
const Duration _kExpandDuration = Duration(milliseconds: 200);

/// The animated gate in front of a branch's children.
///
/// Three-state lifecycle, chosen so animation never costs anything at rest:
///
/// 1. **Expanded** — children built, `sizeFactor` parked at 1. Live inserts
///    grow the subtree naturally with NO animation (the controller is not
///    touched by size changes — only by toggle intents). This is why
///    [AnimatedSize] was rejected: it animates *every* size change, which
///    with a 2–5 s live feed means perpetual uncommanded motion.
/// 2. **Closing/opening** — a 200 ms size+fade driven by one controller.
///    `SizeTransition` keeps the child's constraints fixed while animating
///    the allocated height, so the subtree lays out once, not per frame.
/// 3. **Collapsed at rest** — on `AnimationStatus.dismissed` the subtree is
///    UNBUILT (`SizedBox.shrink`), preserving the Phase 6 invariant:
///    collapsed threads cost zero elements. The ticker is idle (tickers
///    only schedule frames while animating), so 300 branch tiles at rest
///    cost 300 dormant objects and zero work per frame.
class _ExpandableReplies extends StatefulWidget {
  const _ExpandableReplies({
    required this.expanded,
    required this.builder,
  });

  /// The intent (from `isExpandedProvider`); changes trigger the animation.
  final bool expanded;

  /// Builds the children block — invoked only in states 1 and 2.
  final WidgetBuilder builder;

  @override
  State<_ExpandableReplies> createState() => _ExpandableRepliesState();
}

class _ExpandableRepliesState extends State<_ExpandableReplies>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _kExpandDuration,
    // Sync, don't animate, on first build: a tile scrolled back into view
    // must show its persisted state instantly.
    value: widget.expanded ? 1 : 0,
  );
  late final CurvedAnimation _sizeFactor = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeInOutCubic,
  );

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener(_onStatusChanged);
  }

  /// The moment collapse completes, rebuild once so [build] returns the
  /// shrink box — this is what UNBUILDS the subtree. A re-expand mid-close
  /// flips the status to forward and never reaches `dismissed`, so the
  /// children survive an interrupted collapse without a rebuild.
  void _onStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant _ExpandableReplies oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded != oldWidget.expanded) {
      if (widget.expanded) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _sizeFactor.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.expanded && _controller.isDismissed) {
      // Collapsed at rest: nothing below this point exists.
      return const SizedBox.shrink();
    }
    return SizeTransition(
      sizeFactor: _sizeFactor,
      alignment: Alignment.topCenter, // reveal downward from the parent
      child: FadeTransition(
        opacity: _sizeFactor,
        child: widget.builder(context),
      ),
    );
  }
}

/// Compact text action used in the tile footer — a slim wrapper so the two
/// actions stay visually consistent (composition, not inheritance).
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;

  /// `null` renders the Material disabled state (e.g. Reply while offline).
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      label: Text(label),
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
        textStyle: Theme.of(context).textTheme.labelMedium,
      ),
    );
  }
}
