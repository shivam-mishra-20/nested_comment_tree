import 'dart:async';

import 'package:nested_comments_tree/services/connectivity_service.dart';

/// Controllable [ConnectivityService] for tests — no platform channels.
class FakeConnectivityService implements ConnectivityService {
  final StreamController<bool> _controller =
      StreamController<bool>.broadcast();

  @override
  Stream<bool> get onStatusChanged => _controller.stream;

  /// Simulates a device connectivity change.
  void emit(bool online) => _controller.add(online);

  Future<void> dispose() => _controller.close();
}
