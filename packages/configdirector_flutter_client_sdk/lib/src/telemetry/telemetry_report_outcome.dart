import '../transport/retry_of_a_failed_request.dart';

const int reportTooLargeStatus = 413;

sealed class TelemetryReportOutcome {
  const TelemetryReportOutcome();
}

final class TelemetryReportAccepted extends TelemetryReportOutcome {
  const TelemetryReportAccepted();
}

final class NoTelemetryToReport extends TelemetryReportOutcome {
  const NoTelemetryToReport();
}

final class TelemetryReportRejected extends TelemetryReportOutcome {
  const TelemetryReportRejected(this.rejectionInWords);

  final String rejectionInWords;
}

final class AnotherTelemetryReportFailure extends TelemetryReportOutcome {
  const AnotherTelemetryReportFailure();
}

TelemetryReportOutcome outcomeOfAnAnsweredReport(int status) {
  if (isRejectionStatus(status) && status != reportTooLargeStatus) {
    return TelemetryReportRejected('status $status');
  }
  return status >= 200 && status < 300
      ? const TelemetryReportAccepted()
      : const AnotherTelemetryReportFailure();
}
