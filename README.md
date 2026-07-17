# Nested Comments Tree

A production-architected Flutter app for unlimited-depth threaded comments, built for a
Full Stack Developer assessment. The core is an **incremental in-memory tree engine** that
converges to a correct tree no matter how out-of-order the data arrives — children before
parents, duplicates, reconnect re-deliveries — without ever rebuilding the tree.

## Assignment requirements → where they live

| Requirement | Implementation | Verified by |
|---|---|---|
| Unlimited nested comments | Recursive `CommentTile`, engine has no depth limit | 5000-node structural audit, 15-deep chains |
| Random API ordering / parent after child | Engine "parking lot" (`waitingChildren`) with amortized O(1) adoption | Reversed-chain & shuffled-arrival tests |
| Independent expand/collapse (animated) | Per-node state in the engine + per-tile provider; `_ExpandableReplies` unbuilds collapsed subtrees at rest | Notification-counter & ticker-idleness tests |
| Reply anywhere | Inline composer at any depth, **optimistic insert → server reconcile → rollback** | Optimistic/rollback/retry tests |
| Live updates every 2–5 s | Repository push stream incl. deliberate child-before-parent pairs and deep replies | Out-of-order live-feed tests |
| Search + highlight | Debounced (300 ms) search over author+message, in-place span highlighting, auto-expands ancestors of matches | Search widget tests |
| Offline detection | `connectivity_plus` behind a service interface: banner, reply disabled, updates paused, **auto-reconnect** | Connectivity provider + widget tests |
| No TreeView package | Hand-built engine + recursive widgets | — |
| **Bonus:** start new root discussions | FAB → M3 bottom sheet (validated form) → the same optimistic pipeline with `parentId = null` | New-comment widget tests |

## Architecture

Lightweight clean architecture, one direction of dependencies, no codegen:

```
        ┌────────────────────────── UI (lib/ui) ──────────────────────────┐
        │  CommentsScreen · CommentTile (recursive) · search · composer   │
        └──────────────────────────────┬───────────────────────────────---┘
                                       │ watches providers, forwards intents
        ┌──────────────────────────────▼──────────────────────────────────┐
        │              Application layer (lib/providers)                  │
        │  CommentTreeNotifier — single writer of the engine              │
        │  search / composer-target / connectivity providers              │
        └───────┬───────────────────────────────┬─────────────────────────┘
                │ owns                          │ depends on (interfaces)
        ┌───────▼─────────┐            ┌────────▼─────────────────────────┐
        │  Tree engine    │            │  CommentRepository (contract)    │
        │  (lib/engine)   │            │  └ FakeCommentRepository (impl)  │
        └───────┬─────────┘            │  ConnectivityService (contract)  │
                │                      │  └ connectivity_plus impl        │
        ┌───────▼─────────┐            └──────────────────────────────────┘
        │ Models (lib/models): Comment (immutable), CommentNode           │
        └─────────────────────────────────────────────────────────────────┘
```

**Swapping in a real backend changes one line** (`commentRepositoryProvider`): the contract
is shaped like real infrastructure (snapshot `GET` + push tail + server-assigned identity +
at-least-once `reconnect()`), and it deliberately promises *weak* delivery guarantees —
disorder and duplicates — because the engine absorbs both. The fake backend is rude on
purpose so a real one can only behave better.

### The tree engine (the heart)

- `Map<String, CommentNode>` index → O(1) lookup/dedup; `Map<String, List<CommentNode>>`
  parking lot → children arriving before their parent wait, keyed by the missing id, and are
  adopted in amortized O(1) when it lands.
- **Never rebuilds**: every operation is an incremental mutation; node references are stable
  for the lifetime of the tree (what makes minimal-rebuild UI possible).
- Handles corrupt data: self-parenting rejected, 3-record **cycles detected and
  quarantined** (O(depth) guard), deletion of never-arrived parents purges orphans.
- Pure Dart, framework-free, iterative traversals (no recursion → no stack overflow at depth).

### Rebuild scoping (three signals, all proven by notification-counter tests)

| Signal | Changes when | Who watches |
|---|---|---|
| `rootsRevision` | the root list itself changes | the outer `ListView` only |
| `subtreeRevision(rootId)` | anything structural inside that thread | that thread's item only |
| per-tile family booleans (expanded / matched / pending / composing) | that tile's value flips | that tile only |

Net effect: a live reply deep in thread X rebuilds exactly thread X's visible tiles; a
toggle rebuilds one tile subtree; collapsed branches are **unbuilt** (not hidden), and the
expand/collapse animation keeps that invariant (subtree is released the moment the close
animation completes; all tickers idle at rest — asserted via `transientCallbackCount`).

## Performance (measured, debug-mode test VM)

| Operation | Result |
|---|---|
| 10,000 shuffled inserts (worst-case order) | 20 ms total — **2.07 µs/insert** |
| Search across 10,000 comments | **4.47 ms/query** |
| 20,000 expansion toggles | 3 ms |
| Remove 3,375-node subtree | 3.9 ms |
| First data frame, real app @ 500 comments | ~1.7 s (debug VM; release is 5–10× faster) |
| Expansion-toggle frame @ 500 comments | 24 ms |

Benchmarks live in `test/benchmark/` with generous regression ceilings (they guard
order-of-magnitude regressions, not microseconds).

## Key design decisions

- **String ids** (UUID-shaped), not ints — matches real backends.
- **Server assigns identity**: optimistic replies insert a `local-N` temp node instantly,
  then reconcile to the confirmed record (or roll back with a Retry affordance). Engine
  idempotency makes the confirmation echo race-free.
- **Linear-scan search** over an inverted index — defended with numbers (4.5 ms @ 10k) and a
  preserved seam (`engine.search`) if scale ever demands indexing. Indexing would tax the
  hot insert path to speed up a debounced human action.
- **Subtree deletion** semantics (like mainstream comment systems); tombstones can layer on
  top via `updateComment` without engine changes.
- **App-layer connectivity reactions use a raw stream subscription**, not a provider listen:
  auto-reconnect must not depend on presentation happening to watch the provider chain
  (Riverpod 3 pauses unlistened providers). `isOnlineProvider` remains the UI-facing signal.
- **Model `fromJson`/`toJson`/`copyWith`** are dormant in-app by design: they are the wire
  format for the future REST/WebSocket repository, and are contract-tested.

## Getting started

```bash
flutter pub get
flutter run                # any device/emulator; web is enabled too
flutter test               # full suite (~90 tests incl. benchmarks)
flutter analyze
```

No codegen, no environment variables, no backend needed — the fake repository seeds 500
comments and starts pushing live updates every 2–5 seconds.

## Testing

~90 tests across five suites: engine unit tests (out-of-order arrival, cycles, scale audit),
repository behavior (delivery-order guarantees asserted, at-least-once reconnect),
provider tests (including **rebuild proofs** via notification counters), widget tests
(driving the real element tree: optimistic replies, rollback+retry, search highlight and
reveal, offline banner), and benchmarks. Fakes are the production classes reconfigured to
millisecond timings with seeded randomness — no test-only code paths.

## Known limitations (deliberate scope)

- Search reveals matches but does not yet scroll to them (next/prev navigation planned).
- Relative timestamps refresh on rebuild rather than ticking per minute.
- The composer author is hardcoded (`You`) — no auth concept in the assignment.
- No CI workflow in this repository yet.

## AI Usage Disclosure

This project was developed in a **human-directed, AI-assisted** workflow using Anthropic's
Claude (via Claude Code). Scope of assistance:

- The AI produced implementation code, tests, and inline documentation across a phased
  build (models → engine → repository → state → UI → search/offline/perf), acting as a
  pair programmer.
- The human author directed the architecture phase-by-phase, set the requirements and
  constraints for each phase, reviewed every phase before approving the next, and made the
  product decisions (id strategy, deletion semantics, optimistic-reply UX, search behavior).
- All claims in this README are backed by the committed test suite rather than by the
  authoring process: every design property described above (ordering tolerance, rebuild
  scoping, idle animation cost, benchmark figures) is asserted by tests that run with
  `flutter test`.

This disclosure is provided so reviewers can weigh the work accordingly.
