import 'package:http/http.dart' as http;

import '../client/client_events.dart';
import '../client_session.dart';
import '../constants.dart' as constants;
import '../errors.dart';
import '../logger.dart';
import '../types.dart';
import 'retry_of_a_failed_request.dart';

/// Calculates how long to wait before the reconnection attempt numbered
/// [attempt] (1-based).
typedef ConnectionRetryDelay = Duration Function(int attempt);

/// Everything a [Transport] needs to reach the ConfigDirector server.
final class TransportOptions {
  TransportOptions({
    required this.clientSdkKey,
    required this.baseUrl,
    required this.metaContext,
    required this.clientSession,
    required this.logger,
    this.connectionRetryDelay,
    this.httpClient,
    this.pollingInterval = constants.defaultPollingInterval,
    this.randomFraction = randomFractionBelowOne,
  });

  final String clientSdkKey;
  final Uri baseUrl;

  /// Identifies the SDK and the host application. The client replaces it once
  /// the app name and version have been resolved from the platform, which
  /// happens before the first [Transport.connect].
  SdkMetaContext metaContext;

  ClientSession clientSession;

  final ConfigDirectorLogger logger;
  final ConnectionRetryDelay? connectionRetryDelay;

  /// An HTTP client to send requests with. When omitted, the transport creates
  /// and owns its own.
  final http.Client? httpClient;

  final Duration pollingInterval;

  final RandomFraction randomFraction;

  /// Builds the request payload shared by every transport.
  Map<String, Object?> buildPayload(
    ConfigDirectorContext context, {
    String? lastUpdateTimestamp,
  }) => {
    'givenContext': context.toJson(),
    'metaContext': metaContext.toJson(),
    'clientSdkKey': clientSdkKey,
    'instanceId': clientSession.instanceId,
    if (clientSession.ephemeral) 'ephemeral': true,
    if (lastUpdateTimestamp != null) 'lastUpdateTimestamp': lastUpdateTimestamp,
  };
}

/// How a [Transport.connect] call ended.
enum ConnectOutcome {
  /// The connection is established, or the transport is still trying to
  /// establish it after a transient failure or a timeout.
  connected,

  rejected,

  failedFatally,
}

/// Retrieves config state from the ConfigDirector server and publishes it on
/// [configSets].
abstract interface class Transport {
  /// Emits every config set received from the server.
  Stream<ConfigSet> get configSets;

  Stream<ConfigDirectorConnectionException> get connectionRejections;

  /// [ConnectOutcome.connected] does not imply config state was received; that
  /// arrives on [configSets].
  Future<ConnectOutcome> connect(
    ConfigDirectorContext context,
    Duration timeout,
    ClientConnectAction action,
  );

  /// Closes the connection without releasing the transport. It can be
  /// reconnected by calling [connect] again.
  void close();

  /// Closes the connection and releases every resource held by the transport.
  void dispose();
}
