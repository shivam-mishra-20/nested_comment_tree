import 'package:connectivity_plus/connectivity_plus.dart';

/// Device-level connectivity abstraction.
///
/// Wraps `connectivity_plus` behind an interface for two reasons:
/// * tests inject a controllable fake (no platform channels in the suite);
/// * the rest of the app speaks `bool` (online/offline), not the plugin's
///   transport taxonomy (wifi/mobile/ethernet/vpn/…), which it has no
///   business knowing.
///
/// Note the layering: this reports the DEVICE's network status. Whether the
/// backend is reachable is the repository's concern ([reconnect] flows).
/// The two failure modes are related but distinct — a device can be online
/// while the server is down.
abstract interface class ConnectivityService {
  /// `true` = some network transport is available. Distinct events only.
  Stream<bool> get onStatusChanged;
}

/// Production implementation backed by `connectivity_plus`.
class PlusConnectivityService implements ConnectivityService {
  /// Creates the service; [connectivity] is injectable for plugin-level
  /// testing, defaulting to the real plugin.
  PlusConnectivityService([Connectivity? connectivity])
      : _connectivity = connectivity ?? Connectivity();

  final Connectivity _connectivity;

  /// Online = ANY transport other than `none` (the plugin reports a list —
  /// e.g. `[wifi, vpn]`).
  static bool _isOnline(List<ConnectivityResult> results) =>
      results.any((result) => result != ConnectivityResult.none);

  @override
  Stream<bool> get onStatusChanged =>
      _connectivity.onConnectivityChanged.map(_isOnline).distinct();
}
