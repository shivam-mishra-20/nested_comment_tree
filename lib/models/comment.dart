import 'package:flutter/foundation.dart' show immutable;

/// A single comment as a flat data record.
///
/// This is a pure, immutable value object — it carries no tree/hierarchy
/// behaviour. Hierarchy is expressed only through [parentId] and is
/// materialised separately as a `CommentNode` tree.
///
/// [parentId] is `null` for top-level (root) comments.
@immutable
class Comment {
  /// Creates an immutable [Comment].
  const Comment({
    required this.id,
    required this.author,
    required this.message,
    required this.createdAt,
    this.parentId,
  });

  /// Deserialises a [Comment] from a JSON map.
  ///
  /// Expects [createdAt] as an ISO-8601 string (the format produced by
  /// [toJson]). Throws a [TypeError]/[FormatException] on malformed input
  /// rather than silently substituting defaults.
  factory Comment.fromJson(Map<String, dynamic> json) {
    return Comment(
      id: json['id'] as String,
      parentId: json['parentId'] as String?,
      author: json['author'] as String,
      message: json['message'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
    );
  }

  /// Unique identifier of this comment.
  final String id;

  /// Identifier of the parent comment, or `null` if this is a root comment.
  final String? parentId;

  /// Display name of the comment's author.
  final String author;

  /// The comment's text content.
  final String message;

  /// When the comment was created.
  final DateTime createdAt;

  /// Sentinel used by [copyWith] to distinguish "not passed" from an
  /// explicit `null` for nullable fields.
  static const Object _unset = Object();

  /// Returns a copy of this comment with the given fields replaced.
  ///
  /// [parentId] may be explicitly set to `null` (e.g. promoting a reply to a
  /// root comment): `comment.copyWith(parentId: null)`.
  Comment copyWith({
    String? id,
    Object? parentId = _unset,
    String? author,
    String? message,
    DateTime? createdAt,
  }) {
    return Comment(
      id: id ?? this.id,
      parentId:
          identical(parentId, _unset) ? this.parentId : parentId as String?,
      author: author ?? this.author,
      message: message ?? this.message,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  /// Serialises this comment to a JSON map.
  ///
  /// [createdAt] is encoded as an ISO-8601 string; [parentId] is emitted as
  /// `null` for root comments.
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'parentId': parentId,
      'author': author,
      'message': message,
      'createdAt': createdAt.toIso8601String(),
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Comment &&
        other.id == id &&
        other.parentId == parentId &&
        other.author == author &&
        other.message == message &&
        other.createdAt == createdAt;
  }

  @override
  int get hashCode => Object.hash(id, parentId, author, message, createdAt);

  @override
  String toString() =>
      'Comment(id: $id, parentId: $parentId, author: $author, '
      'message: $message, createdAt: $createdAt)';
}
