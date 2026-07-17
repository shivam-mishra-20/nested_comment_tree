import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:nested_comments_tree/engine/comment_tree_engine.dart';
import 'package:nested_comments_tree/models/comment.dart';
import 'package:nested_comments_tree/models/comment_node.dart';

/// Shorthand factory for test comments.
Comment c(
  String id, {
  String? parent,
  String author = 'author',
  String message = 'message',
}) {
  return Comment(
    id: id,
    parentId: parent,
    author: author,
    message: message,
    createdAt: DateTime(2026),
  );
}

void main() {
  late CommentTreeEngine engine;

  setUp(() => engine = CommentTreeEngine());

  group('insertComment — in-order arrival', () {
    test('roots are appended in arrival order', () {
      final a = engine.insertComment(c('a'));
      final b = engine.insertComment(c('b'));
      expect(engine.getRoots(), [a, b]);
      expect(engine.nodeCount, 2);
      expect(engine.orphanCount, 0);
    });

    test('child links under an existing parent, wired both ways', () {
      final parent = engine.insertComment(c('p'));
      final child = engine.insertComment(c('c', parent: 'p'));
      expect(parent.children, [child]);
      expect(child.parent, same(parent));
      expect(engine.getRoots(), [parent]);
    });

    test('getRoots is unmodifiable', () {
      engine.insertComment(c('a'));
      expect(() => engine.getRoots().clear(), throwsUnsupportedError);
    });
  });

  group('insertComment — out-of-order arrival', () {
    test('child before parent is parked, then adopted preserving reference',
        () {
      final child = engine.insertComment(c('c', parent: 'p'));
      // Parked: indexed but invisible.
      expect(engine.getRoots(), isEmpty);
      expect(engine.orphanCount, 1);
      expect(engine.findNode('c'), same(child));

      final parent = engine.insertComment(c('p'));
      // Adopted: same object, now attached.
      expect(engine.orphanCount, 0);
      expect(parent.children, [same(child)]);
      expect(child.parent, same(parent));
      expect(engine.getRoots(), [parent]);
    });

    test('deep chain arriving fully reversed converges', () {
      // e → d → c → b → a(root), delivered leaf-first.
      engine.insertComment(c('e', parent: 'd'));
      engine.insertComment(c('d', parent: 'c'));
      engine.insertComment(c('c', parent: 'b'));
      engine.insertComment(c('b', parent: 'a'));
      engine.insertComment(c('a'));

      expect(engine.orphanCount, 0);
      expect(engine.getRoots().map((n) => n.comment.id), ['a']);
      // Walk down the chain.
      var node = engine.getRoots().single;
      for (final expected in ['b', 'c', 'd', 'e']) {
        node = node.children.single;
        expect(node.comment.id, expected);
      }
    });

    test('multiple orphans are adopted in arrival order', () {
      engine.insertComment(c('c1', parent: 'p'));
      engine.insertComment(c('c2', parent: 'p'));
      final parent = engine.insertComment(c('p'));
      expect(parent.children.map((n) => n.comment.id), ['c1', 'c2']);
    });
  });

  group('insertComment — corrupt & duplicate data', () {
    test('duplicate id is idempotent and preserves local state', () {
      final first = engine.insertComment(c('a', message: 'original'));
      engine.collapse('a');
      final second = engine.insertComment(c('a', message: 'resent'));
      expect(second, same(first));
      expect(first.comment.message, 'original'); // not clobbered
      expect(first.isExpanded, isFalse); // local state preserved
      expect(engine.nodeCount, 1);
    });

    test('self-parenting record throws ArgumentError', () {
      expect(
        () => engine.insertComment(c('x', parent: 'x')),
        throwsArgumentError,
      );
      expect(engine.nodeCount, 0);
    });

    test('cyclic record set is quarantined, tree stays acyclic', () {
      // o waits for p; x attaches under o; p arrives claiming x as parent.
      // Adopting o under p would close the cycle o → x → p → o.
      engine.insertComment(c('o', parent: 'p'));
      engine.insertComment(c('x', parent: 'o'));
      engine.insertComment(c('p', parent: 'x'));

      // The cyclic cluster is unattached (nothing renderable), but the
      // engine terminated and every parent chain is finite.
      expect(engine.getRoots(), isEmpty);
      for (final id in ['o', 'x', 'p']) {
        var hops = 0;
        for (CommentNode? n = engine.findNode(id); n != null; n = n.parent) {
          hops++;
          expect(hops, lessThanOrEqualTo(3), reason: 'cycle detected');
        }
      }
    });
  });

  group('addReply', () {
    test('throws StateError for an unknown parent', () {
      expect(() => engine.addReply(c('r', parent: 'ghost')),
          throwsStateError);
    });

    test('expands the parent so the reply is visible', () {
      engine.insertComment(c('p'));
      engine.collapse('p');
      final reply = engine.addReply(c('r', parent: 'p'));
      final parent = engine.findNode('p')!;
      expect(parent.isExpanded, isTrue);
      expect(parent.children, [reply]);
    });

    test('top-level reply (no parent) becomes a root', () {
      final reply = engine.addReply(c('r'));
      expect(engine.getRoots(), [reply]);
    });
  });

  group('removeComment', () {
    test('removes a leaf and detaches it from its parent', () {
      engine.insertComment(c('p'));
      engine.insertComment(c('l', parent: 'p'));
      expect(engine.removeComment('l'), isTrue);
      expect(engine.findNode('l'), isNull);
      expect(engine.findNode('p')!.children, isEmpty);
    });

    test('cascades: whole subtree is unindexed', () {
      engine.insertComment(c('root'));
      engine.insertComment(c('a', parent: 'root'));
      engine.insertComment(c('b', parent: 'a'));
      engine.insertComment(c('c', parent: 'b'));

      expect(engine.removeComment('a'), isTrue);
      expect(engine.nodeCount, 1); // only 'root' remains
      for (final id in ['a', 'b', 'c']) {
        expect(engine.findNode(id), isNull);
      }
    });

    test('removes a root from the root list', () {
      engine.insertComment(c('a'));
      engine.insertComment(c('b'));
      engine.removeComment('a');
      expect(engine.getRoots().map((n) => n.comment.id), ['b']);
    });

    test('removes a parked orphan from the parking lot', () {
      engine.insertComment(c('orphan', parent: 'missing'));
      expect(engine.removeComment('orphan'), isTrue);
      expect(engine.orphanCount, 0);
      // The parent arriving later must NOT resurrect the orphan.
      final parent = engine.insertComment(c('missing'));
      expect(parent.children, isEmpty);
    });

    test('deleting a never-arrived parent purges its parked children', () {
      engine.insertComment(c('c1', parent: 'ghost'));
      engine.insertComment(c('c2', parent: 'ghost'));
      engine.insertComment(c('gc', parent: 'c1')); // attached under parked c1
      expect(engine.removeComment('ghost'), isTrue);
      expect(engine.nodeCount, 0);
      expect(engine.orphanCount, 0);
    });

    test('unknown id with no parked children returns false', () {
      expect(engine.removeComment('nope'), isFalse);
    });
  });

  group('updateComment', () {
    test('edits the payload in place, preserving node and children', () {
      engine.insertComment(c('p', message: 'before'));
      engine.insertComment(c('c', parent: 'p'));
      final before = engine.findNode('p')!;
      final updated = engine.updateComment('p', message: 'after');
      expect(updated, same(before)); // reference preserved
      expect(before.comment.message, 'after');
      expect(before.children.single.comment.id, 'c'); // structure intact
    });

    test('returns null for an unknown id', () {
      expect(engine.updateComment('nope', message: 'x'), isNull);
    });
  });

  group('search', () {
    test('is case-insensitive over message and author', () {
      engine.insertComment(c('a', message: 'Hello World'));
      engine.insertComment(c('b', author: 'WorldTraveler'));
      engine.insertComment(c('d', message: 'unrelated'));
      final ids = engine.search('world').map((n) => n.comment.id);
      expect(ids, unorderedEquals(['a', 'b']));
    });

    test('blank query returns empty', () {
      engine.insertComment(c('a'));
      expect(engine.search('   '), isEmpty);
    });

    test('excludes parked nodes until their parent arrives', () {
      engine.insertComment(c('orphan', parent: 'p', message: 'findme'));
      expect(engine.search('findme'), isEmpty);
      engine.insertComment(c('p'));
      expect(engine.search('findme'), hasLength(1));
    });
  });

  group('expand / collapse / expandPathTo', () {
    test('toggle expansion state, false for unknown ids', () {
      engine.insertComment(c('a'));
      expect(engine.collapse('a'), isTrue);
      expect(engine.findNode('a')!.isExpanded, isFalse);
      expect(engine.expand('a'), isTrue);
      expect(engine.findNode('a')!.isExpanded, isTrue);
      expect(engine.expand('nope'), isFalse);
      expect(engine.collapse('nope'), isFalse);
    });

    test('expandPathTo expands every ancestor, not the node itself', () {
      engine.insertComment(c('a'));
      engine.insertComment(c('b', parent: 'a'));
      engine.insertComment(c('d', parent: 'b'));
      engine.collapse('a');
      engine.collapse('b');
      engine.collapse('d');

      expect(engine.expandPathTo('d'), isTrue);
      expect(engine.findNode('a')!.isExpanded, isTrue);
      expect(engine.findNode('b')!.isExpanded, isTrue);
      expect(engine.findNode('d')!.isExpanded, isFalse); // untouched
    });
  });

  group('integrity at scale', () {
    test('5000-node random tree, fully shuffled arrival, converges', () {
      const int total = 5000;
      final Random rng = Random(42); // seeded: deterministic test
      final List<Comment> comments = <Comment>[
        for (int i = 0; i < total; i++)
          c(
            '$i',
            // ~10% roots; otherwise a random earlier node as parent —
            // yields organic depth including long chains.
            parent: i == 0 || rng.nextInt(10) == 0
                ? null
                : '${rng.nextInt(i)}',
          ),
      ]..shuffle(rng);

      for (final comment in comments) {
        engine.insertComment(comment);
      }

      expect(engine.nodeCount, total);
      expect(engine.orphanCount, 0); // everything adopted

      // Full structural audit: every node reachable from the roots exactly
      // once, with consistent bidirectional links.
      final Set<String> seen = <String>{};
      final List<CommentNode> stack = <CommentNode>[...engine.getRoots()];
      while (stack.isNotEmpty) {
        final CommentNode node = stack.removeLast();
        expect(seen.add(node.comment.id), isTrue,
            reason: 'node visited twice — cycle or duplicate link');
        for (final CommentNode child in node.children) {
          expect(child.parent, same(node),
              reason: 'broken parent back-reference');
          stack.add(child);
        }
      }
      expect(seen.length, total, reason: 'unreachable nodes exist');
    });
  });
}
