import 'package:flutter_test/flutter_test.dart';
import 'package:nested_comments_tree/models/comment.dart';
import 'package:nested_comments_tree/models/comment_node.dart';

/// Model-layer contract tests.
///
/// `fromJson`/`toJson`/`copyWith` are the wire-format surface for the
/// future REST repository (assignment Phase 1 requirement) — dormant in
/// the app today, but a kept contract must be a tested contract.
void main() {
  Comment sample({String id = 'c1', String? parentId}) => Comment(
        id: id,
        parentId: parentId,
        author: 'Ada',
        message: 'hello world',
        createdAt: DateTime.utc(2026, 7, 17, 12, 30),
      );

  group('Comment', () {
    test('toJson → fromJson round-trips every field (nullable parent too)',
        () {
      for (final original in [sample(), sample(id: 'c2', parentId: 'c1')]) {
        final restored = Comment.fromJson(original.toJson());
        expect(restored, equals(original));
        expect(restored.hashCode, original.hashCode);
        expect(restored.createdAt, original.createdAt);
      }
    });

    test('copyWith replaces only what is passed', () {
      final edited = sample(parentId: 'c0').copyWith(message: 'edited');
      expect(edited.message, 'edited');
      expect(edited.id, 'c1');
      expect(edited.parentId, 'c0');
      expect(edited.author, 'Ada');
    });

    test('copyWith can explicitly null out parentId (sentinel pattern)', () {
      final promoted = sample(parentId: 'c0').copyWith(parentId: null);
      expect(promoted.parentId, isNull);
      // And NOT passing it preserves the existing value.
      expect(sample(parentId: 'c0').copyWith().parentId, 'c0');
    });

    test('value equality is field-based, not identity-based', () {
      expect(sample(), equals(sample()));
      expect(sample(), isNot(equals(sample(id: 'other'))));
    });
  });

  group('CommentNode', () {
    CommentNode tree() {
      final root = CommentNode(comment: sample(), isExpanded: false);
      final child =
          CommentNode(comment: sample(id: 'c2', parentId: 'c1'));
      child.parent = root;
      root.children.add(child);
      return root;
    }

    test('toJson → fromJson round-trips the subtree and RE-LINKS parents '
        '(parent is excluded from JSON to keep it acyclic)', () {
      final restored = CommentNode.fromJson(tree().toJson());
      expect(restored, equals(tree()), reason: 'deep structural equality');
      expect(restored.isExpanded, isFalse);
      expect(restored.children.single.parent, same(restored),
          reason: 'parent links restored by fromJson');
      expect(restored.parent, isNull);
    });

    test('equality is deep over children and excludes parent (no cycles)',
        () {
      final a = tree();
      final b = tree();
      expect(a, equals(b));
      b.children.single.isExpanded = false;
      expect(a, isNot(equals(b)));
    });

    test('copyWith is shallow and supports explicitly nulling the parent',
        () {
      final root = tree();
      final child = root.children.single;
      final detached = child.copyWith(parent: null);
      expect(detached.parent, isNull);
      expect(detached.comment, same(child.comment));
      expect(identical(detached.children, child.children), isTrue,
          reason: 'documented shallow copy: children reused by reference');
      // Not passing parent preserves it.
      expect(child.copyWith(isExpanded: false).parent, same(root));
    });
  });
}
