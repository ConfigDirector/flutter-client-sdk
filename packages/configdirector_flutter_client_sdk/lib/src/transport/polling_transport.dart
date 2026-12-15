import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../client/client_events.dart';
import '../errors.dart';
import '../logger.dart';
import '../types.dart';
import 'retry_of_a_failed_request.dart';
import 'transport.dart';

/// A [Transport] that fetches config state on connect and then re-fetches it on
/// a fixed interval.
class PollingTransport implements Transport {
  PollingTransport(TransportOptions options)
    : _options = options,
      _logger = options.logger,
      _url = options.baseUrl.resolve('client/polling/v1'),
      _pollingInterval = options.pollingInterval,
      _httpClient = options.httpClient ?? http.Client(),
      _ownsHttpClient = options.httpClient == null;

  final TransportOptions _options;
  final ConfigDirectorLogger _logger;
  final Uri _url;
  final Duration _pollingInterval;
  final http.Client _httpClient;
  final bool _ownsHttpClient;

  final StreamController<ConfigSet> _configSets =
      StreamController<ConfigSet>.broadcast();
  final StreamController<ConfigDirectorConnectionException>
  _connectionRejections =
      StreamController<ConfigDirectorConnectionException>.broadcast(sync: true);

  Timer? _pollingTimer;
  Timer? _pollAfterTheRejectionWait;
  String? _lastUpdateTimestamp;
  int _connectionGeneration = 0;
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
    final generation = _endCurrentConnection();

    try {
      return await _pollThenSchedule(
        _Poll(
          connectionGeneration: generation,
          context: context,
          timeout: timeout,
        ),
        applicationAskedForThePoll: true,
      );
    } on Object catch (error, stackTrace) {
      _logger.warn(
        '[PollingTransport] The initial fetch failed, will keep polling',
        error,
        stackTrace,
      );
      return ConnectOutcome.connected;
    }
  }

  Future<ConnectOutcome> _pollThenSchedule(
    _Poll poll, {
    required bool applicationAskedForThePoll,
  }) async {
    final settledPoll = await _settledPollOf(poll);
    final outcome = _outcomeOfPoll(
      poll,
      settledPoll,
      applicationAskedForThePoll: applicationAskedForThePoll,
    );
    switch (outcome) {
      case _PollAccepted():
        _keepPollingOnTheInterval(poll);
        return ConnectOutcome.connected;
      case _PollRejectionReportedInFull(:final rejection, :final wait):
        _pollAgainAfter(wait, poll);
        _reportRejection(rejection);
        return ConnectOutcome.rejected;
      case _PollRejectionLoggedAsAWarning(:final warning, :final wait):
        _pollAgainAfter(wait, poll);
        _logger.warn('[PollingTransport] $warning');
        return ConnectOutcome.connected;
      case _AnotherPollFailure(:final error):
        _keepPollingOnTheInterval(poll);
        throw error;
      case _PollAcceptedForAReplacedConnection():
        return ConnectOutcome.connected;
      case _PollFailedForAReplacedConnection(:final error):
        throw error;
    }
  }

  Future<_SettledPoll> _settledPollOf(_Poll poll) async {
    try {
      await _fetchConfigs(poll);
      return const _PollSettledAsAccepted();
    } on Object catch (failure) {
      return _PollSettledAsFailed(_connectionExceptionOf(failure));
    }
  }

  _PollOutcome _outcomeOfPoll(
    _Poll poll,
    _SettledPoll settledPoll, {
    required bool applicationAskedForThePoll,
  }) {
    final pollBelongsToTheCurrentConnection = _isCurrentConnection(
      poll.connectionGeneration,
    );
    switch (settledPoll) {
      case _PollSettledAsFailed(:final failure)
          when !pollBelongsToTheCurrentConnection:
        return _PollFailedForAReplacedConnection(failure);
      case _PollSettledAsFailed(:final failure):
        return _outcomeOfFailedPoll(
          failure,
          applicationAskedForThePoll: applicationAskedForThePoll,
        );
      case _PollSettledAsAccepted() when !pollBelongsToTheCurrentConnection:
        return const _PollAcceptedForAReplacedConnection();
      case _PollSettledAsAccepted():
        _rejectionsInARow = 0;
        return const _PollAccepted();
    }
  }

  _PollOutcome _outcomeOfFailedPoll(
    ConfigDirectorConnectionException failure, {
    required bool applicationAskedForThePoll,
  }) {
    final retry = retryOfAFailedPoll(
      pollRejected: isRejectionStatus(failure.status),
      rejectionsInARowBefore: _rejectionsInARow,
      applicationAskedForThePoll: applicationAskedForThePoll,
      randomFraction: _options.randomFraction(),
      pollingInterval: _pollingInterval,
    );
    _rejectionsInARow = retry.rejectionsInARow;

    return switch (retry) {
      RejectionReportedInFull(:final wait) => _PollRejectionReportedInFull(
        rejection: ConfigDirectorConnectionException(
          '${failure.message}. ${nextAttemptInWords(wait)}',
          failure.status,
        ),
        wait: wait,
      ),
      RejectionLoggedAsAWarning(:final wait) => _PollRejectionLoggedAsAWarning(
        warning: '${failure.message} again. ${nextAttemptInWords(wait)}',
        wait: wait,
      ),
      AnotherPollFailure() => _AnotherPollFailure(failure),
    };
  }

  void _keepPollingOnTheInterval(_Poll poll) {
    if (_pollingTimer != null) {
      return;
    }
    _cancelScheduledPolls();
    _pollingTimer = Timer.periodic(
      _pollingInterval,
      (_) => _pollOnSchedule(poll),
    );
  }

  void _pollAgainAfter(Duration wait, _Poll poll) {
    _cancelScheduledPolls();
    _pollAfterTheRejectionWait = Timer(wait, () => _pollOnSchedule(poll));
  }

  void _pollOnSchedule(_Poll poll) {
    unawaited(
      _pollThenSchedule(poll, applicationAskedForThePoll: false).then<void>(
        (_) {},
        onError: (Object error, StackTrace stackTrace) {
          _logger.warn(
            '[PollingTransport] Error during polling',
            error,
            stackTrace,
          );
        },
      ),
    );
  }

  void _cancelScheduledPolls() {
    _pollingTimer?.cancel();
    _pollAfterTheRejectionWait?.cancel();
    _pollingTimer = null;
    _pollAfterTheRejectionWait = null;
  }

  void _reportRejection(ConfigDirectorConnectionException rejection) {
    if (!_connectionRejections.isClosed) {
      _connectionRejections.add(rejection);
    }
  }

  Future<void> _fetchConfigs(_Poll poll) async {
    final http.Response response;
    try {
      response = await _httpClient
          .post(
            _url,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode(
              _options.buildPayload(
                poll.context,
                lastUpdateTimestamp: _lastUpdateTimestamp,
              ),
            ),
          )
          .timeout(poll.timeout);
    } on TimeoutException {
      throw ConfigDirectorConnectionException(
        'Connection timed out after ${poll.timeout.inMilliseconds}ms.',
      );
    } on Object catch (error) {
      throw ConfigDirectorConnectionException(
        'Connection failed with error: $error.',
      );
    }

    _throwOnErrorStatus(response);

    if (response.statusCode != 200) {
      return;
    }

    _dispatchConfigSet(response.body, poll.connectionGeneration);
  }

  void _throwOnErrorStatus(http.Response response) {
    final status = response.statusCode;
    if (status >= 200 && status < 300) {
      return;
    }

    if (isRejectionStatus(status)) {
      final serverAnswer = response.body.trim();
      throw ConfigDirectorConnectionException(
        serverAnswer.isEmpty
            ? 'Connection failed with status: $status'
            : 'Connection failed with status: $status ($serverAnswer)',
        status,
      );
    }

    throw ConfigDirectorConnectionException(
      'Connection failed with status: $status',
      status,
    );
  }

  void _dispatchConfigSet(String body, int generation) {
    final Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException catch (error) {
      throw ConfigDirectorConnectionException(
        'Failed to parse the response from the server: $error',
      );
    }

    if (json is! Map<String, Object?>) {
      throw const ConfigDirectorConnectionException(
        'The server responded with an unexpected payload.',
      );
    }

    final ConfigSet configSet;
    try {
      configSet = ConfigSet.fromJson(json);
    } on Object catch (error) {
      throw ConfigDirectorConnectionException(
        'The server responded with an unexpected payload: $error',
      );
    }

    if (!_isCurrentConnection(generation)) {
      return;
    }

    _lastUpdateTimestamp = configSet.timestamp;
    if (!_configSets.isClosed) {
      _configSets.add(configSet);
    }
  }

  @override
  void close() {
    _endCurrentConnection();
  }

  int _endCurrentConnection() {
    _cancelScheduledPolls();
    _lastUpdateTimestamp = null;
    _connectionGeneration += 1;
    return _connectionGeneration;
  }

  bool _isCurrentConnection(int generation) =>
      generation == _connectionGeneration;

  @override
  void dispose() {
    close();
    unawaited(_configSets.close());
    unawaited(_connectionRejections.close());
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }

  static ConfigDirectorConnectionException _connectionExceptionOf(
    Object failure,
  ) => switch (failure) {
    ConfigDirectorConnectionException() => failure,
    _ => ConfigDirectorConnectionException(
      'Connection failed with error: $failure.',
    ),
  };
}

final class _Poll {
  const _Poll({
    required this.connectionGeneration,
    required this.context,
    required this.timeout,
  });

  final int connectionGeneration;
  final ConfigDirectorContext context;
  final Duration timeout;
}

sealed class _SettledPoll {
  const _SettledPoll();
}

final class _PollSettledAsAccepted extends _SettledPoll {
  const _PollSettledAsAccepted();
}

final class _PollSettledAsFailed extends _SettledPoll {
  const _PollSettledAsFailed(this.failure);

  final ConfigDirectorConnectionException failure;
}

sealed class _PollOutcome {
  const _PollOutcome();
}

final class _PollAccepted extends _PollOutcome {
  const _PollAccepted();
}

final class _PollRejectionReportedInFull extends _PollOutcome {
  const _PollRejectionReportedInFull({
    required this.rejection,
    required this.wait,
  });

  final ConfigDirectorConnectionException rejection;
  final Duration wait;
}

final class _PollRejectionLoggedAsAWarning extends _PollOutcome {
  const _PollRejectionLoggedAsAWarning({
    required this.warning,
    required this.wait,
  });

  final String warning;
  final Duration wait;
}

final class _AnotherPollFailure extends _PollOutcome {
  const _AnotherPollFailure(this.error);

  final ConfigDirectorConnectionException error;
}

final class _PollAcceptedForAReplacedConnection extends _PollOutcome {
  const _PollAcceptedForAReplacedConnection();
}

final class _PollFailedForAReplacedConnection extends _PollOutcome {
  const _PollFailedForAReplacedConnection(this.error);

  final ConfigDirectorConnectionException error;
}
