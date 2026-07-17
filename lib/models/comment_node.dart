import 'package:flutter/foundation.dart' show listEquals;

import 'comment.dart';

/// A node in the materialised comment tree.
///
/// Wraps an immutable [Comment] with the structural links ([parent],
/// [children]) and the UI expansion state ([isExpanded]) needed to render a
/// nested thread.
///
/// ## Mutability
///
/// A bidirectional tree (parent ⇄ children) cannot be built with fully
/// `final` links — one side must be linked after construction. The design
/// here is deliberate:
///
/// * [comment] — reassignable slot holding an immutable [Comment] value, so
///   edits can be applied in place without replacing the node (which would
///   break references held by the tree engine and the UI).
/// * [children] — `final` reference to a growable list, populated while the
///   tree is assembled.
/// * [parent] — mutable, linked by the tree builder after the child is
///   created.
/// * [isExpanded] — mutable UI state, toggled by collapse/expand.
class CommentNode {
  /// Creates a tree node for [comment].
  ///
  /// [children] defaults to a new empty growable list; [isExpanded]
  /// defaults to `true` (threads start fully expanded).
  CommentNode({
    required this.comment,
    this.parent,
    List<CommentNode>? children,
    this.isExpanded = true,
  }) : children = children ?? <CommentNode>[];

  /// Recursively deserialises a node (and its whole subtree) from a JSON map.
  ///
  /// [parent] is intentionally absent from the JSON (it would create a
  /// cycle); each child's [parent] link is re-established here instead.
  factory CommentNode.fromJson(Map<String, dynamic> json) {
    final CommentNode node = CommentNode(
      comment: Comment.fromJson(json['comment'] as Map<String, dynamic>),
      isExpanded: json['isExpanded'] as bool? ?? true,
    );
    final List<dynamic> childrenJson =
        json['children'] as List<dynamic>? ?? const <dynamic>[];
    for (final dynamic childJson in childrenJson) {
      final CommentNode child =
          CommentNode.fromJson(childJson as Map<String, dynamic>);
      child.parent = node;
      node.children.add(child);
    }
    return node;
  }

  /// The comment this node represents.
  ///
  /// The [Comment] value itself is immutable; this slot is reassignable so
  /// the tree engine can apply edits (new [Comment.copyWith] values) in
  /// place, preserving the node's identity and its structural links.
  Comment comment;

  /// The parent node, or `null` if this is a root node.
  ///
  /// Linked by the tree builder after construction — see the class docs.
  CommentNode? parent;

  /// Direct replies to [comment], in display order.
  final List<CommentNode> children;

  /// Whether this node's [children] are currently shown in the UI.
  bool isExpanded;

  /// Sentinel used by [copyWith] to distinguish "not passed" from an
  /// explicit `null` [parent].
  static const Object _unset = Object();

  /// Returns a copy of this node with the given fields replaced.
  ///
  /// The copy is shallow: [children] is reused (or replaced) by reference,
  /// and the children's own [parent] links are **not** re-pointed at the
  /// copy — re-linking is the tree builder's responsibility. [parent] may be
  /// explicitly set to `null` via `copyWith(parent: null)`.
  CommentNode copyWith({
    Comment? comment,
    Object? parent = _unset,
    List<CommentNode>? children,
    bool? isExpanded,
  }) {
    return CommentNode(
      comment: comment ?? this.comment,
      parent:
          identical(parent, _unset) ? this.parent : parent as CommentNode?,
      children: children ?? this.children,
      isExpanded: isExpanded ?? this.isExpanded,
    );
  }

  /// Recursively serialises this node and its whole subtree to a JSON map.
  ///
  /// [parent] is deliberately excluded to keep the output acyclic; it is
  /// restored by [CommentNode.fromJson].
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'comment': comment.toJson(),
      'isExpanded': isExpanded,
      'children':
          children.map((CommentNode child) => child.toJson()).toList(),
    };
  }

  /// Deep structural equality over [comment], [isExpanded] and [children].
  ///
  /// [parent] is intentionally excluded — including it would recurse
  /// parent → child → parent forever.
  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CommentNode &&
        other.comment == comment &&
        other.isExpanded == isExpanded &&
        listEquals(other.children, children);
  }

  @override
  int get hashCode =>
      Object.hash(comment, isExpanded, Object.hashAll(children));

  @override
  String toString() =>
      'CommentNode(comment: ${comment.id}, isExpanded: $isExpanded, '
      'children: ${children.length})';
}
