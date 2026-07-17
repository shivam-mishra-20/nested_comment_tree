import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/comment_search_provider.dart';

/// Debounce window: long enough to skip intermediate keystrokes, short
/// enough to feel live.
const Duration _kSearchDebounce = Duration(milliseconds: 300);

/// The debounced search input (Phase 10).
///
/// Debouncing lives HERE, in presentation, exactly as designed in Phase 5:
/// raw keystrokes are a UI concern; `searchQueryProvider` only ever sees
/// settled queries, so no provider below this widget re-runs per keystroke.
class CommentSearchField extends ConsumerStatefulWidget {
  /// Creates the search field.
  const CommentSearchField({super.key});

  @override
  ConsumerState<CommentSearchField> createState() =>
      _CommentSearchFieldState();
}

class _CommentSearchFieldState extends ConsumerState<CommentSearchField> {
  final TextEditingController _controller = TextEditingController();
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String text) {
    _debounce?.cancel();
    _debounce = Timer(_kSearchDebounce, () {
      if (mounted) {
        ref.read(searchQueryProvider.notifier).setQuery(text);
      }
    });
  }

  void _clear() {
    _debounce?.cancel();
    _controller.clear();
    ref.read(searchQueryProvider.notifier).clear();
  }

  @override
  Widget build(BuildContext context) {
    // The ONLY subscription: match count when active, null when not.
    final int? matchCount = ref.watch(
      searchResultsProvider.select(
        (results) => results.isActive ? results.count : null,
      ),
    );
    return TextField(
      key: const ValueKey('search-input'),
      controller: _controller,
      onChanged: _onChanged,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: 'Search author or message…',
        prefixIcon: const Icon(Icons.search, size: 20),
        isDense: true,
        filled: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        suffixIcon: matchCount == null
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    matchCount == 1 ? '1 match' : '$matchCount matches',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: Theme.of(context).colorScheme.primary,
                        ),
                  ),
                  IconButton(
                    tooltip: 'Clear search',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: _clear,
                  ),
                ],
              ),
      ),
    );
  }
}
