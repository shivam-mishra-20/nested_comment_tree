import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../repositories/comment_repository.dart';
import '../repositories/fake_comment_repository.dart';

/// Dependency-injection seam for the backend (see Phase 4 contract docs).
///
/// This is the ONLY line that changes when the fake backend is replaced by
/// a real one:
///
/// ```dart
/// // return RestCommentRepository(apiClient);
/// // return WebSocketCommentRepository(socketClient);
/// return FakeCommentRepository();
/// ```
///
/// Tests override it with `overrideWith` to inject fast-timing fakes.
final commentRepositoryProvider = Provider<CommentRepository>((ref) {
  final FakeCommentRepository repository = FakeCommentRepository();
  ref.onDispose(repository.dispose);
  return repository;
});
