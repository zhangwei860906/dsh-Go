import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/read_list_identity.dart';
import '../../update/release_desk.dart';

/// The active host's authenticated HTTP connection, or null when the phone is
/// not connected to a Studio that can answer for the desk.
final releaseDeskWireProvider = Provider<ReleaseDeskWire?>((ref) {
  final live = ref.watch(readListLiveConnectionProvider);
  final carrier = live?.client.carrier;
  // Use the selected host's remote projection for SSH/relay. Older HTTP
  // profiles can still read their own desk when the projection isn't mounted.
  if (live != null && !live.isLocal && carrier != null && carrier.allowsEndpoint('settings/pawReleaseNotice')) {
    return ReleaseDeskRemoteWire(
      live.client,
      legacyHttp: carrier is DshHttpCarrier ? ReleaseDeskHttpWire(carrier.connection) : null,
    );
  }
  if (carrier is DshHttpCarrier) return ReleaseDeskHttpWire(carrier.connection);
  return null;
});
