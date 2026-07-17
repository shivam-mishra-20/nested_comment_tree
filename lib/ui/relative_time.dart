/// Compact relative-time formatting for comment timestamps ("now", "5m",
/// "3h", "2d", "4w"). Pure function — trivially unit-testable, no state.
///
/// [now] is injectable for tests; production callers omit it.
String relativeTime(DateTime time, {DateTime? now}) {
  final Duration delta = (now ?? DateTime.now()).difference(time);
  if (delta.inSeconds < 60) {
    return 'now';
  }
  if (delta.inMinutes < 60) {
    return '${delta.inMinutes}m';
  }
  if (delta.inHours < 24) {
    return '${delta.inHours}h';
  }
  if (delta.inDays < 7) {
    return '${delta.inDays}d';
  }
  return '${delta.inDays ~/ 7}w';
}
