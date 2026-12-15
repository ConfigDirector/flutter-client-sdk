import 'dart:async';

import 'package:configdirector_flutter_client_sdk/src/client/client_events.dart';
import 'package:configdirector_flutter_client_sdk/src/client/client_options.dart';
import 'package:configdirector_flutter_client_sdk/src/client_session.dart';
import 'package:configdirector_flutter_client_sdk/src/errors.dart';
import 'package:configdirector_flutter_client_sdk/src/lifecycle.dart';
import 'package:configdirector_flutter_client_sdk/src/logger.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/event_reporter.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/telemetry_client.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/telemetry_events.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/telemetry_report_outcome.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/tracked_events.dart';
import 'package:configdirector_flutter_client_sdk/src/transport/transport.dart';
import 'package:configdirector_flutter_client_sdk/src/types.dart';
import 'package:flutter/widgets.dart';

typedef ConnectCall = ({
  ConfigDirectorContext context,
  Duration timeout,
  ClientConnectAction action,
});

final class FakeTransport implements Transport {
  final StreamController<ConfigSet> _configSets =
      StreamController<ConfigSet>.broadcast();
  final StreamController<ConfigDirectorConnectionException>
  _connectionRejections =
      StreamController<ConfigDirectorConnectionException>.broadcast(sync: true);

  final List<ConnectCall> connectCalls = [];
  int closeCount = 0;
  bool disposed = false;

  /// Thrown by the next call to [connect], when set.
  Object? connectError;

  ConfigDirectorConnectionException? connectRejection;

  /// Delays [connect] before it completes, to exercise the connect timeout.
  Duration connectDelay = Duration.zero;

  /// When set, every [connect] waits until its entry in [heldConnects] is
  /// completed, so a test can decide the order in which connects finish.
  bool holdConnects = false;
  final List<Completer<void>> heldConnects = [];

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
    connectCalls.add((context: context, timeout: timeout, action: action));
    if (holdConnects) {
      final held = Completer<void>();
      heldConnects.add(held);
      await held.future;
    }
    if (connectDelay > Duration.zero) {
      await Future<void>.delayed(connectDelay);
    }
    final error = connectError;
    if (error != null) {
      throw error;
    }
    final rejection = connectRejection;
    if (rejection != null) {
      rejectConnection(rejection);
      return ConnectOutcome.rejected;
    }
    return ConnectOutcome.connected;
  }

  void rejectConnection(ConfigDirectorConnectionException rejection) =>
      _connectionRejections.add(rejection);

  void emitConfigSet(ConfigSet configSet) => _configSets.add(configSet);

  @override
  void close() => closeCount++;

  @override
  void dispose() {
    disposed = true;
    unawaited(_configSets.close());
    unawaited(_connectionRejections.close());
  }
}

final class FakeLifecycleWatcher implements AppLifecycleWatcher {
  void Function(AppLifecycleState state)? _onStateChanged;
  bool stopped = false;

  bool get isStarted => _onStateChanged != null;

  @override
  void start(void Function(AppLifecycleState state) onStateChanged) =>
      _onStateChanged = onStateChanged;

  @override
  void stop() {
    stopped = true;
    _onStateChanged = null;
  }

  void send(AppLifecycleState state) => _onStateChanged?.call(state);
}

final class FakeTelemetryClient implements TelemetryClient {
  final List<EvaluatedConfigEvent> events = [];
  final List<String> invalidContextKindSamples = [];
  final List<ContextSizeLimitReason> contextSizeLimitReasons = [];
  final List<TrackedEventAdmission> trackedEventAdmissions = [];
  final List<ConfigDirectorContext?> contextUpdates = [];
  int flushCount = 0;
  int closeCount = 0;

  @override
  void evaluatedConfig(EvaluatedConfigEvent event) => events.add(event);

  @override
  void recordInvalidContextKind(String contextKindSample) =>
      invalidContextKindSamples.add(contextKindSample);

  @override
  void recordContextOverSizeLimit(ContextSizeLimitReason reason) =>
      contextSizeLimitReasons.add(reason);

  @override
  void trackedEvent(
    TrackedEventAdmission admission,
    ConfigDirectorContext? context,
  ) => trackedEventAdmissions.add(admission);

  @override
  Future<void> updateContext(ConfigDirectorContext? context) async =>
      contextUpdates.add(context);

  @override
  Future<void> flush() async => flushCount++;

  @override
  Future<void> close() async => closeCount++;
}

final class FakeEventReporter implements EventReporter {
  final List<EventReportRequest> requests = [];
  int closeCount = 0;

  TelemetryReportOutcome outcome = const TelemetryReportAccepted();

  /// Thrown by [report] when set.
  Object? error;

  /// Held by [report] until completed, to exercise overlapping flushes.
  Completer<void>? gate;

  @override
  Future<TelemetryReportOutcome> report(EventReportRequest request) async {
    requests.add(request);
    await gate?.future;
    final error = this.error;
    if (error != null) {
      throw error;
    }
    return outcome;
  }

  @override
  Future<void> close() async => closeCount++;
}

/// A logger that records messages instead of writing them, keeping test output
/// clean while still allowing assertions on what was logged.
final class RecordingLogger implements ConfigDirectorLogger {
  final List<String> messages = [];
  final List<String> warnings = [];
  final List<String> errorMessages = [];
  final List<String> errors = [];

  @override
  void debug(String message, [Object? error, StackTrace? stackTrace]) =>
      _record(message, error);

  @override
  void info(String message, [Object? error, StackTrace? stackTrace]) =>
      _record(message, error);

  @override
  void warn(String message, [Object? error, StackTrace? stackTrace]) {
    warnings.add(message);
    _record(message, error);
  }

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {
    errorMessages.add(message);
    _record('$message${error == null ? '' : ': $error'}', error);
  }

  void _record(String message, Object? error) {
    messages.add(message);
    if (error != null) {
      errors.add('$error');
    }
  }
}

ConfigSet configSet({
  required Map<String, ConfigState> configs,
  ConfigSetKind kind = ConfigSetKind.full,
  String? timestamp,
}) => ConfigSet(
  environmentId: 'env-id',
  projectId: 'project-id',
  configs: configs,
  kind: kind,
  timestamp: timestamp,
);

ConfigState configState(
  String key,
  ConfigType type,
  String? value, {
  String valueId = 'value-id',
}) => ConfigState(
  id: '$key-id',
  key: key,
  type: type,
  value: value,
  valueId: valueId,
);

final RegExp uuidV4Pattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

final class FakeInstanceIdStorage implements InstanceIdStorage {
  String? record;
  Object? readFailure;
  Object? writeFailure;
  bool writeStores = true;
  int readCount = 0;
  final List<String> writes = [];

  Completer<void>? heldRead;
  Completer<void>? heldWrite;

  @override
  Future<String?> read() async {
    readCount += 1;
    await heldRead?.future;
    final failure = readFailure;
    if (failure != null) {
      throw failure;
    }
    return record;
  }

  @override
  Future<bool> write(String record) async {
    writes.add(record);
    await heldWrite?.future;
    final failure = writeFailure;
    if (failure != null) {
      throw failure;
    }
    if (!writeStores) {
      return false;
    }
    this.record = record;
    return true;
  }
}

final class FakeCachingProvider implements CachingProvider {
  String? stored;
  int limit = 256 * 1024;
  Object? readFailure;
  Object? writeFailure;
  Object? removeFailure;
  int readCount = 0;
  int removeCount = 0;
  final List<String> writes = [];

  Completer<void>? heldRead;

  @override
  Future<String?> read() async {
    readCount += 1;
    await heldRead?.future;
    final failure = readFailure;
    if (failure != null) {
      throw failure;
    }
    return stored;
  }

  @override
  Future<void> write(String value) async {
    writes.add(value);
    final failure = writeFailure;
    if (failure != null) {
      throw failure;
    }
    stored = value;
  }

  @override
  Future<void> remove() async {
    removeCount += 1;
    final failure = removeFailure;
    if (failure != null) {
      throw failure;
    }
    stored = null;
  }

  @override
  int sizeLimit() => limit;
}
