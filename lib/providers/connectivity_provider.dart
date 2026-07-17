import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/connectivity_service.dart';

/// DI seam for device connectivity — tests override this with a
/// controllable fake, mirroring `commentRepositoryProvider`.
final connectivityServiceProvider = Provider<ConnectivityService>((ref) {
  return PlusConnectivityService();
});

/// Raw connectivity event stream as an [AsyncValue].
final connectivityStatusProvider = StreamProvider<bool>((ref) {
  return ref.watch(connectivityServiceProvider).onStatusChanged;
});

/// The single question the app actually asks: are we online?
///
/// Optimistic before the first event (and if the platform stream errors,
/// e.g. in unit tests without plugins): assume online — the repository's
/// own error handling covers the case where that assumption is wrong.
final isOnlineProvider = Provider<bool>((ref) {
  return ref.watch(connectivityStatusProvider).value ?? true;
});
