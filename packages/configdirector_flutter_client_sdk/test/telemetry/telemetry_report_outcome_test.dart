import 'package:configdirector_flutter_client_sdk/src/telemetry/telemetry_report_outcome.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('outcomeOfAnAnsweredReport', () {
    test('a report answered 400 is rejected, naming the status', () {
      expect(
        outcomeOfAnAnsweredReport(400),
        isA<TelemetryReportRejected>().having(
          (outcome) => outcome.rejectionInWords,
          'rejectionInWords',
          'status 400',
        ),
      );
    });

    test('a report answered 401 is rejected, naming the status', () {
      expect(
        outcomeOfAnAnsweredReport(401),
        isA<TelemetryReportRejected>().having(
          (outcome) => outcome.rejectionInWords,
          'rejectionInWords',
          'status 401',
        ),
      );
    });

    test('a report answered 404 is rejected, naming the status', () {
      expect(
        outcomeOfAnAnsweredReport(404),
        isA<TelemetryReportRejected>().having(
          (outcome) => outcome.rejectionInWords,
          'rejectionInWords',
          'status 404',
        ),
      );
    });

    test('a report answered 413 failed another way', () {
      expect(
        outcomeOfAnAnsweredReport(413),
        isA<AnotherTelemetryReportFailure>(),
      );
    });

    test('a report answered 429 failed another way', () {
      expect(
        outcomeOfAnAnsweredReport(429),
        isA<AnotherTelemetryReportFailure>(),
      );
    });

    test('a report answered 500 failed another way', () {
      expect(
        outcomeOfAnAnsweredReport(500),
        isA<AnotherTelemetryReportFailure>(),
      );
    });

    test('a report answered 200 is accepted', () {
      expect(outcomeOfAnAnsweredReport(200), isA<TelemetryReportAccepted>());
    });

    test('a report answered 204 is accepted', () {
      expect(outcomeOfAnAnsweredReport(204), isA<TelemetryReportAccepted>());
    });
  });
}
