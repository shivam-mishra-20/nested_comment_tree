import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Which comment currently shows the inline reply composer (`null` = none).
///
/// A single id (not a set) is a product decision: one open composer at a
/// time, like every mainstream comment UI. It is also the cheap option —
/// switching targets notifies exactly two tiles (the closing one and the
/// opening one) through [isComposingProvider]'s value gating.
class ActiveReplyTargetNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// Opens the composer under [id]; tapping the same comment's Reply again
  /// toggles it closed.
  void toggleFor(String id) => state = state == id ? null : id;

  /// Closes any open composer.
  void close() => state = null;
}

/// See [ActiveReplyTargetNotifier].
final activeReplyTargetProvider =
    NotifierProvider<ActiveReplyTargetNotifier, String?>(
        ActiveReplyTargetNotifier.new);

/// Per-tile "is my composer open?" flag — the `select` narrows each tile's
/// subscription to one boolean, so opening a composer under one comment
/// never rebuilds any other (except the one that just closed).
final isComposingProvider = Provider.autoDispose.family<bool, String>(
  (ref, String id) {
    return ref.watch(
      activeReplyTargetProvider.select((String? target) => target == id),
    );
  },
);
