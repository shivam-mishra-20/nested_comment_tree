import 'package:flutter/foundation.dart' show immutable, setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/comment_node.dart';
import 'comment_tree_provider.dart';

/// The user's current search input.
///
/// A dedicated notifier (rather than a field on the tree state) so typing
/// never touches the tree provider's dependents. Debouncing raw keystrokes
/// is a presentation concern — the UI phase debounces before calling
/// [setQuery].
class SearchQueryNotifier extends Notifier<String> {
  @override
  String build() => '';

  /// Replaces the query. Equal strings are dropped by Riverpod's
  /// value-equality, so repeated identical submissions are free.
  void setQuery(String query) => state = query;

  /// Clears the search.
  void clear() => state = '';
}

/// See [SearchQueryNotifier].
final searchQueryProvider =
    NotifierProvider<SearchQueryNotifier, String>(SearchQueryNotifier.new);

/// Immutable search outcome.
///
/// Equality is `(query, matchedIds)` — a live insert that does not change
/// the match set produces an equal value, and Riverpod drops the
/// notification. This is what keeps live updates from disturbing search UI.
@immutable
class CommentSearchResults {
  /// Creates a result set for [query].
  const CommentSearchResults({
    required this.query,
    required this.normalizedQuery,
    required this.matches,
    required this.matchedIds,
  });

  /// The inactive/no-query result.
  static const CommentSearchResults empty = CommentSearchResults(
    query: '',
    normalizedQuery: '',
    matches: <CommentNode>[],
    matchedIds: <String>{},
  );

  /// The query these results answer (as typed, untrimmed).
  final String query;

  /// Trimmed, lower-cased form — precomputed once per result set so the
  /// per-tile highlight `select`s never re-allocate it (Phase 11).
  final String normalizedQuery;

  /// Matched nodes, engine iteration order.
  final List<CommentNode> matches;

  /// Matched ids for O(1) per-row highlight lookups.
  final Set<String> matchedIds;

  /// Whether a search is in effect (blank queries are inactive).
  bool get isActive => query.trim().isNotEmpty;

  /// Number of matches.
  int get count => matches.length;

  @override
  bool operator ==(Object other) {
    return other is CommentSearchResults &&
        other.query == query &&
        setEquals(other.matchedIds, matchedIds);
  }

  @override
  int get hashCode => Object.hash(query, Object.hashAllUnordered(matchedIds));
}

/// Derived search results — computed, never stored, so they can never go
/// stale: they re-run when the query changes AND when the tree changes
/// (live inserts can create new matches).
final searchResultsProvider = Provider<CommentSearchResults>((ref) {
  final String query = ref.watch(searchQueryProvider);
  // Revision-driven recompute; value-equality above gates notifications.
  ref.watch(commentTreeProvider);
  final String normalized = query.trim().toLowerCase();
  if (normalized.isEmpty) {
    return CommentSearchResults.empty;
  }
  final List<CommentNode> matches =
      ref.read(commentTreeProvider.notifier).search(query);
  return CommentSearchResults(
    query: query,
    normalizedQuery: normalized,
    matches: matches,
    matchedIds: <String>{for (final CommentNode node in matches) node.comment.id},
  );
});

/// Per-row highlight flag: does comment [id] match the active search?
///
/// The `select` narrows the subscription to one boolean — rows rebuild for
/// their own highlight transitions only, never because some other row
/// started matching.
final isCommentMatchedProvider = Provider.autoDispose.family<bool, String>(
  (ref, String id) {
    return ref.watch(
      searchResultsProvider.select(
        (CommentSearchResults results) => results.matchedIds.contains(id),
      ),
    );
  },
);
