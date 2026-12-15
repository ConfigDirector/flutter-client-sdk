import 'dart:async';

import '../logger.dart';
import '../transport/retry_of_a_failed_request.dart';
import '../types.dart';
import 'event_aggregator.dart';
import 'event_queue.dart';
import 'event_reporter.dart';
import 'invalid_context_submissions.dart';
import 'telemetry_client.dart';
import 'telemetry_events.dart';
import 'telemetry_report_outcome.dart';
import 'tracked_event_queue.dart';
import 'tracked_events.dart';

/// The default [TelemetryClient]: it queues evaluations and tracked events as
/// they happen and hands them to an [EventReporter] on an interval.
///
/// Collecting an event only appends it to a bounded in-memory queue, which is
/// what keeps evaluating a config cheap. Everything expensive — hashing large
/// values, aggregating, encoding, and the request itself — happens in the
/// reporter, which off the web runs in its own isolate.
final class TelemetryEventCollector implements TelemetryClient {
  TelemetryEventCollector({
    required EventReporter reporter,
    required SdkMetaContext Function() currentMetaContext,
    required Future<String> instanceId,
    required ConfigDirectorLogger logger,
    this.flushInterval = const Duration(seconds: 30),
    Duration initialFlushDelay = const Duration(seconds: 5),
    int evaluationQueueLimit = 1000,
    RandomFraction randomFraction = randomFractionBelowOne,
  }) : _reporter = reporter,
       _currentMetaContext = currentMetaContext,
       _instanceId = instanceId,
       _logger = logger,
       _randomFraction = randomFraction,
       _evaluationEventQueue = EventQueue(limit: evaluationQueueLimit) {
    _flushTimer = Timer(initialFlushDelay, _onFlushTimer);
  }

  final Duration flushInterval;

  final EventReporter _reporter;
  final SdkMetaContext Function() _currentMetaContext;
  final Future<String> _instanceId;
  final ConfigDirectorLogger _logger;
  final RandomFraction _randomFraction;
  final EventQueue<EvaluatedConfigEvent> _evaluationEventQueue;
  final InvalidContextSubmissions _invalidContextSubmissions =
      InvalidContextSubmissions();
  final TrackedEventQueue _trackedEventQueue = TrackedEventQueue();

  ConfigDirectorContext? _context;
  Timer? _flushTimer;
  Future<void> _flushChain = Future.value();
  bool _closed = false;
  bool _pausedAfterARejectedReport = false;
  int _rejectedReportsInARow = 0;

  bool get _isCollecting => !_closed && !_pausedAfterARejectedReport;

  @override
  void evaluatedConfig(EvaluatedConfigEvent event) {
    if (!_isCollecting) {
      return;
    }
    _evaluationEventQueue.push(event);
  }

  @override
  void recordInvalidContextKind(String contextKindSample) {
    if (!_isCollecting) {
      return;
    }
    _invalidContextSubmissions.recordInvalidContextKind(contextKindSample);
  }

  @override
  void recordContextOverSizeLimit(ContextSizeLimitReason reason) {
    if (!_isCollecting) {
      return;
    }
    _invalidContextSubmissions.recordOverSizeLimit(reason);
  }

  @override
  void trackedEvent(
    TrackedEventAdmission admission,
    ConfigDirectorContext? context,
  ) {
    if (!_isCollecting) {
      return;
    }
    for (final warning in _trackedEventQueue.add(admission)) {
      _logger.warn(
        '${warning.message} Further tracked events like it are not logged '
        'until the next telemetry batch is sent.',
      );
    }
  }

  @override
  Future<void> updateContext(ConfigDirectorContext? context) async {
    if (_closed) {
      return;
    }

    final reportOfThePreviousContext = _flushNowThenOnTheInterval();
    _context = context;
    await reportOfThePreviousContext;

    await _flushNowThenOnTheInterval();
  }

  @override
  Future<void> flush() => _flushNowThenOnTheInterval();

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    _flushTimer?.cancel();
    _flushTimer = null;

    await _flush();
    await _reporter.close();
    _discardHeldTelemetry();
  }

  void _onFlushTimer() => unawaited(_flushNowThenOnTheInterval());

  Future<void> _flushNowThenOnTheInterval() {
    if (!_isCollecting) {
      return Future.value();
    }

    _flushTimer?.cancel();
    return _flush();
  }

  Future<void> _flush() {
    final heldTelemetry = _takeHeldTelemetry();
    final flush = _flushChain.then((_) async {
      final outcome = _outcomeOfAFlushAfter(
        await _outcomeOfReporting(heldTelemetry),
        closed: _closed,
      );
      switch (outcome) {
        case _OutcomeOfTheReport(reportOutcome: TelemetryReportAccepted()):
          _rejectedReportsInARow = 0;
          _flushAfter(flushInterval);
        case _OutcomeOfTheReport(
          reportOutcome: NoTelemetryToReport() ||
              AnotherTelemetryReportFailure(),
        ):
          _flushAfter(flushInterval);
        case _OutcomeOfTheReport(
          reportOutcome: TelemetryReportRejected(:final rejectionInWords),
        ):
          _pauseAfterARejectedReport(rejectionInWords);
        case _RejectedAfterClose(:final rejectionInWords):
          _logger.warn(
            '[TelemetryEventCollector] A telemetry report was rejected with '
            '$rejectionInWords.',
          );
        case _OvertakenByThePause() || _AnsweredAfterClose():
          return;
      }
    });
    _flushChain = flush.catchError((Object _) {});
    return flush;
  }

  _HeldTelemetry? _takeHeldTelemetry() {
    final evaluationSnapshot = _evaluationEventQueue.takeSnapshot();
    final invalidContextSubmissions = _invalidContextSubmissions
        .takeAggregated();
    final trackedEventEntries = _trackedEventQueue.takeBatch();
    if (nothingToReport(
      evaluationSnapshot,
      invalidContextSubmissions,
      trackedEventEntries,
    )) {
      return null;
    }

    return (
      evaluationSnapshot: evaluationSnapshot,
      invalidContextSubmissions: invalidContextSubmissions,
      trackedEventEntries: trackedEventEntries,
      metaContext: _currentMetaContext(),
      context: _context,
    );
  }

  Future<_OutcomeOfAFlush> _outcomeOfReporting(
    _HeldTelemetry? heldTelemetry,
  ) async {
    if (_pausedAfterARejectedReport) {
      return const _OvertakenByThePause();
    }
    if (heldTelemetry == null) {
      return const _OutcomeOfTheReport(NoTelemetryToReport());
    }

    try {
      return _OutcomeOfTheReport(
        await _reporter.report(
          EventReportRequest(
            evaluationSnapshot: heldTelemetry.evaluationSnapshot,
            invalidContextSubmissions: heldTelemetry.invalidContextSubmissions,
            trackedEventEntries: heldTelemetry.trackedEventEntries,
            metaContext: heldTelemetry.metaContext,
            instanceId: await _instanceId,
            context: heldTelemetry.context,
          ),
        ),
      );
    } on Object catch (error, stackTrace) {
      _logger.warn(
        '[TelemetryEventCollector] Error reporting telemetry data',
        error,
        stackTrace,
      );
      return const _OutcomeOfTheReport(AnotherTelemetryReportFailure());
    }
  }

  static _OutcomeOfAFlush _outcomeOfAFlushAfter(
    _OutcomeOfAFlush outcome, {
    required bool closed,
  }) {
    if (!closed) {
      return outcome;
    }
    return switch (outcome) {
      _OutcomeOfTheReport(
        reportOutcome: TelemetryReportRejected(:final rejectionInWords),
      ) =>
        _RejectedAfterClose(rejectionInWords),
      _ => const _AnsweredAfterClose(),
    };
  }

  void _pauseAfterARejectedReport(String rejectionInWords) {
    final pause = telemetryPauseAfterARejectedReport(
      rejectedReportsInARowBefore: _rejectedReportsInARow,
      randomFraction: _randomFraction(),
    );
    _rejectedReportsInARow = pause.rejectedReportsInARow;
    _pausedAfterARejectedReport = true;
    _discardHeldTelemetry();
    _logger.warn(
      '[TelemetryEventCollector] A telemetry report was rejected with '
      '$rejectionInWords. Telemetry is paused for ${waitInWords(pause.duration)}.',
    );

    _flushTimer?.cancel();
    _flushTimer = Timer(pause.duration, _collectAgainAfterThePause);
  }

  void _collectAgainAfterThePause() {
    _pausedAfterARejectedReport = false;
    _flushAfter(flushInterval);
  }

  void _flushAfter(Duration delay) {
    _flushTimer?.cancel();
    _flushTimer = Timer(delay, _onFlushTimer);
  }

  void _discardHeldTelemetry() {
    _evaluationEventQueue.clear();
    _invalidContextSubmissions.clear();
    _trackedEventQueue.clear();
  }
}

typedef _HeldTelemetry = ({
  EventQueueSnapshot<EvaluatedConfigEvent> evaluationSnapshot,
  List<AggregatedEvent<InvalidContextSubmission>> invalidContextSubmissions,
  List<TrackedEventEntry> trackedEventEntries,
  SdkMetaContext metaContext,
  ConfigDirectorContext? context,
});

sealed class _OutcomeOfAFlush {
  const _OutcomeOfAFlush();
}

final class _OutcomeOfTheReport extends _OutcomeOfAFlush {
  const _OutcomeOfTheReport(this.reportOutcome);

  final TelemetryReportOutcome reportOutcome;
}

final class _OvertakenByThePause extends _OutcomeOfAFlush {
  const _OvertakenByThePause();
}

final class _RejectedAfterClose extends _OutcomeOfAFlush {
  const _RejectedAfterClose(this.rejectionInWords);

  final String rejectionInWords;
}

final class _AnsweredAfterClose extends _OutcomeOfAFlush {
  const _AnsweredAfterClose();
}
