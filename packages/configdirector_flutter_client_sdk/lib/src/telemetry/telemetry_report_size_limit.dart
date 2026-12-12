import 'dart:convert';

import 'event_aggregator.dart';
import 'telemetry_events.dart';

const int telemetryReportSizeLimitBytes = 10485760;

const int _entrySeparatorBytes = 1;

sealed class BoundedTelemetryReport {
  const BoundedTelemetryReport(this.body);

  final String body;
}

final class WholeTelemetryReport extends BoundedTelemetryReport {
  const WholeTelemetryReport(super.body);
}

final class TelemetryReportWithEntriesLeftOut extends BoundedTelemetryReport {
  const TelemetryReportWithEntriesLeftOut(
    super.body, {
    required this.evaluationsLeftOut,
  });

  final int evaluationsLeftOut;
}

BoundedTelemetryReport boundTelemetryReport({
  required List<AggregatedEvent<EvaluatedConfigEvent>> evaluations,
  required int evaluationsDroppedByTheQueue,
  required String Function(AggregatedEvent<EvaluatedConfigEvent> evaluation)
  evaluationJsonOf,
  required String Function(
    List<AggregatedEvent<EvaluatedConfigEvent>> evaluations,
    int evaluationsDropped,
  )
  bodyHolding,
}) {
  final bytesAroundTheCount =
      _byteCountOf(bodyHolding(const [], evaluationsDroppedByTheQueue)) -
      _digitsOf(evaluationsDroppedByTheQueue);

  var fittingEntryCount = 0;
  var fittingEntryBytes = 0;
  var evaluationsLeftOut = _evaluationsStoodForBy(evaluations);
  for (final evaluation in evaluations) {
    final separatorBytes = fittingEntryCount == 0 ? 0 : _entrySeparatorBytes;
    final entryBytes =
        separatorBytes + _byteCountOf(evaluationJsonOf(evaluation));
    final evaluationsLeftOutIfKept = evaluationsLeftOut - evaluation.count;
    final reportBytesIfKept =
        bytesAroundTheCount +
        _digitsOf(evaluationsDroppedByTheQueue + evaluationsLeftOutIfKept) +
        fittingEntryBytes +
        entryBytes;
    if (reportBytesIfKept > telemetryReportSizeLimitBytes) {
      break;
    }
    fittingEntryCount += 1;
    fittingEntryBytes += entryBytes;
    evaluationsLeftOut = evaluationsLeftOutIfKept;
  }

  if (evaluationsLeftOut == 0) {
    return WholeTelemetryReport(
      bodyHolding(evaluations, evaluationsDroppedByTheQueue),
    );
  }

  return TelemetryReportWithEntriesLeftOut(
    bodyHolding(
      evaluations.sublist(0, fittingEntryCount),
      evaluationsDroppedByTheQueue + evaluationsLeftOut,
    ),
    evaluationsLeftOut: evaluationsLeftOut,
  );
}

int _evaluationsStoodForBy(
  List<AggregatedEvent<EvaluatedConfigEvent>> evaluations,
) => evaluations.fold(0, (sum, evaluation) => sum + evaluation.count);

int _digitsOf(int count) => '$count'.length;

int _byteCountOf(String json) => utf8.encode(json).length;
