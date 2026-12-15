import 'dart:async';
import 'dart:convert';

import '../client/client_events.dart';
import '../errors.dart';
import '../eventsource/eventsource.dart';
import '../logger.dart';
import '../types.dart';
import 'retry_of_a_failed_request.dart';
import 'transport.dart';

/// A [Transport] that keeps a server-sent events connection open, receiving
/// config state as soon as it changes on the server.
final class StreamingTransport implements Transport {
  StreamingTransport(TransportOptions options)
    : _options = options,
      _logger = options.logger,
      _url = options.baseUrl.resolve('client/sse/v1');

  final TransportOptions _options;
  final ConfigDirectorLogger _logger;
  final Uri _url;

  final StreamController<ConfigSet> _configSets =
      StreamController<ConfigSet>.broadcast();
  final StreamController<ConfigDirectorConnectionException>
  _connectionRejections =
      StreamController<ConfigDirectorConnectionException>.broadcast(sync: true);

  EventSourceClient? _eventSource;
  StreamSubscription<EventSourceMessage>? _messagesSubscription;
  StreamSubscription<Object>? _errorsSubscription;
  StreamSubscription<ReadyState>? _readyStateSubscription;
  int _rejectionsInARow = 0;

  @override
  Stream<ConfigSet> get configSets => _configSets.stream;

  @override
  Stream<ConfigDirectorConnectionException> get connectionRejections =>
      _connectionRejections.stream;

  @override
  Future<ConnectOutcome> connect(
    ConfigDirectorContext context,
    Duration timeout,
    ClientConnectAction action,
  ) async {
    _releaseEventSource();

    final connected = Completer<ConnectOutcome>();
    var applicationAskedForTheRequest = true;

    final eventSource = EventSourceClient(
      url: _url,
      method: 'POST',
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(_options.buildPayload(context)),
      client: _options.httpClient,
      calculateReconnectDelay: (state) {
        final wait = _waitAfterAFailedAttempt(
          state,
          applicationAskedForTheRequest: applicationAskedForTheRequest,
          connected: connected,
        );
        applicationAskedForTheRequest = false;
        return wait;
      },
    );
    _eventSource = eventSource;

    _messagesSubscription = eventSource.messages.listen(
      (message) => _dispatchMessage(message.data),
    );
    _errorsSubscription = eventSource.errors.listen(
      (error) => _logger.debug('[StreamingTransport] Error', error),
    );

    _readyStateSubscription = eventSource.readyStates.listen((state) {
      if (state != ReadyState.open) {
        return;
      }
      _rejectionsInARow = 0;
      applicationAskedForTheRequest = false;
      if (!connected.isCompleted) {
        _logger.debug('[StreamingTransport] Connected');
        connected.complete(ConnectOutcome.connected);
      }
    });
    eventSource.connect();

    final timeoutTimer = Timer(timeout, () {
      if (!connected.isCompleted) {
        connected.complete(ConnectOutcome.connected);
      }
    });

    try {
      return await connected.future;
    } finally {
      timeoutTimer.cancel();
    }
  }

  Duration _waitAfterAFailedAttempt(
    ReconnectionState state, {
    required bool applicationAskedForTheRequest,
    required Completer<ConnectOutcome> connected,
  }) {
    final retry = retryOfAFailedRequest(
      requestRejected: isRejectionStatus(state.status),
      rejectionsInARowBefore: _rejectionsInARow,
      failedAttemptsInARow: state.attempt,
      applicationAskedForTheRequest: applicationAskedForTheRequest,
      randomFraction: _options.randomFraction(),
    );
    _rejectionsInARow = retry.rejectionsInARow;

    switch (retry) {
      case RejectionReportedInFull(:final wait):
        _reportRejection(
          ConfigDirectorConnectionException(
            'Connection failed with status: ${state.status}. '
            '${nextAttemptInWords(wait)}',
            state.status,
          ),
        );
        if (!connected.isCompleted) {
          connected.complete(ConnectOutcome.rejected);
        }
        return wait;
      case RejectionLoggedAsAWarning(:final wait):
        _logger.warn(
          '[StreamingTransport] Connection failed with status: ${state.status} '
          'again. ${nextAttemptInWords(wait)}',
        );
        return wait;
      case AnotherFailure(:final wait):
        final delay =
            _options.connectionRetryDelay?.call(state.attempt) ?? wait;
        _logReconnectAttempt(state.attempt, delay);
        return delay;
    }
  }

  void _reportRejection(ConfigDirectorConnectionException rejection) {
    if (!_connectionRejections.isClosed) {
      _connectionRejections.add(rejection);
    }
  }

  void _logReconnectAttempt(int attempt, Duration delay) {
    final message =
        '[StreamingTransport] Scheduling reconnect attempt #$attempt '
        'in ${delay.inMilliseconds}ms.';
    if (attempt <= 5) {
      _logger.info(message);
    } else {
      _logger.warn(message);
    }
  }

  void _dispatchMessage(String data) {
    final ConfigSet configSet;
    try {
      final json = jsonDecode(data);
      if (json is! Map<String, Object?>) {
        _logger.error(
          '[StreamingTransport] Ignoring a config data update that is not a '
          'JSON object',
        );
        return;
      }
      configSet = ConfigSet.fromJson(json);
    } on Object catch (error, stackTrace) {
      _logger.error(
        '[StreamingTransport] Error parsing and dispatching config data update',
        error,
        stackTrace,
      );
      return;
    }

    if (!_configSets.isClosed) {
      _configSets.add(configSet);
    }
  }

  @override
  void close() => _eventSource?.close();

  @override
  void dispose() {
    _releaseEventSource();
    unawaited(_configSets.close());
    unawaited(_connectionRejections.close());
  }

  void _releaseEventSource() {
    final eventSource = _eventSource;
    if (eventSource == null) {
      return;
    }

    unawaited(_readyStateSubscription?.cancel());
    unawaited(_messagesSubscription?.cancel());
    unawaited(_errorsSubscription?.cancel());
    _readyStateSubscription = null;
    _messagesSubscription = null;
    _errorsSubscription = null;

    eventSource.dispose();
    _eventSource = null;
  }
}
