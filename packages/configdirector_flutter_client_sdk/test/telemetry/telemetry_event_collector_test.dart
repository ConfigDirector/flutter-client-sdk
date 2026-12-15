import 'dart:async';

import 'package:configdirector_flutter_client_sdk/src/telemetry/telemetry_event_collector.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/telemetry_events.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/telemetry_report_outcome.dart';
import 'package:configdirector_flutter_client_sdk/src/telemetry/tracked_events.dart';
import 'package:configdirector_flutter_client_sdk/src/types.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/random_fractions.dart';

const Duration _initialFlushDelay = Duration(seconds: 5);
const Duration _flushInterval = Duration(seconds: 30);
const SdkMetaContext _metaContext = SdkMetaContext(
  sdkName: 'collector-tests',
  sdkVersion: '1.0.0',
);

EvaluatedConfigEvent evaluation([String key = 'dark-mode']) =>
    EvaluatedConfigEvent.fromEvaluation(
      key: key,
      type: ConfigType.boolean,
      defaultValue: false,
      evaluatedValue: true,
      requestedType: 'bool',
      usedDefault: false,
      evaluationReason: EvaluationReason.foundMatch,
    );

SdkMetaContext _currentMetaContext() => _metaContext;

void main() {
  late FakeEventReporter reporter;
  late RecordingLogger logger;

  setUp(() {
    reporter = FakeEventReporter();
    logger = RecordingLogger();
  });

  TelemetryEventCollector createCollector({
    SdkMetaContext Function() currentMetaContext = _currentMetaContext,
    Future<String>? instanceId,
    int evaluationQueueLimit = 1000,
    double randomFraction = 0,
  }) => TelemetryEventCollector(
    reporter: reporter,
    currentMetaContext: currentMetaContext,
    instanceId: instanceId ?? Future.value('instance-id'),
    logger: logger,
    flushInterval: _flushInterval,
    initialFlushDelay: _initialFlushDelay,
    evaluationQueueLimit: evaluationQueueLimit,
    randomFraction: () => randomFraction,
  );

  List<EvaluatedConfigEvent> reportedEvents(int index) =>
      reporter.requests[index].evaluationSnapshot.events;

  List<(String?, int)> reportedInvalidContextSubmissions(int index) => [
    for (final entry in reporter.requests[index].invalidContextSubmissions)
      (entry.event.contextKindSample, entry.count),
  ];

  List<Map<String, Object?>> reportedInvalidContextSubmissionsAsJson(
    int index,
  ) => [
    for (final entry in reporter.requests[index].invalidContextSubmissions)
      {'count': entry.count, 'event': entry.event.toJson()},
  ];

  test('reports what it collected once the first flush comes due', () {
    fakeAsync((async) {
      createCollector().evaluatedConfig(evaluation());

      async.elapse(_initialFlushDelay - const Duration(seconds: 1));
      expect(reporter.requests, isEmpty);

      async.elapse(const Duration(seconds: 1));
      expect(reportedEvents(0), [evaluation()]);
    });
  });

  test('stamps each report with the meta context current at that flush', () {
    fakeAsync((async) {
      var metaContext = _metaContext;
      final collector = createCollector(currentMetaContext: () => metaContext);

      collector.evaluatedConfig(evaluation());
      async.elapse(_initialFlushDelay);
      metaContext = _metaContext.withMetadata(
        const ConfigDirectorMetaContext(
          appName: 'Sample App',
          appVersion: '4.5.6',
        ),
      );
      collector.evaluatedConfig(evaluation('greeting'));
      async.elapse(_flushInterval);

      expect(reporter.requests[0].metaContext.metadata, isNull);
      expect(reporter.requests[1].metaContext.metadata?.appName, 'Sample App');
      expect(reporter.requests[1].metaContext.metadata?.appVersion, '4.5.6');
    });
  });

  test('waits for the instance ID before sending a report that comes due '
      'earlier, then sends it with the report', () {
    fakeAsync((async) {
      final instanceId = Completer<String>();
      createCollector(
        instanceId: instanceId.future,
      ).evaluatedConfig(evaluation());

      async.elapse(_initialFlushDelay);
      expect(reporter.requests, isEmpty);

      instanceId.complete('3f2b8c1e-7a4d-4e9b-8c6f-1d2e3f4a5b6c');
      async.flushMicrotasks();
      expect(
        reporter.requests.single.instanceId,
        '3f2b8c1e-7a4d-4e9b-8c6f-1d2e3f4a5b6c',
      );
      expect(reportedEvents(0), [evaluation()]);
    });
  });

  test('overlapping flushes leave a single flush scheduled', () {
    fakeAsync((async) {
      final collector = createCollector()..evaluatedConfig(evaluation());

      unawaited(collector.flush());
      unawaited(collector.flush());
      async.flushMicrotasks();

      expect(async.pendingTimers, hasLength(1));
    });
  });

  test('keeps reporting on the flush interval', () {
    fakeAsync((async) {
      final collector = createCollector();

      collector.evaluatedConfig(evaluation());
      async.elapse(_initialFlushDelay);
      collector.evaluatedConfig(evaluation('greeting'));
      async.elapse(_flushInterval);

      expect(reporter.requests, hasLength(2));
      expect(reportedEvents(1), [evaluation('greeting')]);
    });
  });

  test('reports nothing while nothing is being evaluated', () {
    fakeAsync((async) {
      createCollector();

      async.elapse(_initialFlushDelay + _flushInterval * 3);

      expect(reporter.requests, isEmpty);
    });
  });

  test('empties the queue as it reports', () {
    fakeAsync((async) {
      final collector = createCollector()..evaluatedConfig(evaluation());

      async.elapse(_initialFlushDelay);
      collector.evaluatedConfig(evaluation('greeting'));
      async.elapse(_flushInterval);

      expect(reportedEvents(0), hasLength(1));
      expect(reportedEvents(1), [evaluation('greeting')]);
    });
  });

  test('drops the oldest events once the queue is full', () {
    fakeAsync((async) {
      final collector = createCollector(evaluationQueueLimit: 2);

      for (final key in ['a', 'b', 'c', 'd']) {
        collector.evaluatedConfig(evaluation(key));
      }
      async.elapse(_initialFlushDelay);

      expect(reportedEvents(0), [evaluation('c'), evaluation('d')]);
      expect(reporter.requests.single.evaluationSnapshot.droppedCount, 2);
    });
  });

  test('attributes the events it collects to the current context', () {
    fakeAsync((async) {
      final collector = createCollector();
      const context = ConfigDirectorContext(id: 'user-123');

      unawaited(collector.updateContext(context));
      collector.evaluatedConfig(evaluation());
      async.elapse(_initialFlushDelay);

      expect(reporter.requests.single.context, context);
    });
  });

  test('reports what came before a context update against the old context', () {
    fakeAsync((async) {
      final collector = createCollector();

      unawaited(collector.updateContext(const ConfigDirectorContext(id: 'a')));
      collector.evaluatedConfig(evaluation());
      async.flushMicrotasks();

      unawaited(collector.updateContext(const ConfigDirectorContext(id: 'b')));
      collector.evaluatedConfig(evaluation('greeting'));
      async.elapse(_initialFlushDelay);

      expect(reporter.requests.map((r) => r.context?.id), ['a', 'b']);
      expect(reportedEvents(0), [evaluation()]);
      expect(reportedEvents(1), [evaluation('greeting')]);
    });
  });

  test(
    'reports invalid context submissions even when nothing was evaluated',
    () {
      fakeAsync((async) {
        final collector = createCollector();

        collector
          ..recordInvalidContextKind('Device')
          ..recordInvalidContextKind('Tenant')
          ..recordInvalidContextKind('Device');
        async.elapse(_initialFlushDelay);

        expect(reportedInvalidContextSubmissions(0), [
          ('Device', 2),
          ('Tenant', 1),
        ]);
        expect(reportedEvents(0), isEmpty);
      });
    },
  );

  test(
    'keeps 20 context kind samples and counts the rest without a sample',
    () {
      fakeAsync((async) {
        final collector = createCollector();

        for (var number = 1; number <= 22; number++) {
          collector.recordInvalidContextKind('kind-$number');
        }
        collector.recordInvalidContextKind('kind-1');
        async.elapse(_initialFlushDelay);

        final reported = reportedInvalidContextSubmissions(0);
        expect(reported, hasLength(21));
        expect(reported.first, ('kind-1', 2));
        expect(reported[19], ('kind-20', 1));
        expect(reported.last, (null, 2));
      });
    },
  );

  test('samples context kinds afresh after each flush', () {
    fakeAsync((async) {
      final collector = createCollector();

      for (var number = 1; number <= 20; number++) {
        collector.recordInvalidContextKind('kind-$number');
      }
      async.elapse(_initialFlushDelay);
      collector.recordInvalidContextKind('kind-21');
      async.elapse(_flushInterval);

      expect(reportedInvalidContextSubmissions(1), [('kind-21', 1)]);
    });
  });

  test('reports contexts over a size limit counted by reason, without a '
      'context kind sample', () {
    fakeAsync((async) {
      final collector = createCollector();

      collector
        ..recordContextOverSizeLimit(ContextSizeLimitReason.identifierTooLong)
        ..recordContextOverSizeLimit(ContextSizeLimitReason.traitsTooLarge)
        ..recordContextOverSizeLimit(ContextSizeLimitReason.identifierTooLong);
      async.elapse(_initialFlushDelay);

      expect(reportedInvalidContextSubmissionsAsJson(0), [
        {
          'count': 2,
          'event': {'reason': 'identifier-too-long'},
        },
        {
          'count': 1,
          'event': {'reason': 'traits-too-large'},
        },
      ]);
    });
  });

  test('counts contexts over a size limit afresh after each flush', () {
    fakeAsync((async) {
      final collector = createCollector()
        ..recordContextOverSizeLimit(ContextSizeLimitReason.nameTooLong);
      async.elapse(_initialFlushDelay);

      collector.recordContextOverSizeLimit(
        ContextSizeLimitReason.traitsTooLarge,
      );
      async.elapse(_flushInterval);

      expect(reportedInvalidContextSubmissionsAsJson(1), [
        {
          'count': 1,
          'event': {'reason': 'traits-too-large'},
        },
      ]);
    });
  });

  test('reports contexts over a size limit as starting when the first one was '
      'recorded', () async {
    final collector = createCollector();
    addTearDown(collector.close);

    collector.recordContextOverSizeLimit(ContextSizeLimitReason.nameTooLong);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await collector.flush();

    final entry = reporter.requests.single.invalidContextSubmissions.single;
    expect(
      entry.endTime.difference(entry.startTime),
      greaterThanOrEqualTo(const Duration(milliseconds: 20)),
    );
  });

  test('reports the invalid context submissions left when it closes', () {
    fakeAsync((async) {
      final collector = createCollector()..recordInvalidContextKind('Device');

      unawaited(collector.close());
      async.flushMicrotasks();

      expect(reportedInvalidContextSubmissions(0), [('Device', 1)]);
    });
  });

  test('flush() reports right away and puts the interval back', () {
    fakeAsync((async) {
      final collector = createCollector()..evaluatedConfig(evaluation());

      unawaited(collector.flush());
      async.flushMicrotasks();
      expect(reporter.requests, hasLength(1));

      collector.evaluatedConfig(evaluation());
      async.elapse(_flushInterval - const Duration(seconds: 1));
      expect(reporter.requests, hasLength(1));

      async.elapse(const Duration(seconds: 1));
      expect(reporter.requests, hasLength(2));
    });
  });

  test('does not let two flushes take from the queue at the same time', () {
    fakeAsync((async) {
      final collector = createCollector()..evaluatedConfig(evaluation());
      reporter.gate = Completer<void>();

      unawaited(collector.flush());
      async.flushMicrotasks();
      collector.evaluatedConfig(evaluation('greeting'));
      unawaited(collector.flush());
      async.flushMicrotasks();

      expect(reporter.requests, hasLength(1));

      reporter.gate!.complete();
      async.flushMicrotasks();

      expect(reporter.requests, hasLength(2));
      expect(reportedEvents(1), [evaluation('greeting')]);
    });
  });

  test('keeps collecting after a report that fails', () {
    fakeAsync((async) {
      final collector = createCollector()..evaluatedConfig(evaluation());
      reporter.outcome = const AnotherTelemetryReportFailure();

      async.elapse(_initialFlushDelay);
      collector.evaluatedConfig(evaluation());
      async.elapse(_flushInterval);

      expect(reporter.requests, hasLength(2));
    });
  });

  test('keeps collecting when the reporter throws', () {
    fakeAsync((async) {
      final collector = createCollector()..evaluatedConfig(evaluation());
      reporter.error = StateError('boom');

      async.elapse(_initialFlushDelay);
      collector.evaluatedConfig(evaluation());
      reporter.error = null;
      async.elapse(_flushInterval);

      expect(reporter.requests, hasLength(2));
      expect(logger.messages, contains(contains('Error reporting telemetry')));
    });
  });

  test('reports what is left when it closes', () {
    fakeAsync((async) {
      final collector = createCollector()..evaluatedConfig(evaluation());

      unawaited(collector.close());
      async.flushMicrotasks();

      expect(reportedEvents(0), [evaluation()]);
      expect(reporter.closeCount, 1);
    });
  });

  test('collects and reports nothing once closed', () {
    fakeAsync((async) {
      final collector = createCollector();

      unawaited(collector.close());
      async.flushMicrotasks();
      collector.evaluatedConfig(evaluation());
      unawaited(collector.flush());
      async.elapse(_initialFlushDelay + _flushInterval);

      expect(reporter.requests, isEmpty);
      expect(reporter.closeCount, 1);
    });
  });

  test('close() is safe to call twice', () {
    fakeAsync((async) {
      final collector = createCollector();

      unawaited(collector.close());
      unawaited(collector.close());
      async.flushMicrotasks();

      expect(reporter.closeCount, 1);
    });
  });

  group('after a rejected report', () {
    const rejectedWith401 = TelemetryReportRejected('status 401');
    const firstPause = Duration(seconds: 30);
    const secondPause = Duration(minutes: 1);

    TrackedEventAdmission trackedEventAdmission() => admitTrackedEvent(
      name: 'checkout-completed',
      context: null,
      options: null,
      happenedAt: DateTime.utc(2026),
    );

    test('logs one warning naming the rejection and the pause', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        createCollector().evaluatedConfig(evaluation());

        async.elapse(_initialFlushDelay);

        expect(logger.warnings, [
          '[TelemetryEventCollector] A telemetry report was rejected with '
              'status 401. Telemetry is paused for 30 seconds.',
        ]);
      });
    });

    test('sends the next report one flush interval after the pause', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay);
        reporter.outcome = const TelemetryReportAccepted();
        async.elapse(firstPause);

        collector.evaluatedConfig(evaluation('greeting'));
        async.elapse(_flushInterval - const Duration(milliseconds: 1));
        expect(reporter.requests, hasLength(1));

        async.elapse(const Duration(milliseconds: 1));
        expect(reporter.requests, hasLength(2));
      });
    });

    test('reports only what was evaluated after the pause ended', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay);
        reporter.outcome = const TelemetryReportAccepted();

        collector.evaluatedConfig(evaluation('greeting'));
        async.elapse(firstPause);
        collector.evaluatedConfig(evaluation('theme'));
        async.elapse(_flushInterval);

        expect(reportedEvents(1), [evaluation('theme')]);
      });
    });

    test('pauses up to the whole step of the schedule', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector(
          randomFraction: randomFractionOfTheLongestWait,
        )..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay);
        reporter.outcome = const TelemetryReportAccepted();

        async.elapse(const Duration(milliseconds: 59998));
        collector.evaluatedConfig(evaluation('greeting'));
        async.elapse(const Duration(milliseconds: 1));
        collector.evaluatedConfig(evaluation('theme'));
        async.elapse(_flushInterval);

        expect(reportedEvents(1), [evaluation('theme')]);
      });
    });

    test('pauses longer after a second rejected report in a row', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay + firstPause);

        collector.evaluatedConfig(evaluation());
        async.elapse(_flushInterval);

        expect(
          logger.warnings.last,
          endsWith('Telemetry is paused for 1 minute.'),
        );
      });
    });

    test('sends no report during the longer pause after a second rejected '
        'report in a row', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay + firstPause);
        collector.evaluatedConfig(evaluation());
        async.elapse(_flushInterval);
        reporter.outcome = const TelemetryReportAccepted();

        async.elapse(secondPause - const Duration(milliseconds: 1));
        collector.evaluatedConfig(evaluation('greeting'));
        async.elapse(const Duration(milliseconds: 1) + _flushInterval);

        expect(reporter.requests, hasLength(2));
      });
    });

    test('starts the count of rejected reports over after an accepted '
        'report', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay + firstPause);
        reporter.outcome = const TelemetryReportAccepted();
        collector.evaluatedConfig(evaluation());
        async.elapse(_flushInterval);
        reporter.outcome = rejectedWith401;

        collector.evaluatedConfig(evaluation());
        async.elapse(_flushInterval);

        expect(
          logger.warnings.last,
          endsWith('Telemetry is paused for 30 seconds.'),
        );
      });
    });

    test('keeps the count of rejected reports across a report that fails '
        'another way', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay + firstPause);
        reporter.outcome = const AnotherTelemetryReportFailure();
        collector.evaluatedConfig(evaluation());
        async.elapse(_flushInterval);
        reporter.outcome = rejectedWith401;

        collector.evaluatedConfig(evaluation());
        async.elapse(_flushInterval);

        expect(
          logger.warnings.last,
          endsWith('Telemetry is paused for 1 minute.'),
        );
      });
    });

    test('keeps the count of rejected reports across a flush with nothing to '
        'report', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay + firstPause + _flushInterval);

        collector.evaluatedConfig(evaluation());
        async.elapse(_flushInterval);

        expect(reporter.requests, hasLength(2));
        expect(
          logger.warnings.last,
          endsWith('Telemetry is paused for 1 minute.'),
        );
      });
    });

    test('reports nothing evaluated while the rejected report was in '
        'flight', () {
      fakeAsync((async) {
        final collector = createCollector()..evaluatedConfig(evaluation());
        reporter
          ..outcome = rejectedWith401
          ..gate = Completer<void>();
        unawaited(collector.flush());
        async.flushMicrotasks();

        collector.evaluatedConfig(evaluation('greeting'));
        reporter.gate!.complete();
        async.flushMicrotasks();
        reporter.outcome = const TelemetryReportAccepted();
        async.elapse(firstPause);
        collector.evaluatedConfig(evaluation('theme'));
        async.elapse(_flushInterval);

        expect(reportedEvents(1), [evaluation('theme')]);
      });
    });

    test('reports no invalid context submission recorded during the '
        'pause', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay);
        reporter.outcome = const TelemetryReportAccepted();

        collector
          ..recordInvalidContextKind('Device')
          ..recordContextOverSizeLimit(ContextSizeLimitReason.nameTooLong);
        async.elapse(firstPause);
        collector.evaluatedConfig(evaluation('theme'));
        async.elapse(_flushInterval);

        expect(reporter.requests[1].invalidContextSubmissions, isEmpty);
      });
    });

    test('reports no tracked event recorded during the pause', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay);
        reporter.outcome = const TelemetryReportAccepted();

        collector.trackedEvent(trackedEventAdmission(), null);
        async.elapse(firstPause);
        collector.evaluatedConfig(evaluation('theme'));
        async.elapse(_flushInterval);

        expect(reporter.requests[1].trackedEventEntries, isEmpty);
      });
    });

    test('sends no report for a flush asked for during the pause', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay);
        reporter.outcome = const TelemetryReportAccepted();

        collector.evaluatedConfig(evaluation('greeting'));
        unawaited(collector.flush());
        async.flushMicrotasks();

        expect(reporter.requests, hasLength(1));
      });
    });

    test('keeps the pause when a flush is asked for during it', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay);
        reporter.outcome = const TelemetryReportAccepted();

        unawaited(collector.flush());
        async.elapse(firstPause - const Duration(milliseconds: 1));
        collector.evaluatedConfig(evaluation('greeting'));
        async.elapse(const Duration(milliseconds: 1));
        collector.evaluatedConfig(evaluation('theme'));
        async.elapse(_flushInterval);

        expect(reporter.requests, hasLength(2));
        expect(reportedEvents(1), [evaluation('theme')]);
      });
    });

    test('sends no report for a context update during the pause', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay);
        reporter.outcome = const TelemetryReportAccepted();

        collector.evaluatedConfig(evaluation('greeting'));
        unawaited(
          collector.updateContext(const ConfigDirectorContext(id: 'user-2')),
        );
        async.flushMicrotasks();

        expect(reporter.requests, hasLength(1));
      });
    });

    test('reports with the context submitted during the pause once it is '
        'over', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay);
        reporter.outcome = const TelemetryReportAccepted();

        unawaited(
          collector.updateContext(const ConfigDirectorContext(id: 'user-2')),
        );
        async.elapse(firstPause);
        collector.evaluatedConfig(evaluation('theme'));
        async.elapse(_flushInterval);

        expect(
          reporter.requests[1].context,
          const ConfigDirectorContext(id: 'user-2'),
        );
      });
    });

    test('sends no report whose telemetry was taken before the pause '
        'began', () {
      fakeAsync((async) {
        final collector = createCollector()..evaluatedConfig(evaluation());
        reporter
          ..outcome = rejectedWith401
          ..gate = Completer<void>();
        unawaited(collector.flush());
        async.flushMicrotasks();
        collector.evaluatedConfig(evaluation('greeting'));
        unawaited(collector.flush());
        async.flushMicrotasks();

        reporter.gate!.complete();
        async.flushMicrotasks();

        expect(reporter.requests, hasLength(1));
      });
    });

    test('sends no report when it is closed during the pause', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay);
        reporter.outcome = const TelemetryReportAccepted();

        collector.evaluatedConfig(evaluation('greeting'));
        unawaited(collector.close());
        async.flushMicrotasks();

        expect(reporter.requests, hasLength(1));
      });
    });

    test('never collects again once it is closed during the pause', () {
      fakeAsync((async) {
        reporter.outcome = rejectedWith401;
        final collector = createCollector()..evaluatedConfig(evaluation());
        async.elapse(_initialFlushDelay);
        reporter.outcome = const TelemetryReportAccepted();
        unawaited(collector.close());
        async.flushMicrotasks();

        async.elapse(firstPause);
        collector.evaluatedConfig(evaluation('greeting'));
        async.elapse(_flushInterval * 3);

        expect(reporter.requests, hasLength(1));
        expect(async.pendingTimers, isEmpty);
      });
    });
  });

  group('a report rejected after close', () {
    test('logs a warning naming the rejection when the report sent on close '
        'is rejected', () {
      fakeAsync((async) {
        reporter.outcome = const TelemetryReportRejected('status 401');
        final collector = createCollector()..evaluatedConfig(evaluation());

        unawaited(collector.close());
        async.flushMicrotasks();

        expect(logger.warnings, [
          '[TelemetryEventCollector] A telemetry report was rejected with '
              'status 401.',
        ]);
      });
    });

    test('begins no pause when the report sent on close is rejected', () {
      fakeAsync((async) {
        reporter.outcome = const TelemetryReportRejected('status 401');
        final collector = createCollector()..evaluatedConfig(evaluation());

        unawaited(collector.close());
        async.flushMicrotasks();

        expect(async.pendingTimers, isEmpty);
      });
    });

    test('begins no pause when the rejection arrives after close', () {
      fakeAsync((async) {
        final collector = createCollector()..evaluatedConfig(evaluation());
        reporter
          ..outcome = const TelemetryReportRejected('status 401')
          ..gate = Completer<void>();
        unawaited(collector.flush());
        async.flushMicrotasks();

        unawaited(collector.close());
        reporter.gate!.complete();
        async.flushMicrotasks();

        expect(async.pendingTimers, isEmpty);
        expect(logger.warnings, [
          '[TelemetryEventCollector] A telemetry report was rejected with '
              'status 401.',
        ]);
      });
    });
  });

  test('schedules no flush when it is closed just as a report is answered', () {
    fakeAsync((async) {
      final collector = createCollector()..evaluatedConfig(evaluation());
      reporter.gate = Completer<void>();
      unawaited(collector.flush());
      async.flushMicrotasks();

      unawaited(collector.close());
      reporter.gate!.complete();
      async.flushMicrotasks();

      expect(async.pendingTimers, isEmpty);
    });
  });
}
