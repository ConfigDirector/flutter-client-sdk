@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:configdirector_flutter_client_sdk/src/telemetry/event_aggregator.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/event_queue.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/event_reporter.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/isolate_event_reporter.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/telemetry_events.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/telemetry_report_outcome.dart';
import 'package:configdirector_flutter_client_sdk/src/types.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

EventReportRequest requestOf({
  List<String> keys = const ['dark-mode'],
  SdkMetaContext metaContext = const SdkMetaContext(
    sdkName: 'isolate-reporter-tests',
    sdkVersion: '1.2.3',
  ),
  ConfigDirectorContext? context,
  List<AggregatedEvent<InvalidContextSubmission>> invalidContextSubmissions =
      const [],
  Object evaluatedValue = true,
}) => EventReportRequest(
  metaContext: metaContext,
  instanceId: 'instance-id',
  context: context,
  invalidContextSubmissions: invalidContextSubmissions,
  trackedEventEntries: const [],
  evaluationSnapshot: EventQueueSnapshot(
    startTime: DateTime.utc(2026),
    endTime: DateTime.utc(2026, 1, 1, 0, 0, 30),
    events: [
      for (final key in keys)
        EvaluatedConfigEvent.fromEvaluation(
          key: key,
          type: ConfigType.boolean,
          defaultValue: false,
          evaluatedValue: evaluatedValue,
          requestedType: 'bool',
          usedDefault: false,
          evaluationReason: EvaluationReason.foundMatch,
        ),
    ],
    droppedCount: 0,
  ),
);

void main() {
  late HttpServer server;
  late RecordingLogger logger;
  late List<Map<String, Object?>> received;
  late List<int> receivedBodyByteCounts;
  late int status;

  setUp(() async {
    logger = RecordingLogger();
    received = [];
    receivedBodyByteCounts = [];
    status = 202;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    unawaited(
      server.forEach((request) async {
        final body = await utf8.decodeStream(request);
        receivedBodyByteCounts.add(utf8.encode(body).length);
        received.add(jsonDecode(body) as Map<String, Object?>);
        request.response.statusCode = status;
        await request.response.close();
      }),
    );
  });

  tearDown(() => server.close(force: true));

  IsolateEventReporter createReporter() => IsolateEventReporter(
    sdkKey: 'a-client-sdk-key',
    baseUrl: Uri.parse('http://${server.address.host}:${server.port}'),
    logger: logger,
  );

  test('prepares and sends the report from a background isolate', () async {
    final reporter = createReporter();
    addTearDown(reporter.close);

    final outcome = await reporter.report(
      requestOf(context: const ConfigDirectorContext(id: 'user-123')),
    );

    expect(outcome, isA<TelemetryReportAccepted>());
    expect(received.single['clientSdkKey'], 'a-client-sdk-key');
    expect(received.single['context'], {'id': 'user-123'});
  });

  test('reports the SDK name and version the request carries', () async {
    final reporter = createReporter();
    addTearDown(reporter.close);

    await reporter.report(requestOf());

    expect(received.single['metaContext'], {
      'sdkName': 'isolate-reporter-tests',
      'sdkVersion': '1.2.3',
    });
  });

  test('reports the app name and version each request carries', () async {
    final reporter = createReporter();
    addTearDown(reporter.close);

    await reporter.report(requestOf());
    await reporter.report(
      requestOf(
        metaContext: const SdkMetaContext(
          sdkName: 'isolate-reporter-tests',
          sdkVersion: '1.2.3',
          metadata: ConfigDirectorMetaContext(
            appName: 'Sample App',
            appVersion: '4.5.6',
          ),
        ),
      ),
    );

    expect(received[0]['metaContext'], isNot(contains('appName')));
    expect(received[1]['metaContext'], containsPair('appName', 'Sample App'));
    expect(received[1]['metaContext'], containsPair('appVersion', '4.5.6'));
  });

  test('keeps the isolate for the reports that follow', () async {
    final reporter = createReporter();
    addTearDown(reporter.close);

    await reporter.report(requestOf());
    await reporter.report(requestOf(keys: ['greeting']));

    expect(received, hasLength(2));
  });

  test(
    'reports what the isolate logs through the application logger',
    () async {
      status = 413;
      final reporter = createReporter();
      addTearDown(reporter.close);

      await reporter.report(requestOf());

      expect(logger.messages, contains(contains('responded with status 413')));
    },
  );

  test('answers a report rejected in the background isolate as rejected, '
      'naming the status', () async {
    status = 401;
    final reporter = createReporter();
    addTearDown(reporter.close);

    final outcome = await reporter.report(requestOf());

    expect(
      outcome,
      isA<TelemetryReportRejected>().having(
        (rejected) => rejected.rejectionInWords,
        'rejectionInWords',
        'status 401',
      ),
    );
  });

  test('sends a report holding only invalid context submissions from the '
      'background isolate', () async {
    final reporter = createReporter();
    addTearDown(reporter.close);

    final outcome = await reporter.report(
      requestOf(
        keys: const [],
        invalidContextSubmissions: [
          AggregatedEvent(
            startTime: DateTime.utc(2026),
            endTime: DateTime.utc(2026, 1, 1, 0, 0, 30),
            count: 2,
            event: const InvalidContextSubmission.sampled('Device'),
          ),
        ],
      ),
    );

    expect(outcome, isA<TelemetryReportAccepted>());
    expect(
      (received.single['aggregatedEvents']
          as Map<String, Object?>)['invalidContext'],
      [
        {
          'startTime': '2026-01-01T00:00:00.000Z',
          'endTime': '2026-01-01T00:00:30.000Z',
          'count': 2,
          'event': {'reason': 'invalid-context-kind', 'kindSample': 'Device'},
        },
      ],
    );
  });

  test('bounds the report it sends from the background isolate at the '
      'telemetry report size limit and warns through the application '
      'logger', () async {
    final reporter = createReporter();
    addTearDown(reporter.close);

    await reporter.report(
      requestOf(
        keys: [for (var index = 0; index < 8000; index++) 'config-$index'],
        evaluatedValue: 'あ' * 500,
      ),
    );

    expect(receivedBodyByteCounts.single, lessThanOrEqualTo(10485760));
    final evaluationsSent =
        (received.single['aggregatedEvents']!
                as Map<String, Object?>)['evaluatedConfig']!
            as List<Object?>;
    expect(evaluationsSent, isNotEmpty);
    expect(received.single['droppedEvents'], {
      'evaluatedConfig': 8000 - evaluationsSent.length,
    });
    expect(logger.warnings, [
      '[EventReporter] The telemetry report reached the telemetry report size '
          'limit of 10485760 bytes. ${8000 - evaluationsSent.length} '
          'evaluations were not reported.',
    ]);
  });

  test('does not start the isolate when there is nothing to report', () async {
    final reporter = createReporter();
    addTearDown(reporter.close);

    final outcome = await reporter.report(requestOf(keys: const []));

    expect(outcome, isA<NoTelemetryToReport>());
    expect(received, isEmpty);
  });

  test('stops reporting once closed', () async {
    final reporter = createReporter();

    await reporter.report(requestOf());
    await reporter.close();
    final outcome = await reporter.report(requestOf());

    expect(outcome, isA<AnotherTelemetryReportFailure>());
    expect(received, hasLength(1));
  });

  test('shuts the isolate down even while it is still starting', () async {
    final reporter = createReporter();

    // No `await`: the isolate is still being spawned when the close lands.
    final report = reporter.report(requestOf());
    await reporter.close();

    expect(await report, isA<AnotherTelemetryReportFailure>());
    expect(received, isEmpty);
  });

  test(
    'close() is safe to call twice, and before anything was reported',
    () async {
      final reporter = createReporter();

      await reporter.close();

      expect(reporter.close, returnsNormally);
    },
  );
}
