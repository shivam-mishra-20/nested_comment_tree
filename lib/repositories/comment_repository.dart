import '../models/comment.dart';

/// Thrown by repository operations that require connectivity while the
/// connection is down.
///
/// Typed (rather than a bare [StateError]) so the presentation layer can
/// pattern-match offline failures and show the right affordance (retry,
/// offline banner) without string inspection.
class RepositoryOfflineException implements Exception {
  /// Creates an offline exception with a human-readable [message].
  const RepositoryOfflineException(this.message);

  /// What was attempted and why it failed.
  final String message;

  @override
  String toString() => 'RepositoryOfflineException: $message';
}

/// Contract every comment backend must fulfil.
///
/// This is the app's Dependency-Inversion boundary: the application layer
/// and UI depend only on this interface, never on a concrete transport.
/// Implementations planned:
///
/// * [FakeCommentRepository] — in-memory simulated backend (current);
/// * `RestCommentRepository` — REST snapshot + polling tail (future);
/// * `WebSocketCommentRepository` — REST snapshot + socket tail (future).
///
/// ## Sync model: snapshot + tail
///
/// Clients call [fetchInitialComments] once for the full current dataset,
/// then subscribe to [liveComments] for records created afterwards. This is
/// the standard production feed-sync pattern.
///
/// ## Delivery guarantees (deliberately weak — the engine absorbs them)
///
/// * Order: NONE. Snapshot and tail may deliver children before parents.
/// * Duplicates: at-least-once. [reconnect] in particular MAY re-deliver
///   records that were already delivered.
///
/// The Phase 3 `CommentTreeEngine` is idempotent and order-tolerant by
/// design, so implementations are free to be as sloppy as real networks
/// are. Tightening these guarantees in a transport is allowed but must
/// never be relied upon by callers.
abstract interface class CommentRepository {
  /// Fetches the full current comment dataset in **unspecified order**.
  ///
  /// Throws [RepositoryOfflineException] if the backend is unreachable.
  Future<List<Comment>> fetchInitialComments();

  /// The live tail: comments created after the snapshot, pushed as they
  /// happen (includes echoes of this client's own [addReply] submissions).
  ///
  /// Broadcast semantics — safe to listen more than once; does not replay
  /// history to late subscribers (that is [fetchInitialComments]'s job).
  Stream<Comment> get liveComments;

  /// Submits a reply ([parentId] `null` for a top-level comment).
  ///
  /// The backend assigns `id` and `createdAt` — clients never generate
  /// identity. Returns the created comment; the same record is also echoed
  /// on [liveComments] (duplicate by contract — the engine dedupes).
  ///
  /// Throws [RepositoryOfflineException] when offline and [ArgumentError]
  /// if [parentId] does not exist on the backend (HTTP 404 analogue).
  Future<Comment> addReply({
    String? parentId,
    required String author,
    required String message,
  });

  /// Re-establishes live delivery after a connection loss (typically called
  /// by the application layer when `connectivity_plus` reports the network
  /// is back).
  ///
  /// At-least-once: implementations MAY re-deliver recent records on
  /// [liveComments] to close the gap. Callers needing a guaranteed full
  /// re-sync should call [fetchInitialComments] again instead.
  Future<void> reconnect();

  /// Releases resources (timers, sockets, stream controllers). The
  /// repository must not be used afterwards.
  Future<void> dispose();
}
