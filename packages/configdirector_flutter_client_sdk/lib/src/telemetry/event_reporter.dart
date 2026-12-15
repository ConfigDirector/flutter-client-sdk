import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../logger.dart';
import '../types.dart';
import 'event_aggregator.dart';
import 'event_queue.dart';
import 'telemetry_events.dart';
import 'telemetry_report_outcome.dart';
import 'telemetry_report_size_limit.dart';
import 'tracked_events.dart';

bool nothingToReport(
  EventQueueSnapshot<EvaluatedConfigEvent> evaluationSnapshot,
  List<AggregatedEvent<InvalidContextSubmission>> invalidContextSubmissions,
  List<TrackedEventEntry> trackedEventEntries,
) =>
    evaluationSnapshot.isEmpty &&
    invalidContextSubmissions.isEmpty &&
    trackedEventEntries.isEmpty;

@immutable
final class EventReportRequest {
  const EventReportRequest({
    required this.evaluationSnapshot,
    required this.invalidContextSubmissions,
    required this.trackedEventEntries,
    required this.metaContext,
    required this.instanceId,
    this.context,
  });

  final EventQueueSnapshot<EvaluatedConfigEvent> evaluationSnapshot;

  final List<AggregatedEvent<InvalidContextSubmission>>
  invalidContextSubmissions;

  final List<TrackedEventEntry> trackedEventEntries;

  final SdkMetaContext metaContext;

  final String instanceId;

  final ConfigDirectorContext? context;

  bool get isEmpty => nothingToReport(
    evaluationSnapshot,
    invalidContextSubmissions,
    trackedEventEntries,
  );
}

abstract interface class EventReporter {
  Future<TelemetryReportOutcome> report(EventReportRequest request);

  Future<void> close();
}

final class HttpEventReporter implements EventReporter {
  HttpEventReporter({
    required String sdkKey,
    required Uri baseUrl,
    required ConfigDirectorLogger logger,
    http.Client? httpClient,
    Duration timeout = const Duration(seconds: 5),
  }) : _sdkKey = sdkKey,
       _url = baseUrl.resolve('client/telemetry/v1'),
       _logger = logger,
       _timeout = timeout,
       _httpClient = httpClient ?? http.Client(),
       _ownsHttpClient = httpClient == null;

  final String _sdkKey;
  final Uri _url;
  final ConfigDirectorLogger _logger;
  final Duration _timeout;
  final http.Client _httpClient;
  final bool _ownsHttpClient;

  @override
  Future<TelemetryReportOutcome> report(EventReportRequest request) async {
    if (request.isEmpty) {
      return const NoTelemetryToReport();
    }

    final events = [
      for (final event in request.evaluationSnapshot.events) event.compacted(),
    ];
    final aggregated = aggregateEvents(
      EventQueueSnapshot(
        startTime: request.evaluationSnapshot.startTime,
        endTime: request.evaluationSnapshot.endTime,
        events: events,
        droppedCount: request.evaluationSnapshot.droppedCount,
      ),
    );

    return _send(_boundedBodyOf(request, aggregated));
  }

  String _boundedBodyOf(
    EventReportRequest request,
    List<AggregatedEvent<EvaluatedConfigEvent>> evaluations,
  ) {
    final boundedReport = boundTelemetryReport(
      evaluations: evaluations,
      evaluationsDroppedByTheQueue: request.evaluationSnapshot.droppedCount,
      evaluationJsonOf: (evaluation) => jsonEncode(_jsonFormOf(evaluation)),
      bodyHolding: (keptEvaluations, evaluationsDropped) =>
          _bodyOf(request, keptEvaluations, evaluationsDropped),
    );
    switch (boundedReport) {
      case WholeTelemetryReport(:final body):
        return body;
      case TelemetryReportWithEntriesLeftOut(
        :final body,
        :final evaluationsLeftOut,
      ):
        _logger.warn(
          '[EventReporter] The telemetry report reached the telemetry report '
          'size limit of $telemetryReportSizeLimitBytes bytes. '
          '$evaluationsLeftOut evaluations were not reported.',
        );
        return body;
    }
  }

  String _bodyOf(
    EventReportRequest request,
    List<AggregatedEvent<EvaluatedConfigEvent>> evaluations,
    int evaluationsDropped,
  ) => jsonEncode({
    'clientSdkKey': _sdkKey,
    'instanceId': request.instanceId,
    'metaContext': request.metaContext.toJson(),
    if (request.context != null) 'context': request.context!.toJson(),
    'discreteEvents': {
      'trackedEvents': [
        for (final entry in request.trackedEventEntries) entry.toJson(),
      ],
    },
    'aggregatedEvents': {
      'evaluatedConfig': [
        for (final evaluation in evaluations) _jsonFormOf(evaluation),
      ],
      'invalidContext': [
        for (final entry in request.invalidContextSubmissions)
          entry.toJson((submission) => submission.toJson()),
      ],
    },
    'droppedEvents': {'evaluatedConfig': evaluationsDropped},
  });

  static Map<String, Object?> _jsonFormOf(
    AggregatedEvent<EvaluatedConfigEvent> evaluation,
  ) => evaluation.toJson((event) => event.toJson());

  Future<TelemetryReportOutcome> _send(String body) async {
    final http.Response response;
    try {
      response = await _httpClient
          .post(
            _url,
            headers: const {'Content-Type': 'application/json'},
            body: body,
          )
          .timeout(_timeout);
    } on TimeoutException {
      _logger.warn(
        '[EventReporter] Timed out after ${_timeout.inMilliseconds}ms sending '
        'telemetry data.',
      );
      return const AnotherTelemetryReportFailure();
    } on Object catch (error, stackTrace) {
      _logger.warn(
        '[EventReporter] Error attempting to send telemetry data',
        error,
        stackTrace,
      );
      return const AnotherTelemetryReportFailure();
    }

    final status = response.statusCode;
    if (status == reportTooLargeStatus) {
      _logger.warn(
        '[EventReporter] The telemetry endpoint responded with status '
        '$status. The events in this report were discarded.',
      );
    }

    return outcomeOfAnAnsweredReport(status);
  }

  @override
  Future<void> close() async {
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }
}
