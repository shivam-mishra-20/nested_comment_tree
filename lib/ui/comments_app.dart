import 'package:flutter/material.dart';

import 'comments_screen.dart';

/// Root widget: Material 3 theming (light + dark from one seed) and the
/// comments screen. Kept free of business logic — providers are wired by
/// `ProviderScope` in `main.dart` (and overridden wholesale in tests).
class CommentsApp extends StatelessWidget {
  /// Creates the app shell.
  const CommentsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Nested Comments',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.indigo),
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.indigo,
        brightness: Brightness.dark,
      ),
      home: const CommentsScreen(),
    );
  }
}
