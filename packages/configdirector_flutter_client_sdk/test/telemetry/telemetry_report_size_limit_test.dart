import 'dart:convert';

import 'package:configdirector_flutter_client_sdk/src/telemetry/event_aggregator.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/event_queue.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/event_reporter.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/telemetry_event_collector.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/telemetry_events.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/tracked_events.dart';
import 'package:configdirector_flutter_client_sdk/src/types.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/fakes.dart';

final DateTime _startTime = DateTime.utc(2026, 12, 11, 10);
final DateTime _endTime = DateTime.utc(2026, 12, 11, 10, 0, 30);

final String _largestDefaultValue = 'あ' * 500;
final String _largestEvaluatedValue = 'い' * 500;

EvaluatedConfigEvent _largestEvaluationOf(String key) =>
    EvaluatedConfigEvent.fromEvaluation(
      key: key,
      type: ConfigType.string,
      defaultValue: _largestDefaultValue,
      evaluatedValue: _largestEvaluatedValue,
      requestedType: 'String',
      usedDefault: false,
      evaluationReason: EvaluationReason.foundMatch,
    );

EvaluatedConfigEvent _smallEvaluationOf(String key) =>
    EvaluatedConfigEvent.fromEvaluation(
      key: key,
      type: ConfigType.boolean,
      defaultValue: false,
      evaluatedValue: true,
      requestedType: 'bool',
      usedDefault: false,
      evaluationReason: EvaluationReason.foundMatch,
    );

String _keyOf(int index) => 'config-$index';

List<EvaluatedConfigEvent> _distinctLargestEvaluations(int count) => [
  for (var index = 0; index < count; index++)
    _largestEvaluationOf(_keyOf(index)),
];

List<EvaluatedConfigEvent> _copiesOf(EvaluatedConfigEvent event, int count) =>
    List.filled(count, event);

const List<TrackedEventEntry> _trackedEvents = [
  TrackedEventEntry(
    name: 'checkout-started',
    happenedAt: '2026-12-11T10:00:05.000Z',
  ),
  TrackedEventEntry(
    name: 'checkout-completed',
    happenedAt: '2026-12-11T10:00:10.000Z',
  ),
];

final AggregatedEvent<InvalidContextSubmission> _invalidContextSubmission =
    AggregatedEvent(
      startTime: _startTime,
      endTime: _endTime,
      count: 3,
      event: const InvalidContextSubmission.sampled('Tenant'),
    );

EventReportRequest _requestOf(
  List<EvaluatedConfigEvent> evaluations, {
  required int droppedCount,
  String appName = '',
}) => EventReportRequest(
  evaluationSnapshot: EventQueueSnapshot(
    startTime: _startTime,
    endTime: _endTime,
    events: evaluations,
    droppedCount: droppedCount,
  ),
  invalidContextSubmissions: [_invalidContextSubmission],
  trackedEventEntries: _trackedEvents,
  metaContext: SdkMetaContext(
    sdkName: 'telemetry-tests',
    sdkVersion: '1.2.3',
    metadata: ConfigDirectorMetaContext(appName: appName),
  ),
  instanceId: 'instance-id',
);

String _warningOf(int evaluationsLeftOut) =>
    '[EventReporter] The telemetry report reached the telemetry report size '
    'limit of 10485760 bytes. $evaluationsLeftOut evaluations were not '
    'reported.';

void main() {
  late RecordingLogger logger;
  late List<http.Request> requests;
  late HttpEventReporter reporter;

  setUp(() {
    logger = RecordingLogger();
    requests = [];
    reporter = HttpEventReporter(
      sdkKey: 'a-client-sdk-key',
      baseUrl: Uri.parse('https://sdk.example.com'),
      logger: logger,
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response('', 202);
      }),
    );
  });

  Future<String> appNamePaddingTo(
    int bodyByteCount,
    List<EvaluatedConfigEvent> evaluations, {
    required int droppedCount,
  }) async {
    await reporter.report(_requestOf(evaluations, droppedCount: droppedCount));
    final padding = bodyByteCount - requests.single.bodyBytes.length;
    requests.clear();
    return 'a' * padding;
  }

  Map<String, Object?> sentPayload() =>
      jsonDecode(requests.single.body) as Map<String, Object?>;

  List<Map<String, Object?>> evaluationsSentIn(Map<String, Object?> payload) =>
      ((payload['aggregatedEvents']!
                  as Map<String, Object?>)['evaluatedConfig']!
              as List<Object?>)
          .cast<Map<String, Object?>>();

  List<String> keysSentIn(Map<String, Object?> payload) => [
    for (final entry in evaluationsSentIn(payload))
      (entry['event']! as Map<String, Object?>)['key']! as String,
  ];

  group('a report under the limit', () {
    test('is sent byte for byte as before, without a warning', () async {
      final myConfig = EvaluatedConfigEvent.fromEvaluation(
        contextId: 'user-a',
        key: 'my-config',
        type: ConfigType.string,
        defaultValue: 'default',
        evaluatedValue: 'hello',
        evaluatedValueId: 'value-id',
        requestedType: 'String',
        usedDefault: false,
        evaluationReason: EvaluationReason.foundMatch,
      );
      final greeting = EvaluatedConfigEvent.fromEvaluation(
        contextId: 'user-a',
        key: 'greeting',
        type: ConfigType.boolean,
        defaultValue: false,
        evaluatedValue: true,
        requestedType: 'bool',
        usedDefault: true,
        evaluationReason: EvaluationReason.configStateMissing,
      );

      await reporter.report(
        EventReportRequest(
          evaluationSnapshot: EventQueueSnapshot(
            startTime: _startTime,
            endTime: _endTime,
            events: [myConfig, greeting, myConfig],
            droppedCount: 7,
          ),
          invalidContextSubmissions: [_invalidContextSubmission],
          trackedEventEntries: const [
            TrackedEventEntry(
              name: 'checkout-completed',
              contextKind: 'user',
              contextIdentifier: 'user-a',
              value: 49.9,
              details: {'plan': 'pro'},
              happenedAt: '2026-12-11T10:00:05.000Z',
            ),
            TrackedEventEntry(
              name: 'checkout-started',
              happenedAt: '2026-12-11T10:00:10.000Z',
            ),
          ],
          metaContext: const SdkMetaContext(
            sdkName: 'telemetry-tests',
            sdkVersion: '1.2.3',
            metadata: ConfigDirectorMetaContext(appName: 'Sample App'),
          ),
          instanceId: 'instance-id',
          context: const ConfigDirectorContext(
            id: 'user-a',
            name: 'Zoë',
            traits: {'plan': 'pro'},
          ),
        ),
      );

      expect(
        requests.single.body,
        '{"clientSdkKey":"a-client-sdk-key","instanceId":"instance-id",'
        '"metaContext":{"appName":"Sample App","sdkName":"telemetry-tests",'
        '"sdkVersion":"1.2.3"},'
        '"context":{"id":"user-a","name":"Zoë","traits":{"plan":"pro"}},'
        '"discreteEvents":{"trackedEvents":['
        '{"name":"checkout-completed","contextKind":"user",'
        '"contextIdentifier":"user-a","value":49.9,"details":{"plan":"pro"},'
        '"happenedAt":"2026-12-11T10:00:05.000Z"},'
        '{"name":"checkout-started","happenedAt":"2026-12-11T10:00:10.000Z"}]},'
        '"aggregatedEvents":{"evaluatedConfig":['
        '{"startTime":"2026-12-11T10:00:00.000Z",'
        '"endTime":"2026-12-11T10:00:30.000Z","count":2,'
        '"event":{"contextId":"user-a","key":"my-config","type":"string",'
        '"defaultValue":{"value":"default"},"requestedType":"String",'
        '"evaluatedValue":{"value":"hello"},"evaluatedValueId":"value-id",'
        '"usedDefault":false,"evaluationReason":"found-match"}},'
        '{"startTime":"2026-12-11T10:00:00.000Z",'
        '"endTime":"2026-12-11T10:00:30.000Z","count":1,'
        '"event":{"contextId":"user-a","key":"greeting","type":"boolean",'
        '"defaultValue":{"value":"false"},"requestedType":"bool",'
        '"evaluatedValue":{"value":"true"},"usedDefault":true,'
        '"evaluationReason":"config-state-missing"}}],'
        '"invalidContext":[{"startTime":"2026-12-11T10:00:00.000Z",'
        '"endTime":"2026-12-11T10:00:30.000Z","count":3,'
        '"event":{"reason":"invalid-context-kind","kindSample":"Tenant"}}]},'
        '"droppedEvents":{"evaluatedConfig":7}}',
      );
      expect(logger.warnings, isEmpty);
    });
  });

  group('a report at the limit', () {
    test(
      'of exactly 10,485,760 bytes is sent whole, without a warning',
      () async {
        final evaluations = _distinctLargestEvaluations(2800);
        final appName = await appNamePaddingTo(
          10485760,
          evaluations,
          droppedCount: 7,
        );

        await reporter.report(
          _requestOf(evaluations, droppedCount: 7, appName: appName),
        );

        expect(requests.single.bodyBytes.length, 10485760);
        final payload = sentPayload();
        expect(evaluationsSentIn(payload), hasLength(2800));
        expect(payload['droppedEvents'], {'evaluatedConfig': 7});
        expect(logger.warnings, isEmpty);
      },
    );

    test(
      'one byte over leaves the last evaluation out, counts it and warns once',
      () async {
        final evaluations = _distinctLargestEvaluations(2800);
        final appName = await appNamePaddingTo(
          10485761,
          evaluations,
          droppedCount: 7,
        );

        await reporter.report(
          _requestOf(evaluations, droppedCount: 7, appName: appName),
        );

        expect(requests.single.bodyBytes.length, lessThanOrEqualTo(10485760));
        final payload = sentPayload();
        final keys = keysSentIn(payload);
        expect(keys, hasLength(2799));
        expect(keys.last, 'config-2798');
        expect(payload['droppedEvents'], {'evaluatedConfig': 8});
        expect(logger.warnings, [_warningOf(1)]);
      },
    );

    test('leaves a second evaluation out when a digit more in the dropped '
        'count passes the limit', () async {
      final evaluations = _distinctLargestEvaluations(2800);
      final appName = await appNamePaddingTo(
        10485761,
        evaluations,
        droppedCount: 10,
      );

      await reporter.report(
        _requestOf(
          [
            ...evaluations,
            ..._copiesOf(_largestEvaluationOf('config-last'), 10),
          ],
          droppedCount: 0,
          appName: appName,
        ),
      );

      expect(requests.single.bodyBytes.length, lessThanOrEqualTo(10485760));
      final payload = sentPayload();
      final keys = keysSentIn(payload);
      expect(keys, hasLength(2799));
      expect(keys.last, 'config-2798');
      expect(payload['droppedEvents'], {'evaluatedConfig': 11});
      expect(logger.warnings, [_warningOf(11)]);
    });

    test('leaves an aggregated entry out whole, counts the evaluations it '
        'stood for, and keeps every tracked event and invalid context '
        'submission', () async {
      final evaluationsThatFit = [
        ..._distinctLargestEvaluations(2800),
        ..._copiesOf(_largestEvaluationOf(_keyOf(1)), 5),
      ];
      final appName = await appNamePaddingTo(
        10485760,
        evaluationsThatFit,
        droppedCount: 10,
      );

      await reporter.report(
        _requestOf(
          [
            ...evaluationsThatFit,
            ..._copiesOf(_largestEvaluationOf('config-last'), 3),
          ],
          droppedCount: 7,
          appName: appName,
        ),
      );

      expect(requests.single.bodyBytes.length, 10485760);
      final payload = sentPayload();
      final evaluationsSent = evaluationsSentIn(payload);
      expect(keysSentIn(payload), [
        for (var index = 0; index < 2800; index++) 'config-$index',
      ]);
      expect(
        [for (final entry in evaluationsSent) entry['count']],
        [1, 6, for (var index = 2; index < 2800; index++) 1],
      );
      expect(payload['droppedEvents'], {'evaluatedConfig': 10});
      expect(
        (evaluationsSent.last['event']!
            as Map<String, Object?>)['evaluatedValue'],
        {'value': 'い' * 500},
      );
      expect(
        (payload['discreteEvents']! as Map<String, Object?>)['trackedEvents'],
        [
          {
            'name': 'checkout-started',
            'happenedAt': '2026-12-11T10:00:05.000Z',
          },
          {
            'name': 'checkout-completed',
            'happenedAt': '2026-12-11T10:00:10.000Z',
          },
        ],
      );
      expect(
        (payload['aggregatedEvents']!
            as Map<String, Object?>)['invalidContext'],
        [
          {
            'startTime': '2026-12-11T10:00:00.000Z',
            'endTime': '2026-12-11T10:00:30.000Z',
            'count': 3,
            'event': {'reason': 'invalid-context-kind', 'kindSample': 'Tenant'},
          },
        ],
      );
      expect(logger.warnings, [_warningOf(3)]);
    });

    test('stops at the first evaluation that does not fit and leaves out a '
        'smaller one after it', () async {
      final evaluations = _distinctLargestEvaluations(2800);
      final appName = await appNamePaddingTo(
        10484760,
        evaluations,
        droppedCount: 9,
      );

      await reporter.report(
        _requestOf(
          [
            ...evaluations,
            _largestEvaluationOf('config-misfit'),
            _smallEvaluationOf('config-small'),
          ],
          droppedCount: 7,
          appName: appName,
        ),
      );

      expect(requests.single.bodyBytes.length, 10484760);
      final payload = sentPayload();
      expect(keysSentIn(payload), [
        for (var index = 0; index < 2800; index++) 'config-$index',
      ]);
      expect(payload['droppedEvents'], {'evaluatedConfig': 9});
      expect(logger.warnings, [_warningOf(2)]);
    });
  });

  group('a full collector', () {
    test('sends at most 10,485,760 bytes at evaluation queue limit 100,000, '
        'keeping every tracked event and counting what was left out', () async {
      final largestDetails = {'note': 'd' * (1024 - '{"note":""}'.length)};
      final collector = TelemetryEventCollector(
        reporter: reporter,
        currentMetaContext: () => const SdkMetaContext(
          sdkName: 'telemetry-tests',
          sdkVersion: '1.2.3',
        ),
        instanceId: Future.value('instance-id'),
        logger: logger,
        evaluationQueueLimit: 100000,
      );
      addTearDown(collector.close);
      for (var index = 0; index < 1000; index++) {
        collector.trackedEvent(
          admitTrackedEvent(
            name: 'checkout-$index',
            context: null,
            options: TrackOptions(details: largestDetails),
            happenedAt: DateTime.utc(2026, 12, 11, 10, 0, 5),
          ),
          null,
        );
      }
      for (var index = 0; index < 100000; index++) {
        collector.evaluatedConfig(_largestEvaluationOf(_keyOf(index)));
      }

      await collector.flush();

      expect(requests, hasLength(1));
      final bodyByteCount = requests.single.bodyBytes.length;
      expect(bodyByteCount, lessThanOrEqualTo(10485760));
      expect(bodyByteCount, greaterThan(10000000));
      final payload = sentPayload();
      final trackedEvents =
          (payload['discreteEvents']! as Map<String, Object?>)['trackedEvents']!
              as List<Object?>;
      expect(trackedEvents, hasLength(1000));
      expect(
        (trackedEvents.last! as Map<String, Object?>)['details'],
        largestDetails,
      );
      final keys = keysSentIn(payload);
      expect(keys, isNotEmpty);
      expect(keys.last, _keyOf(keys.length - 1));
      expect(payload['droppedEvents'], {
        'evaluatedConfig': 100000 - keys.length,
      });
      expect(logger.warnings, [_warningOf(100000 - keys.length)]);
    });
  });
}
