import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ui/comments_app.dart';

/// Entry point of the nested-comments app (Phases 1–6 architecture).
///
/// `ProviderScope` is the composition root: every dependency in the app is
/// resolved through Riverpod from here down, which is what makes the whole
/// graph overridable in tests and the backend swappable in one line
/// (see `commentRepositoryProvider`).
void main() {
  runApp(const ProviderScope(child: CommentsApp()));
}
