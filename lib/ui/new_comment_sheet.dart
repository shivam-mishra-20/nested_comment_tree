import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/comment_tree_provider.dart';
import '../repositories/comment_repository.dart';

/// Material 3 bottom-sheet form for starting a NEW root discussion
/// (bonus feature).
///
/// Pure presentation over the existing pipeline: on a valid submit it
/// forwards ONE intent — `notifier.addReply` with no `parentId` — and the
/// optimistic-insert → server-confirm → reconcile flow from Phase 8 does
/// the rest. No new insertion logic exists anywhere in this file.
///
/// UX contract:
/// * validation (both fields required, whitespace trimmed) blocks submit;
/// * the sheet closes the moment a valid submit fires — the optimistic
///   root tile (with its "Sending…" chip) IS the visible result;
/// * failures surface as a snackbar with Retry (same pattern as replies);
/// * inputs are inherently cleared: the sheet's state is created fresh on
///   every [show] and disposed on close;
/// * a submit-once guard makes double-taps harmless.
class NewCommentSheet extends ConsumerStatefulWidget {
  /// Creates the form. Prefer [show].
  const NewCommentSheet({super.key});

  /// Opens the composer as a Material 3 modal bottom sheet.
  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true, // keyboard pushes the sheet up
      showDragHandle: true,
      builder: (_) => const NewCommentSheet(),
    );
  }

  @override
  ConsumerState<NewCommentSheet> createState() => _NewCommentSheetState();
}

class _NewCommentSheetState extends ConsumerState<NewCommentSheet> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _authorController = TextEditingController();
  final TextEditingController _messageController = TextEditingController();

  /// Set the instant a valid submission fires; every later tap is a no-op
  /// (the pop animation leaves the button hittable for a frame or two).
  bool _submitted = false;

  @override
  void dispose() {
    _authorController.dispose();
    _messageController.dispose();
    super.dispose();
  }

  void _submit() {
    if (_submitted) {
      return; // duplicate-tap guard
    }
    if (!(_formKey.currentState?.validate() ?? false)) {
      return; // validation errors are now visible inline
    }
    _submitted = true;

    final String author = _authorController.text.trim();
    final String message = _messageController.text.trim();
    // Capture before pop: this State is disposed once the sheet closes.
    final CommentTreeNotifier notifier =
        ref.read(commentTreeProvider.notifier);
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();

    Future<void> post() async {
      try {
        // parentId omitted → null → the engine files it as a NEW ROOT.
        await notifier.addReply(author: author, message: message);
      } on Exception catch (error) {
        messenger.showSnackBar(SnackBar(
          content: Text(
            error is RepositoryOfflineException
                ? 'You are offline — your comment was not posted.'
                : 'Could not post your comment. Please try again.',
          ),
          action: SnackBarAction(
            label: 'Retry',
            onPressed: () => unawaited(post()),
          ),
        ));
      }
    }

    unawaited(post());
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      // Keep the form above the keyboard.
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        bottom: MediaQuery.viewInsetsOf(context).bottom + 16,
      ),
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Start a new discussion',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const ValueKey('author-input'),
              controller: _authorController,
              autofocus: true,
              textInputAction: TextInputAction.next,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Your name',
                border: OutlineInputBorder(),
              ),
              validator: (value) => (value ?? '').trim().isEmpty
                  ? 'Please enter your name'
                  : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const ValueKey('message-input'),
              controller: _messageController,
              minLines: 2,
              maxLines: 6, // long messages scroll within the field
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Comment',
                hintText: 'What do you want to discuss?',
                border: OutlineInputBorder(),
              ),
              validator: (value) => (value ?? '').trim().isEmpty
                  ? 'Please write a comment'
                  : null,
            ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: _submit,
                icon: const Icon(Icons.add_comment_outlined, size: 18),
                label: const Text('Post'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
