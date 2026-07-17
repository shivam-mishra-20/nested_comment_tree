import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nested_comments_tree/ui/comments_app.dart';

import '../support/fake_connectivity.dart';
import '../support/test_utils.dart';

void main() {
  testWidgets('offline: banner appears and Reply is disabled; both recover '
      'when connectivity returns', (tester) async {
    final repo = makeRepo(count: 30);
    final connectivity = FakeConnectivityService();
    addTearDown(repo.dispose);
    addTearDown(connectivity.dispose);

    await tester.pumpWidget(ProviderScope(
      retry: (retryCount, error) => null,
      overrides: testOverrides(repo, connectivity: connectivity),
      child: const CommentsApp(),
    ));
    await tester.pump(const Duration(milliseconds: 10));

    TextButton replyButton() => tester.widget<TextButton>(find
        .ancestor(of: find.text('Reply').first, matching: find.byType(TextButton))
        .first);

    // Online: no banner, reply enabled. (Exact banner text — seeded
    // comments legitimately contain the word "offline".)
    const String banner = 'You\'re offline — showing cached comments.';
    expect(find.text(banner), findsNothing);
    expect(replyButton().onPressed, isNotNull);

    connectivity.emit(false);
    await tester.pump();
    await tester.pump();
    expect(find.text(banner), findsOneWidget);
    expect(replyButton().onPressed, isNull,
        reason: 'reply must be disabled while offline');

    connectivity.emit(true);
    await tester.pump();
    // Restoring connectivity auto-triggers reconnect() (Phase 12) — pump
    // its simulated network delay so no timer is pending at teardown.
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pump();
    expect(find.text(banner), findsNothing);
    expect(replyButton().onPressed, isNotNull);
  });
}
