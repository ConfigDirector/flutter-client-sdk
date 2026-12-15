import 'dart:async';
import 'dart:convert';

import 'package:configdirector_flutter_client_sdk/src/telemetry/event_aggregator.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/event_queue.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/event_reporter.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/telemetry_events.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/telemetry_report_outcome.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/value_id.dart';
import 'package:configdirector_flutter_client_sdk/src/types.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/fakes.dart';

EvaluatedConfigEvent evaluation({
  String key = 'dark-mode',
  ConfigType type = ConfigType.boolean,
  Object defaultValue = false,
  Object evaluatedValue = true,
  String? evaluatedValueId = 'value-id',
  String requestedType = 'bool',
  bool usedDefault = false,
  EvaluationReason reason = EvaluationReason.foundMatch,
  String? contextId,
  String? ruleId,
  String? shareId,
  String? variationId,
}) => EvaluatedConfigEvent.fromEvaluation(
  contextId: contextId,
  key: key,
  type: type,
  defaultValue: defaultValue,
  evaluatedValue: evaluatedValue,
  evaluatedValueId: evaluatedValueId,
  requestedType: requestedType,
  usedDefault: usedDefault,
  evaluationReason: reason,
  ruleId: ruleId,
  shareId: shareId,
  variationId: variationId,
);

EventReportRequest requestOf(
  List<EvaluatedConfigEvent> events, {
  SdkMetaContext metaContext = const SdkMetaContext(
    sdkName: 'reporter-tests',
    sdkVersion: '1.0.1',
  ),
  ConfigDirectorContext? context,
  String instanceId = 'instance-id',
  int droppedCount = 0,
  List<AggregatedEvent<InvalidContextSubmission>> invalidContextSubmissions =
      const [],
}) => EventReportRequest(
  metaContext: metaContext,
  context: context,
  instanceId: instanceId,
  evaluationSnapshot: EventQueueSnapshot(
    startTime: DateTime.utc(2026),
    endTime: DateTime.utc(2026, 1, 1, 0, 0, 30),
    events: events,
    droppedCount: droppedCount,
  ),
  invalidContextSubmissions: invalidContextSubmissions,
  trackedEventEntries: const [],
);

AggregatedEvent<InvalidContextSubmission> aggregatedInvalidContextSubmission(
  InvalidContextSubmission submission,
  int count,
) => AggregatedEvent(
  startTime: DateTime.utc(2026),
  endTime: DateTime.utc(2026, 1, 1, 0, 0, 30),
  count: count,
  event: submission,
);

void main() {
  late RecordingLogger logger;
  late List<http.Request> requests;

  setUp(() {
    logger = RecordingLogger();
    requests = [];
  });

  HttpEventReporter reporterWith(
    FutureOr<http.Response> Function(http.Request request) handler, {
    Duration timeout = const Duration(seconds: 5),
  }) => HttpEventReporter(
    sdkKey: 'a-client-sdk-key',
    baseUrl: Uri.parse('https://sdk.example.com'),
    logger: logger,
    timeout: timeout,
    httpClient: MockClient((request) async {
      requests.add(request);
      return handler(request);
    }),
  );

  Map<String, Object?> bodyOf(http.Request request) =>
      jsonDecode(request.body) as Map<String, Object?>;

  List<Map<String, Object?>> reportedEvaluations(http.Request request) =>
      ((bodyOf(request)['aggregatedEvents']!
                  as Map<String, Object?>)['evaluatedConfig']!
              as List<Object?>)
          .cast<Map<String, Object?>>();

  test('posts the report to the telemetry endpoint', () async {
    final reporter = reporterWith((_) => http.Response('', 202));

    final outcome = await reporter.report(requestOf([evaluation()]));

    expect(outcome, isA<TelemetryReportAccepted>());
    expect(
      requests.single.url.toString(),
      'https://sdk.example.com/client/telemetry/v1',
    );
    expect(
      requests.single.headers['Content-Type'],
      startsWith('application/json'),
    );
  });

  test(
    'reports every evaluation with the context it was evaluated against',
    () async {
      final reporter = reporterWith((_) => http.Response('', 202));

      await reporter.report(
        requestOf(
          [
            evaluation(),
            evaluation(),
            evaluation(
              key: 'greeting',
              type: ConfigType.string,
              defaultValue: 'hi',
              evaluatedValue: 'hello',
              requestedType: 'String',
            ),
          ],
          context: const ConfigDirectorContext(id: 'user-123', name: 'Ada'),
          droppedCount: 3,
        ),
      );

      expect(bodyOf(requests.single), {
        'clientSdkKey': 'a-client-sdk-key',
        'instanceId': 'instance-id',
        'context': {'id': 'user-123', 'name': 'Ada'},
        'metaContext': {'sdkName': 'reporter-tests', 'sdkVersion': '1.0.1'},
        'discreteEvents': {'trackedEvents': <Object?>[]},
        'aggregatedEvents': {
          'evaluatedConfig': [
            {
              'startTime': '2026-01-01T00:00:00.000Z',
              'endTime': '2026-01-01T00:00:30.000Z',
              'count': 2,
              'event': {
                'key': 'dark-mode',
                'type': 'boolean',
                'defaultValue': {'value': 'false'},
                'requestedType': 'bool',
                'evaluatedValue': {'value': 'true'},
                'evaluatedValueId': 'value-id',
                'usedDefault': false,
                'evaluationReason': 'found-match',
              },
            },
            {
              'startTime': '2026-01-01T00:00:00.000Z',
              'endTime': '2026-01-01T00:00:30.000Z',
              'count': 1,
              'event': {
                'key': 'greeting',
                'type': 'string',
                'defaultValue': {'value': 'hi'},
                'requestedType': 'String',
                'evaluatedValue': {'value': 'hello'},
                'evaluatedValueId': 'value-id',
                'usedDefault': false,
                'evaluationReason': 'found-match',
              },
            },
          ],
          'invalidContext': <Object?>[],
        },
        'droppedEvents': {'evaluatedConfig': 3},
      });
    },
  );

  test('reports the rule, share and variation of an evaluation', () async {
    final reporter = reporterWith((_) => http.Response('', 202));

    await reporter.report(
      requestOf([
        evaluation(
          ruleId: '22222222-2222-4222-8222-222222222222',
          shareId: '66666666-6666-4666-8666-666666666666',
          variationId: '88888888-8888-4888-8888-888888888888',
        ),
      ]),
    );

    expect(reportedEvaluations(requests.single).single['event'], {
      'key': 'dark-mode',
      'type': 'boolean',
      'defaultValue': {'value': 'false'},
      'requestedType': 'bool',
      'evaluatedValue': {'value': 'true'},
      'evaluatedValueId': 'value-id',
      'usedDefault': false,
      'evaluationReason': 'found-match',
      'ruleId': '22222222-2222-4222-8222-222222222222',
      'shareId': '66666666-6666-4666-8666-666666666666',
      'variationId': '88888888-8888-4888-8888-888888888888',
    });
  });

  test(
    'leaves the rule and share out of an evaluation served without a rollout',
    () async {
      final reporter = reporterWith((_) => http.Response('', 202));

      await reporter.report(
        requestOf([
          evaluation(variationId: '99999999-9999-4999-8999-999999999999'),
        ]),
      );

      final event =
          reportedEvaluations(requests.single).single['event']!
              as Map<String, Object?>;
      expect(event['variationId'], '99999999-9999-4999-8999-999999999999');
      expect(event, isNot(contains('ruleId')));
      expect(event, isNot(contains('shareId')));
    },
  );

  test(
    'counts evaluations served by the same rule, share and variation together',
    () async {
      final reporter = reporterWith((_) => http.Response('', 202));

      await reporter.report(
        requestOf([
          evaluation(
            ruleId: 'rule-1',
            shareId: 'share-1',
            variationId: 'variation-1',
          ),
          evaluation(
            ruleId: 'rule-1',
            shareId: 'share-1',
            variationId: 'variation-1',
          ),
        ]),
      );

      final reported = reportedEvaluations(requests.single);
      expect(reported.single['count'], 2);
      expect(reported.single['event'], containsPair('ruleId', 'rule-1'));
      expect(reported.single['event'], containsPair('shareId', 'share-1'));
      expect(
        reported.single['event'],
        containsPair('variationId', 'variation-1'),
      );
    },
  );

  test('counts evaluations of one value served by two rules apart', () async {
    final reporter = reporterWith((_) => http.Response('', 202));

    await reporter.report(
      requestOf([
        evaluation(
          ruleId: 'rule-1',
          shareId: 'share-1',
          variationId: 'variation-1',
        ),
        evaluation(
          ruleId: 'rule-2',
          shareId: 'share-1',
          variationId: 'variation-1',
        ),
      ]),
    );

    final reported = reportedEvaluations(requests.single);
    expect(reported, hasLength(2));
    expect(reported.first['count'], 1);
    expect(reported.first['event'], containsPair('ruleId', 'rule-1'));
    expect(reported.last['count'], 1);
    expect(reported.last['event'], containsPair('ruleId', 'rule-2'));
  });

  test('counts evaluations of one value served by two shares apart', () async {
    final reporter = reporterWith((_) => http.Response('', 202));

    await reporter.report(
      requestOf([
        evaluation(
          ruleId: 'rule-1',
          shareId: 'share-1',
          variationId: 'variation-1',
        ),
        evaluation(
          ruleId: 'rule-1',
          shareId: 'share-2',
          variationId: 'variation-1',
        ),
      ]),
    );

    final reported = reportedEvaluations(requests.single);
    expect(reported, hasLength(2));
    expect(reported.first['count'], 1);
    expect(reported.first['event'], containsPair('shareId', 'share-1'));
    expect(reported.last['count'], 1);
    expect(reported.last['event'], containsPair('shareId', 'share-2'));
  });

  test(
    'counts evaluations of one value served as two variations apart',
    () async {
      final reporter = reporterWith((_) => http.Response('', 202));

      await reporter.report(
        requestOf([
          evaluation(
            ruleId: 'rule-1',
            shareId: 'share-1',
            variationId: 'variation-1',
          ),
          evaluation(
            ruleId: 'rule-1',
            shareId: 'share-1',
            variationId: 'variation-2',
          ),
        ]),
      );

      final reported = reportedEvaluations(requests.single);
      expect(reported, hasLength(2));
      expect(reported.first['count'], 1);
      expect(
        reported.first['event'],
        containsPair('variationId', 'variation-1'),
      );
      expect(reported.last['count'], 1);
      expect(
        reported.last['event'],
        containsPair('variationId', 'variation-2'),
      );
    },
  );

  test(
    'reports invalid context submissions by their context kind sample',
    () async {
      final reporter = reporterWith((_) => http.Response('', 202));

      await reporter.report(
        requestOf(
          [evaluation()],
          invalidContextSubmissions: [
            aggregatedInvalidContextSubmission(
              const InvalidContextSubmission.sampled('Device'),
              3,
            ),
            aggregatedInvalidContextSubmission(
              const InvalidContextSubmission.beyondContextKindSampleLimit(),
              2,
            ),
          ],
        ),
      );

      expect(
        (bodyOf(requests.single)['aggregatedEvents']
            as Map<String, Object?>)['invalidContext'],
        [
          {
            'startTime': '2026-01-01T00:00:00.000Z',
            'endTime': '2026-01-01T00:00:30.000Z',
            'count': 3,
            'event': {'reason': 'invalid-context-kind', 'kindSample': 'Device'},
          },
          {
            'startTime': '2026-01-01T00:00:00.000Z',
            'endTime': '2026-01-01T00:00:30.000Z',
            'count': 2,
            'event': {'reason': 'invalid-context-kind'},
          },
        ],
      );
    },
  );

  test('sends a report holding only invalid context submissions', () async {
    final reporter = reporterWith((_) => http.Response('', 202));

    final outcome = await reporter.report(
      requestOf(
        [],
        invalidContextSubmissions: [
          aggregatedInvalidContextSubmission(
            const InvalidContextSubmission.sampled('Device'),
            1,
          ),
        ],
      ),
    );

    expect(outcome, isA<TelemetryReportAccepted>());
    expect(requests, hasLength(1));
  });

  test('reports the context kind in the context', () async {
    final reporter = reporterWith((_) => http.Response('', 202));

    await reporter.report(
      requestOf([
        evaluation(),
      ], context: const ConfigDirectorContext(id: 'device-42', kind: 'device')),
    );

    expect(bodyOf(requests.single)['context'], {
      'id': 'device-42',
      'kind': 'device',
    });
  });

  test('reports the app name and version in the meta context', () async {
    final reporter = reporterWith((_) => http.Response('', 202));

    await reporter.report(
      requestOf(
        [evaluation()],
        metaContext: const SdkMetaContext(
          sdkName: 'reporter-tests',
          sdkVersion: '1.0.1',
          metadata: ConfigDirectorMetaContext(
            appName: 'Sample App',
            appVersion: '4.5.6',
          ),
        ),
      ),
    );

    expect(bodyOf(requests.single)['metaContext'], {
      'appName': 'Sample App',
      'appVersion': '4.5.6',
      'sdkName': 'reporter-tests',
      'sdkVersion': '1.0.1',
    });
  });

  test('reports the instance ID the request carries', () async {
    final reporter = reporterWith((_) => http.Response('', 202));

    await reporter.report(
      requestOf([
        evaluation(),
      ], instanceId: '3f2b8c1e-7a4d-4e9b-8c6f-1d2e3f4a5b6c'),
    );

    expect(
      bodyOf(requests.single),
      containsPair('instanceId', '3f2b8c1e-7a4d-4e9b-8c6f-1d2e3f4a5b6c'),
    );
  });

  test('reports a value too large to send by its id', () async {
    final reporter = reporterWith((_) => http.Response('', 202));
    final value = 'a' * 501;

    await reporter.report(
      requestOf([
        evaluation(
          type: ConfigType.string,
          defaultValue: value,
          evaluatedValue: value,
          evaluatedValueId: null,
          requestedType: 'String',
        ),
      ]),
    );

    final event =
        ((bodyOf(requests.single)['aggregatedEvents']
                        as Map<String, Object?>)['evaluatedConfig']
                    as List)
                .single
            as Map;
    expect(
      event['event'],
      containsPair('defaultValue', {'valueId': generateValueId(value)}),
    );
    expect(
      event['event'],
      containsPair('evaluatedValue', {'valueId': generateValueId(value)}),
    );
  });

  test('omits the context when there is none', () async {
    final reporter = reporterWith((_) => http.Response('', 202));

    await reporter.report(requestOf([evaluation()]));

    expect(bodyOf(requests.single), isNot(contains('context')));
  });

  test('sends nothing when there is nothing to report', () async {
    final reporter = reporterWith((_) => http.Response('', 202));

    final outcome = await reporter.report(requestOf([]));

    expect(outcome, isA<NoTelemetryToReport>());
    expect(requests, isEmpty);
  });

  test('still reports events that were dropped', () async {
    final reporter = reporterWith((_) => http.Response('', 202));

    await reporter.report(requestOf([], droppedCount: 7));

    expect(bodyOf(requests.single)['droppedEvents'], {'evaluatedConfig': 7});
  });

  test('answers a report rejected with a 401 as rejected, naming the '
      'status', () async {
    final reporter = reporterWith((_) => http.Response('nope', 401));

    final outcome = await reporter.report(requestOf([evaluation()]));

    expect(
      outcome,
      isA<TelemetryReportRejected>().having(
        (rejected) => rejected.rejectionInWords,
        'rejectionInWords',
        'status 401',
      ),
    );
  });

  test('keeps sending after a rejected report', () async {
    final reporter = reporterWith((_) => http.Response('nope', 401));

    await reporter.report(requestOf([evaluation()]));
    await reporter.report(requestOf([evaluation()]));

    expect(requests, hasLength(2));
  });

  test('discards a report too large for ConfigDirector with a warning and '
      'keeps sending', () async {
    final reporter = reporterWith((_) => http.Response('too large', 413));

    final outcome = await reporter.report(requestOf([evaluation()]));
    await reporter.report(requestOf([evaluation()]));

    expect(outcome, isA<AnotherTelemetryReportFailure>());
    expect(requests, hasLength(2));
    expect(logger.warnings, [contains('413'), contains('413')]);
  });

  test('keeps sending after a rate limit response', () async {
    final reporter = reporterWith((_) => http.Response('slow down', 429));

    final outcome = await reporter.report(requestOf([evaluation()]));
    await reporter.report(requestOf([evaluation()]));

    expect(outcome, isA<AnotherTelemetryReportFailure>());
    expect(requests, hasLength(2));
  });

  test('keeps sending after a server error', () async {
    final reporter = reporterWith((_) => http.Response('', 503));

    final outcome = await reporter.report(requestOf([evaluation()]));
    await reporter.report(requestOf([evaluation()]));

    expect(outcome, isA<AnotherTelemetryReportFailure>());
    expect(requests, hasLength(2));
  });

  test('does not fail when the request fails', () async {
    final reporter = reporterWith((_) => throw const SocketExceptionStub());

    final outcome = await reporter.report(requestOf([evaluation()]));

    expect(outcome, isA<AnotherTelemetryReportFailure>());
    expect(logger.messages, contains(contains('Error attempting to send')));
  });

  test('gives up on a request that takes too long', () async {
    final reporter = reporterWith(
      (_) => Future.delayed(
        const Duration(milliseconds: 200),
        () => http.Response('', 202),
      ),
      timeout: const Duration(milliseconds: 20),
    );

    final outcome = await reporter.report(requestOf([evaluation()]));

    expect(outcome, isA<AnotherTelemetryReportFailure>());
    expect(logger.messages, contains(contains('Timed out after 20ms')));
  });
}

/// Stands in for the connection errors the HTTP client throws, which differ by
/// platform.
final class SocketExceptionStub implements Exception {
  const SocketExceptionStub();

  @override
  String toString() => 'Connection refused';
}
