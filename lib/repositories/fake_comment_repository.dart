import 'dart:async';
import 'dart:math';

import '../models/comment.dart';
import 'comment_repository.dart';

/// In-memory simulated backend implementing [CommentRepository].
///
/// Not a stub — a **behavioral simulation** of a real comment service:
///
/// * server-assigned sequential ids and server timestamps;
/// * simulated network latency on every request;
/// * randomized delivery order (children can precede parents);
/// * a live push feed emitting a new comment every 2–5 s (configurable);
/// * connection-loss simulation and at-least-once redelivery on
///   [reconnect] — the same duplicate/ordering messiness a real WebSocket
///   backend exhibits, which the tree engine is designed to absorb.
///
/// All timing and randomness is injected via the constructor (seeded
/// [Random], configurable delays/intervals), so tests run this exact class
/// deterministically at millisecond speed — no test-only code paths.
class FakeCommentRepository implements CommentRepository {
  /// Creates the fake backend and seeds its "database".
  ///
  /// Defaults follow the assignment: 500 initial comments, live updates
  /// every 2–5 seconds, realistic request latency.
  FakeCommentRepository({
    int seed = 42,
    this.initialCommentCount = 500,
    this.minNetworkDelay = const Duration(milliseconds: 200),
    this.maxNetworkDelay = const Duration(milliseconds: 600),
    this.minLiveInterval = const Duration(seconds: 2),
    this.maxLiveInterval = const Duration(seconds: 5),
    this.redeliveryBufferSize = 5,
  })  : assert(initialCommentCount >= 0),
        assert(minNetworkDelay <= maxNetworkDelay),
        assert(minLiveInterval <= maxLiveInterval),
        _rng = Random(seed) {
    _seedDatabase();
    _controller = StreamController<Comment>.broadcast(
      // The live feed does work only while someone is listening.
      onListen: _onFirstListener,
      onCancel: _onLastListenerGone,
    );
  }

  /// Number of comments the seeded dataset starts with.
  final int initialCommentCount;

  /// Bounds for the simulated request latency ([fetchInitialComments],
  /// [addReply], [reconnect]).
  final Duration minNetworkDelay;
  final Duration maxNetworkDelay;

  /// Bounds for the interval between live pushes (assignment: 2–5 s).
  final Duration minLiveInterval;
  final Duration maxLiveInterval;

  /// How many recent pushes are re-delivered by [reconnect]
  /// (at-least-once, resume-token-lite).
  final int redeliveryBufferSize;

  final Random _rng;
  late final StreamController<Comment> _controller;

  /// The "server-side table": every comment that exists, insertion order.
  final List<Comment> _database = <Comment>[];

  /// Primary keys — list for O(1) random parent picking, set for O(1)
  /// existence checks (the 404 path in [addReply]).
  final List<String> _ids = <String>[];
  final Set<String> _idSet = <String>{};

  /// Depth bookkeeping, maintained in O(1) per insert: [_depths] maps
  /// id → nesting depth; [_deepIds] lists ids at depth ≥ 4, giving the
  /// live generator O(1) "deep reply" target picking.
  final Map<String, int> _depths = <String, int>{};
  final List<String> _deepIds = <String>[];

  /// Ring buffer of the most recent pushes, re-delivered on [reconnect].
  final List<Comment> _redeliveryBuffer = <Comment>[];

  int _nextId = 0;
  bool _connected = true;
  bool _disposed = false;
  Timer? _liveTimer;

  // ---------------------------------------------------------------------
  // CommentRepository contract
  // ---------------------------------------------------------------------

  @override
  Future<List<Comment>> fetchInitialComments() async {
    _ensureUsable();
    await _networkDelay();
    if (!_connected) {
      throw const RepositoryOfflineException(
          'fetchInitialComments: connection is down');
    }
    // A shuffled COPY: random order every fetch (deterministic per seed),
    // and callers can never mutate server state through the result.
    return List<Comment>.of(_database)..shuffle(_rng);
  }

  @override
  Stream<Comment> get liveComments => _controller.stream;

  @override
  Future<Comment> addReply({
    String? parentId,
    required String author,
    required String message,
  }) async {
    _ensureUsable();
    await _networkDelay();
    if (!_connected) {
      throw const RepositoryOfflineException(
          'addReply: connection is down');
    }
    if (parentId != null && !_idSet.contains(parentId)) {
      // HTTP 404 analogue: replying to a comment the server doesn't have.
      throw ArgumentError.value(
          parentId, 'parentId', 'Unknown parent comment');
    }
    final Comment reply = _insertServerRecord(
      parentId: parentId,
      author: author,
      message: message,
      createdAt: DateTime.now(),
    );
    // Real backends broadcast new comments to every client — including an
    // echo to the author. The caller therefore sees this record twice
    // (return value + stream); the engine's idempotency absorbs it.
    _push(reply);
    return reply;
  }

  @override
  Future<void> reconnect() async {
    _ensureUsable();
    await _networkDelay();
    if (_disposed) {
      return; // disposed while the reconnect handshake was in flight
    }
    _connected = true;
    // At-least-once catch-up: re-deliver the most recent pushes. Some (or
    // all) may already have been seen — that is the contract, and the
    // engine dedupes. A real transport would use a resume token / cursor.
    for (final Comment recent in List<Comment>.of(_redeliveryBuffer)) {
      _controller.add(recent);
    }
    if (_controller.hasListener) {
      _scheduleNextLivePush();
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _liveTimer?.cancel();
    _liveTimer = null;
    await _controller.close();
  }

  // ---------------------------------------------------------------------
  // Fake-only API (demo/test hooks — deliberately NOT on the contract)
  // ---------------------------------------------------------------------

  /// Simulates the server becoming unreachable: live pushes stop and every
  /// request throws [RepositoryOfflineException] until [reconnect].
  void simulateConnectionLoss() {
    _connected = false;
    _liveTimer?.cancel();
    _liveTimer = null;
  }

  /// Whether the simulated connection is currently up.
  bool get isConnected => _connected;

  // ---------------------------------------------------------------------
  // Live feed
  // ---------------------------------------------------------------------

  void _onFirstListener() {
    if (_connected && !_disposed) {
      _scheduleNextLivePush();
    }
  }

  void _onLastListenerGone() {
    _liveTimer?.cancel();
    _liveTimer = null;
  }

  void _scheduleNextLivePush() {
    _liveTimer?.cancel();
    if (!_connected || _disposed) {
      return;
    }
    _liveTimer = Timer(_randomBetween(minLiveInterval, maxLiveInterval), () {
      _emitLiveComment();
      _scheduleNextLivePush();
    });
  }

  /// Fabricates organic live activity. Weighted event mix (assignment
  /// Phase 9 requirements — every kind of arrival the engine must absorb):
  ///
  /// * 15% — brand-new root thread;
  /// * 15% — **out-of-order pair**: a parent and its child are created,
  ///   and the CHILD is pushed onto the stream first. Subscribers observe
  ///   a comment whose parent they have never seen (the parking-lot path),
  ///   then the parent arrives and adoption reunites them. Both are pushed
  ///   in the same tick so the tree converges immediately — a
  ///   parent-delayed-by-seconds variant would make every "zero orphans"
  ///   assertion in the test suite timing-dependent for no extra coverage;
  /// * 20% — **deep reply**: targets a node at depth ≥ 4 (tracked in O(1)
  ///   via [_depths]/[_deepIds]) so live traffic exercises deep branches;
  /// * 50% — ordinary reply to a uniformly random existing comment.
  void _emitLiveComment() {
    final int roll = _rng.nextInt(100);
    final DateTime now = DateTime.now();

    if (_ids.isEmpty || roll < 15) {
      // New root thread.
      _push(_insertServerRecord(
        parentId: null,
        message: _liveMessages[_rng.nextInt(_liveMessages.length)],
        createdAt: now,
      ));
      return;
    }
    if (roll < 30) {
      // Out-of-order pair: child hits the wire before its parent.
      final Comment parent = _insertServerRecord(
        parentId: _ids[_rng.nextInt(_ids.length)],
        message: _liveMessages[_rng.nextInt(_liveMessages.length)],
        createdAt: now,
      );
      final Comment child = _insertServerRecord(
        parentId: parent.id,
        message: _liveMessages[_rng.nextInt(_liveMessages.length)],
        createdAt: now.add(const Duration(milliseconds: 1)),
      );
      _push(child); // ← child first: subscribers must park it
      _push(parent);
      return;
    }
    // Deep reply when deep targets exist and the roll says so; otherwise a
    // reply to a uniformly random comment (which may itself be deep).
    final String parentId = (roll < 50 && _deepIds.isNotEmpty)
        ? _deepIds[_rng.nextInt(_deepIds.length)]
        : _ids[_rng.nextInt(_ids.length)];
    _push(_insertServerRecord(
      parentId: parentId,
      message: _liveMessages[_rng.nextInt(_liveMessages.length)],
      createdAt: now,
    ));
  }

  /// Emits [comment] to subscribers and records it in the redelivery ring.
  void _push(Comment comment) {
    if (_disposed) {
      // A request that was in flight when dispose() ran (network delay is
      // async) must not add to a closed controller.
      return;
    }
    _redeliveryBuffer.add(comment);
    if (_redeliveryBuffer.length > redeliveryBufferSize) {
      _redeliveryBuffer.removeAt(0);
    }
    _controller.add(comment);
  }

  // ---------------------------------------------------------------------
  // Dataset generation
  // ---------------------------------------------------------------------

  /// Seeds the server table with an organic tree:
  ///
  /// * ~8% root comments, the rest attached to a random earlier comment
  ///   (a preferential-attachment-ish shape: wide threads AND deep ones);
  /// * two explicit deep chains (~15 levels) so "unlimited nesting" is
  ///   exercised even on unlucky seeds;
  /// * strictly increasing timestamps — a child is always newer than its
  ///   parent, matching the invariant of real data.
  ///
  /// Order here is creation order; the *random delivery order* required by
  /// the assignment is produced by the shuffle in [fetchInitialComments].
  void _seedDatabase() {
    if (initialCommentCount == 0) {
      return;
    }
    int chainLength = min(15, initialCommentCount ~/ 8);
    if (chainLength < 3) {
      chainLength = 0; // dataset too small for meaningful chains
    }
    const int chainCount = 2;
    final int organicCount = initialCommentCount - chainLength * chainCount;

    // Spread creation over the recent past so the newest record is "now".
    DateTime timestamp = DateTime.now()
        .subtract(Duration(seconds: initialCommentCount * 220));

    for (int i = 0; i < organicCount; i++) {
      final bool isRoot = _ids.isEmpty || _rng.nextInt(100) < 8;
      _insertServerRecord(
        parentId: isRoot ? null : _ids[_rng.nextInt(_ids.length)],
        createdAt: timestamp,
      );
      timestamp = timestamp.add(Duration(seconds: 30 + _rng.nextInt(180)));
    }

    for (int chain = 0; chain < chainCount && chainLength > 0; chain++) {
      String parentId = _ids[_rng.nextInt(_ids.length)];
      for (int depth = 0; depth < chainLength; depth++) {
        final Comment link = _insertServerRecord(
          parentId: parentId,
          createdAt: timestamp,
        );
        parentId = link.id;
        timestamp = timestamp.add(Duration(seconds: 30 + _rng.nextInt(180)));
      }
    }
  }

  /// Creates a comment with a server-assigned id and stores it in the
  /// "table". The single write path — every record, seeded or live, goes
  /// through here.
  Comment _insertServerRecord({
    required String? parentId,
    required DateTime createdAt,
    String? author,
    String? message,
  }) {
    final Comment comment = Comment(
      id: 'c${_nextId++}',
      parentId: parentId,
      author: author ?? _authors[_rng.nextInt(_authors.length)],
      message: message ??
          '${_openers[_rng.nextInt(_openers.length)]} '
              '${_topics[_rng.nextInt(_topics.length)]} '
              '${_closers[_rng.nextInt(_closers.length)]}',
      createdAt: createdAt,
    );
    _database.add(comment);
    _ids.add(comment.id);
    _idSet.add(comment.id);
    // O(1) depth maintenance (parents always exist server-side before
    // children — creation order, independent of DELIVERY order).
    final int depth = parentId == null ? 0 : _depths[parentId]! + 1;
    _depths[comment.id] = depth;
    if (depth >= 4) {
      _deepIds.add(comment.id);
    }
    return comment;
  }

  // ---------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------

  Future<void> _networkDelay() =>
      Future<void>.delayed(_randomBetween(minNetworkDelay, maxNetworkDelay));

  Duration _randomBetween(Duration lower, Duration upper) {
    final int spreadMs = upper.inMilliseconds - lower.inMilliseconds;
    return Duration(
        milliseconds: lower.inMilliseconds + _rng.nextInt(spreadMs + 1));
  }

  void _ensureUsable() {
    if (_disposed) {
      throw StateError('FakeCommentRepository used after dispose()');
    }
  }

  // Content pools — varied enough for realistic search/highlight demos.
  static const List<String> _authors = <String>[
    'Aarav', 'Beatriz', 'Chen', 'Divya', 'Elena', 'Farhan', 'Grace',
    'Hiro', 'Ingrid', 'Jamal', 'Kavya', 'Liam', 'Meera', 'Noah',
    'Priya', 'Rohan', 'Sofia', 'Tariq',
  ];

  static const List<String> _openers = <String>[
    'Honestly,', 'Hot take:', 'From my experience,', 'Interesting point —',
    'I disagree:', 'Adding to this,', 'For what it is worth,',
    'Quick question:', 'This is underrated:', 'Counterpoint:',
  ];

  static const List<String> _topics = <String>[
    'the tree engine design', 'Flutter performance tuning',
    'state management with Riverpod', 'offline-first architecture',
    'lazy rendering of long lists', 'search and highlighting',
    'clean architecture layering', 'websocket reconnection handling',
    'immutable models', 'widget rebuild optimization',
  ];

  static const List<String> _closers = <String>[
    'scales surprisingly well.', 'is harder than it looks.',
    'saved us weeks of rework.', 'deserves more attention.',
    'breaks down at depth.', 'is the right tradeoff here.',
    'needs better documentation.', 'works great in production.',
  ];

  static const List<String> _liveMessages = <String>[
    'Just saw this thread — great discussion!',
    'Live update: has anyone benchmarked this at 10k comments?',
    'Following this conversation with interest.',
    'New data point: this approach worked for our team too.',
    'Late to the party, but the reconnection handling is key.',
    'Can confirm — smooth scrolling even on older devices.',
  ];
}
