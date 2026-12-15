import 'dart:async';
import 'dart:convert';

import 'package:configdirector_flutter_client_sdk/src/client/client_events.dart';
import 'package:configdirector_flutter_client_sdk/src/client_session.dart';
import 'package:configdirector_flutter_client_sdk/src/constants.dart'
    as constants;
import 'package:configdirector_flutter_client_sdk/src/transport/polling_transport.dart';
import 'package:configdirector_flutter_client_sdk/src/transport/transport.dart';
import 'package:configdirector_flutter_client_sdk/src/types.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';
import 'support/random_fractions.dart';
import 'support/transports.dart';

const Duration _timeout = Duration(seconds: 3);

String configSetBody({
  Map<String, Object?> configs = const {},
  String kind = 'full',
  String? timestamp,
}) => jsonEncode({
  'environmentId': 'env-id',
  'projectId': 'project-id',
  'kind': kind,
  if (timestamp != null) 'timestamp': timestamp,
  'configs': configs,
});

Map<String, Object?> configJson(String key, String type, String value) => {
  'id': '$key-id',
  'key': key,
  'type': type,
  'value': value,
  'valueId': 'value-id',
};

String planConfigSetBody(String plan, {required String timestamp}) =>
    configSetBody(
      configs: {'plan': configJson('plan', 'string', plan)},
      timestamp: timestamp,
    );

void main() {
  late RecordingLogger logger;
  late List<http.Request> requests;

  setUp(() {
    logger = RecordingLogger();
    requests = [];
  });

  TransportOptions optionsWith(
    http.Client client, {
    Duration pollingInterval = constants.defaultPollingInterval,
    bool ephemeral = false,
    double randomFraction = 0,
  }) => TransportOptions(
    clientSdkKey: 'a-client-sdk-key',
    baseUrl: Uri.parse('https://sdk.example.com'),
    metaContext: const SdkMetaContext(
      sdkName: 'flutter-client-sdk',
      sdkVersion: '0.0.1',
      metadata: ConfigDirectorMetaContext(
        appName: 'test-app',
        appVersion: '1.2.3',
      ),
    ),
    clientSession: ClientSession(
      instanceId: 'instance-id',
      ephemeral: ephemeral,
    ),
    logger: logger,
    connectionRetryDelay: (_) => Duration.zero,
    httpClient: client,
    pollingInterval: pollingInterval,
    randomFraction: () => randomFraction,
  );

  MockClient respondWith(List<http.Response> responses) {
    var index = 0;
    return MockClient((request) async {
      requests.add(request);
      return responses[index++ < responses.length
          ? index - 1
          : responses.length - 1];
    });
  }

  test('posts the payload to the polling endpoint', () async {
    final transport = PollingTransport(
      optionsWith(respondWith([http.Response(configSetBody(), 200)])),
    );
    addTearDown(transport.dispose);

    final outcome = await transport.connect(
      const ConfigDirectorContext(id: 'user-1', name: 'Ada'),
      _timeout,
      ClientConnectAction.initialization,
    );

    expect(outcome, ConnectOutcome.connected);
    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.url, Uri.parse('https://sdk.example.com/client/polling/v1'));
    expect(jsonDecode(request.body), {
      'givenContext': {'id': 'user-1', 'name': 'Ada'},
      'metaContext': {
        'appName': 'test-app',
        'appVersion': '1.2.3',
        'sdkName': 'flutter-client-sdk',
        'sdkVersion': '0.0.1',
      },
      'clientSdkKey': 'a-client-sdk-key',
      'instanceId': 'instance-id',
    });
  });

  test('sends the context kind in the given context', () async {
    final transport = PollingTransport(
      optionsWith(respondWith([http.Response(configSetBody(), 200)])),
    );
    addTearDown(transport.dispose);

    await transport.connect(
      const ConfigDirectorContext(id: 'device-42', kind: 'device'),
      _timeout,
      ClientConnectAction.initialization,
    );

    expect(jsonDecode(requests.single.body)['givenContext'], {
      'id': 'device-42',
      'kind': 'device',
    });
  });

  test(
    'marks the instance ID ephemeral in the payload when it is not backed by '
    'storage',
    () async {
      final transport = PollingTransport(
        optionsWith(
          respondWith([http.Response(configSetBody(), 200)]),
          ephemeral: true,
        ),
      );
      addTearDown(transport.dispose);

      await transport.connect(
        const ConfigDirectorContext(),
        _timeout,
        ClientConnectAction.initialization,
      );

      expect(
        jsonDecode(requests.single.body),
        allOf(
          containsPair('instanceId', 'instance-id'),
          containsPair('ephemeral', true),
        ),
      );
    },
  );

  test('emits the config set it receives', () async {
    final transport = PollingTransport(
      optionsWith(
        respondWith([
          http.Response(
            configSetBody(
              configs: {
                'dark-mode': configJson('dark-mode', 'boolean', 'true'),
              },
            ),
            200,
          ),
        ]),
      ),
    );
    addTearDown(transport.dispose);

    final received = transport.configSets.first;
    await transport.connect(
      const ConfigDirectorContext(),
      _timeout,
      ClientConnectAction.initialization,
    );

    final configSet = await received;
    expect(configSet.kind, ConfigSetKind.full);
    expect(configSet.configs['dark-mode']?.value, 'true');
    expect(configSet.configs['dark-mode']?.type, ConfigType.boolean);
  });

  test('echoes the last timestamp back on the next poll', () {
    fakeAsync((async) {
      final transport = PollingTransport(
        optionsWith(
          respondWith([
            http.Response(
              configSetBody(timestamp: '2026-08-02T00:00:00Z'),
              200,
            ),
          ]),
          pollingInterval: const Duration(seconds: 30),
        ),
      );
      addTearDown(transport.dispose);

      unawaited(
        transport.connect(
          const ConfigDirectorContext(),
          _timeout,
          ClientConnectAction.initialization,
        ),
      );
      async.elapse(const Duration(seconds: 31));

      expect(requests.length, 2);
      expect(
        jsonDecode(requests.first.body),
        isNot(contains('lastUpdateTimestamp')),
      );
      expect(
        (jsonDecode(requests.last.body) as Map)['lastUpdateTimestamp'],
        '2026-08-02T00:00:00Z',
      );
    });
  });

  test('sends no timestamp on the first fetch of a later connect', () async {
    final transport = PollingTransport(
      optionsWith(
        respondWith([
          http.Response(configSetBody(timestamp: '2026-08-02T00:00:00Z'), 200),
        ]),
      ),
    );
    addTearDown(transport.dispose);

    await transport.connect(
      const ConfigDirectorContext(id: 'user-a'),
      _timeout,
      ClientConnectAction.initialization,
    );
    await transport.connect(
      const ConfigDirectorContext(id: 'user-b'),
      _timeout,
      ClientConnectAction.contextUpdate,
    );

    expect(requests, hasLength(2));
    expect(
      jsonDecode(requests.last.body),
      isNot(contains('lastUpdateTimestamp')),
    );
  });

  test('keeps polling on the configured interval', () {
    fakeAsync((async) {
      final transport = PollingTransport(
        optionsWith(
          respondWith([http.Response(configSetBody(), 200)]),
          pollingInterval: const Duration(seconds: 10),
        ),
      );
      addTearDown(transport.dispose);

      unawaited(
        transport.connect(
          const ConfigDirectorContext(),
          _timeout,
          ClientConnectAction.initialization,
        ),
      );
      async.elapse(const Duration(seconds: 35));

      expect(requests.length, 4);
    });
  });

  test('stops polling once closed', () {
    fakeAsync((async) {
      final transport = PollingTransport(
        optionsWith(
          respondWith([http.Response(configSetBody(), 200)]),
          pollingInterval: const Duration(seconds: 10),
        ),
      );
      addTearDown(transport.dispose);

      unawaited(
        transport.connect(
          const ConfigDirectorContext(),
          _timeout,
          ClientConnectAction.initialization,
        ),
      );
      async.elapse(const Duration(seconds: 15));
      transport.close();
      async.elapse(const Duration(seconds: 60));

      expect(requests.length, 2);
    });
  });

  test('a connect overtaken by a newer one does not keep polling', () {
    fakeAsync((async) {
      final transport = PollingTransport(
        optionsWith(
          MockClient((request) async {
            requests.add(request);
            if (request.body.contains('"id":"user-1"')) {
              await Future<void>.delayed(const Duration(seconds: 2));
            }
            return http.Response(configSetBody(), 200);
          }),
          pollingInterval: const Duration(seconds: 10),
        ),
      );
      addTearDown(transport.dispose);

      unawaited(
        transport.connect(
          const ConfigDirectorContext(id: 'user-1'),
          _timeout,
          ClientConnectAction.initialization,
        ),
      );
      unawaited(
        transport.connect(
          const ConfigDirectorContext(id: 'user-2'),
          _timeout,
          ClientConnectAction.initialization,
        ),
      );
      async.elapse(const Duration(seconds: 25));

      final polled = requests.skip(2).map((request) => request.body);
      expect(polled, hasLength(2));
      expect(polled, everyElement(contains('"id":"user-2"')));
    });
  });

  test('does not start polling when closed while connecting', () {
    fakeAsync((async) {
      final transport = PollingTransport(
        optionsWith(
          MockClient((request) async {
            requests.add(request);
            await Future<void>.delayed(const Duration(seconds: 1));
            return http.Response(configSetBody(), 200);
          }),
          pollingInterval: const Duration(seconds: 10),
        ),
      );
      addTearDown(transport.dispose);

      unawaited(
        transport.connect(
          const ConfigDirectorContext(),
          _timeout,
          ClientConnectAction.initialization,
        ),
      );
      transport.close();
      async.elapse(const Duration(seconds: 35));

      expect(requests, hasLength(1));
    });
  });

  test('a first fetch that lands after a later connect emits nothing', () {
    fakeAsync((async) {
      final transport = PollingTransport(
        optionsWith(
          MockClient((request) async {
            requests.add(request);
            if (request.body.contains('lastUpdateTimestamp')) {
              return http.Response('', 204);
            }
            if (request.body.contains('"id":"user-a"')) {
              await Future<void>.delayed(const Duration(seconds: 2));
              return http.Response(
                planConfigSetBody(
                  'for-user-a',
                  timestamp: '2026-11-21T10:00:00Z',
                ),
                200,
              );
            }
            return http.Response(
              planConfigSetBody(
                'for-user-b',
                timestamp: '2026-11-21T11:00:00Z',
              ),
              200,
            );
          }),
          pollingInterval: const Duration(seconds: 10),
        ),
      );
      addTearDown(transport.dispose);
      final receivedPlans = <String?>[];
      transport.configSets.listen(
        (configSet) => receivedPlans.add(configSet.configs['plan']?.value),
      );

      unawaited(
        transport.connect(
          const ConfigDirectorContext(id: 'user-a'),
          _timeout,
          ClientConnectAction.initialization,
        ),
      );
      async.elapse(const Duration(milliseconds: 500));
      unawaited(
        transport.connect(
          const ConfigDirectorContext(id: 'user-b'),
          _timeout,
          ClientConnectAction.contextUpdate,
        ),
      );
      async.elapse(const Duration(seconds: 11));

      expect(receivedPlans, ['for-user-b']);
      expect(
        (jsonDecode(requests.last.body) as Map)['lastUpdateTimestamp'],
        '2026-11-21T11:00:00Z',
      );
    });
  });

  test('a poll in flight when a new connect starts emits nothing', () {
    fakeAsync((async) {
      final transport = PollingTransport(
        optionsWith(
          MockClient((request) async {
            requests.add(request);
            final isPoll = request.body.contains('lastUpdateTimestamp');
            final isForUserA = request.body.contains('"id":"user-a"');
            if (isPoll && isForUserA) {
              await Future<void>.delayed(const Duration(seconds: 2));
              return http.Response(
                planConfigSetBody(
                  'polled-for-user-a',
                  timestamp: '2026-11-21T10:30:00Z',
                ),
                200,
              );
            }
            if (isPoll) {
              return http.Response('', 204);
            }
            if (isForUserA) {
              return http.Response(
                planConfigSetBody(
                  'for-user-a',
                  timestamp: '2026-11-21T10:00:00Z',
                ),
                200,
              );
            }
            return http.Response(
              planConfigSetBody(
                'for-user-b',
                timestamp: '2026-11-21T11:00:00Z',
              ),
              200,
            );
          }),
          pollingInterval: const Duration(seconds: 10),
        ),
      );
      addTearDown(transport.dispose);
      final receivedPlans = <String?>[];
      transport.configSets.listen(
        (configSet) => receivedPlans.add(configSet.configs['plan']?.value),
      );

      unawaited(
        transport.connect(
          const ConfigDirectorContext(id: 'user-a'),
          _timeout,
          ClientConnectAction.initialization,
        ),
      );
      async.elapse(const Duration(seconds: 11));
      unawaited(
        transport.connect(
          const ConfigDirectorContext(id: 'user-b'),
          _timeout,
          ClientConnectAction.contextUpdate,
        ),
      );
      async.elapse(const Duration(seconds: 11));

      expect(receivedPlans, ['for-user-a', 'for-user-b']);
      expect(
        (jsonDecode(requests.last.body) as Map)['lastUpdateTimestamp'],
        '2026-11-21T11:00:00Z',
      );
    });
  });

  test('a poll in flight when closed emits nothing', () {
    fakeAsync((async) {
      final transport = PollingTransport(
        optionsWith(
          MockClient((request) async {
            requests.add(request);
            if (request.body.contains('lastUpdateTimestamp')) {
              await Future<void>.delayed(const Duration(seconds: 2));
              return http.Response(
                planConfigSetBody('polled', timestamp: '2026-11-21T10:30:00Z'),
                200,
              );
            }
            return http.Response(
              planConfigSetBody('connected', timestamp: '2026-11-21T10:00:00Z'),
              200,
            );
          }),
          pollingInterval: const Duration(seconds: 10),
        ),
      );
      addTearDown(transport.dispose);
      final receivedPlans = <String?>[];
      transport.configSets.listen(
        (configSet) => receivedPlans.add(configSet.configs['plan']?.value),
      );

      unawaited(
        transport.connect(
          const ConfigDirectorContext(),
          _timeout,
          ClientConnectAction.initialization,
        ),
      );
      async.elapse(const Duration(seconds: 11));
      transport.close();
      async.elapse(const Duration(seconds: 2));

      expect(receivedPlans, ['connected']);
    });
  });

  test('keeps polling after a transient failure so the client can recover', () {
    fakeAsync((async) {
      final transport = PollingTransport(
        optionsWith(
          respondWith([
            http.Response('server exploded', 500),
            http.Response(configSetBody(), 200),
          ]),
          pollingInterval: const Duration(seconds: 10),
        ),
      );
      addTearDown(transport.dispose);

      ConnectOutcome? outcome;
      unawaited(
        transport
            .connect(
              const ConfigDirectorContext(),
              _timeout,
              ClientConnectAction.initialization,
            )
            .then((result) => outcome = result),
      );
      async.elapse(const Duration(seconds: 11));

      expect(outcome, ConnectOutcome.connected);
      expect(
        logger.messages,
        contains(contains('The initial fetch failed, will keep polling')),
      );
      expect(requests.length, 2);
    });
  });

  test('keeps polling after a rate limit response', () {
    fakeAsync((async) {
      final transport = PollingTransport(
        optionsWith(
          respondWith([
            http.Response('too many requests', 429),
            http.Response(configSetBody(), 200),
          ]),
          pollingInterval: const Duration(seconds: 10),
        ),
      );
      addTearDown(transport.dispose);

      unawaited(
        transport.connect(
          const ConfigDirectorContext(),
          _timeout,
          ClientConnectAction.initialization,
        ),
      );
      async.elapse(const Duration(seconds: 11));

      expect(
        logger.messages,
        contains(contains('The initial fetch failed, will keep polling')),
      );
      expect(requests.length, 2);
    });
  });

  test('logs a malformed response body', () async {
    final transport = PollingTransport(
      optionsWith(respondWith([http.Response('not json', 200)])),
    );
    addTearDown(transport.dispose);

    await transport.connect(
      const ConfigDirectorContext(),
      _timeout,
      ClientConnectAction.initialization,
    );

    expect(logger.messages, contains(contains('will keep polling')));
    expect(logger.errors, contains(contains('Failed to parse the response')));
  });

  test('logs a response whose fields have the wrong types', () async {
    final transport = PollingTransport(
      optionsWith(
        respondWith([
          http.Response(
            configSetBody(
              configs: {
                'dark-mode': {'id': 1, 'key': 'dark-mode', 'type': 'boolean'},
              },
            ),
            200,
          ),
        ]),
      ),
    );
    addTearDown(transport.dispose);

    await transport.connect(
      const ConfigDirectorContext(),
      _timeout,
      ClientConnectAction.initialization,
    );

    expect(logger.errors, contains(contains('unexpected payload')));
  });

  test('logs a timed out request', () async {
    final transport = PollingTransport(
      optionsWith(
        MockClient((request) async {
          requests.add(request);
          await Future<void>.delayed(const Duration(seconds: 1));
          return http.Response(configSetBody(), 200);
        }),
      ),
    );
    addTearDown(transport.dispose);

    await transport.connect(
      const ConfigDirectorContext(),
      const Duration(milliseconds: 20),
      ClientConnectAction.initialization,
    );

    expect(logger.errors, contains(contains('timed out')));
  });

  test('ignores a 204 response', () async {
    final transport = PollingTransport(
      optionsWith(respondWith([http.Response('', 204)])),
    );
    addTearDown(transport.dispose);

    final configSets = <ConfigSet>[];
    transport.configSets.listen(configSets.add);
    await transport.connect(
      const ConfigDirectorContext(),
      _timeout,
      ClientConnectAction.initialization,
    );
    await pumpEventQueue();

    expect(configSets, isEmpty);
  });

  group('a rejected poll', () {
    const thirtySeconds = Duration(seconds: 30);

    PollingTransport transportAnswering(
      List<http.Response> responses, {
      Duration pollingInterval = thirtySeconds,
      double randomFraction = randomFractionOfTheShortestWait,
    }) => disposedAfterTheTest(
      PollingTransport(
        optionsWith(
          respondWith(responses),
          pollingInterval: pollingInterval,
          randomFraction: randomFraction,
        ),
      ),
    );

    test('is rejected for a 401, naming the server\'s answer and the next '
        'wait', () async {
      final transport = transportAnswering([
        http.Response('invalid sdk key', 401),
      ]);
      final rejections = rejectionsOf(transport);

      final outcome = await transport.connect(
        const ConfigDirectorContext(),
        _timeout,
        ClientConnectAction.initialization,
      );

      expect(outcome, ConnectOutcome.rejected);
      expect(
        rejections.single.message,
        'Connection failed with status: 401 (invalid sdk key). The client '
        'will try again in 30 seconds.',
      );
    });

    test('carries the status on the rejection', () async {
      final transport = transportAnswering([http.Response('', 403)]);
      final rejections = rejectionsOf(transport);

      await transport.connect(
        const ConfigDirectorContext(),
        _timeout,
        ClientConnectAction.initialization,
      );

      expect(rejections.single.status, 403);
    });

    test('leaves an empty server answer out of the rejection', () async {
      final transport = transportAnswering([http.Response('  ', 404)]);
      final rejections = rejectionsOf(transport);

      await transport.connect(
        const ConfigDirectorContext(),
        _timeout,
        ClientConnectAction.initialization,
      );

      expect(
        rejections.single.message,
        'Connection failed with status: 404. The client will try again in 30 '
        'seconds.',
      );
    });

    test('serves the new values once a poll is accepted after a 404', () {
      fakeAsync((async) {
        final transport = transportAnswering([
          http.Response('not found', 404),
          http.Response(
            configSetBody(
              configs: {'plan': configJson('plan', 'string', 'pro')},
            ),
            200,
          ),
        ]);
        final configSets = <ConfigSet>[];
        transport.configSets.listen(configSets.add);

        startConnecting(transport);
        async.elapse(thirtySeconds);

        expect(requests, hasLength(2));
        expect(configSets.single.configs.keys, ['plan']);
      });
    });

    test('sends no poll before a rejection wait longer than its polling '
        'interval is over', () {
      fakeAsync((async) {
        final transport = transportAnswering([
          http.Response('not found', 404),
        ], randomFraction: randomFractionOfTheLongestWait);

        startConnecting(transport);
        async.elapse(const Duration(milliseconds: 59998));
        expect(requests, hasLength(1));

        async.elapse(const Duration(milliseconds: 1));
        expect(requests, hasLength(2));
      });
    });

    test('sends no poll before a polling interval longer than the rejection '
        'wait is over', () {
      fakeAsync((async) {
        final transport = transportAnswering([
          http.Response('not found', 404),
        ], pollingInterval: const Duration(minutes: 2));

        startConnecting(transport);
        async.elapse(
          const Duration(minutes: 2) - const Duration(milliseconds: 1),
        );
        expect(requests, hasLength(1));

        async.elapse(const Duration(milliseconds: 1));
        expect(requests, hasLength(2));
      });
    });

    test('waits the second step after a second rejected poll in a row', () {
      fakeAsync((async) {
        final transport = transportAnswering([http.Response('not found', 404)]);

        startConnecting(transport);
        async.elapse(thirtySeconds);
        async.elapse(
          const Duration(seconds: 60) - const Duration(milliseconds: 1),
        );
        expect(requests, hasLength(2));

        async.elapse(const Duration(milliseconds: 1));
        expect(requests, hasLength(3));
      });
    });

    test('reports one rejection in full for rejected polls in a row', () {
      fakeAsync((async) {
        final transport = transportAnswering([http.Response('not found', 404)]);
        final rejections = rejectionsOf(transport);

        startConnecting(transport);
        async.elapse(const Duration(seconds: 90));

        expect(requests, hasLength(3));
        expect(rejections, hasLength(1));
      });
    });

    test('logs one warning naming the next wait for a later rejected poll in '
        'a row', () {
      fakeAsync((async) {
        final transport = transportAnswering([http.Response('not found', 404)]);

        startConnecting(transport);
        async.elapse(thirtySeconds);

        expect(logger.warnings, [
          '[PollingTransport] Connection failed with status: 404 (not found) '
              'again. The client will try again in 1 minute.',
        ]);
      });
    });

    test('reports in full a poll rejected after an accepted one', () {
      fakeAsync((async) {
        final transport = transportAnswering([
          http.Response(configSetBody(), 200),
          http.Response('not found', 404),
        ]);
        final rejections = rejectionsOf(transport);

        startConnecting(transport);
        async.elapse(thirtySeconds);

        expect(rejections, hasLength(1));
      });
    });

    test('polls on its interval again once a poll is accepted', () {
      fakeAsync((async) {
        final transport = transportAnswering([
          http.Response('not found', 404),
          http.Response(configSetBody(), 200),
        ]);

        startConnecting(transport);
        async.elapse(thirtySeconds * 3);

        expect(requests, hasLength(4));
      });
    });

    test('starts the count of rejections over once a poll is accepted', () {
      fakeAsync((async) {
        final transport = transportAnswering([
          http.Response('not found', 404),
          http.Response(configSetBody(), 200),
          http.Response('not found', 404),
        ]);
        final rejections = rejectionsOf(transport);

        startConnecting(transport);
        async.elapse(thirtySeconds * 2);

        expect(rejections.map((rejection) => rejection.message), [
          endsWith('The client will try again in 30 seconds.'),
          endsWith('The client will try again in 30 seconds.'),
        ]);
      });
    });

    test('sends a request at once when it connects again during the wait', () {
      fakeAsync((async) {
        final transport = transportAnswering([http.Response('not found', 404)]);
        final rejections = rejectionsOf(transport);
        startConnecting(transport);
        async.elapse(const Duration(seconds: 1));

        ConnectOutcome? outcome;
        unawaited(
          transport
              .connect(
                const ConfigDirectorContext(id: 'user-2'),
                _timeout,
                ClientConnectAction.contextUpdate,
              )
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();

        expect(requests, hasLength(2));
        expect(outcome, ConnectOutcome.rejected);
        expect(
          rejections.last.message,
          endsWith('The client will try again in 1 minute.'),
        );
      });
    });

    test('keeps polling on its interval after a 500', () {
      fakeAsync((async) {
        final transport = transportAnswering([http.Response('', 500)]);
        final rejections = rejectionsOf(transport);

        startConnecting(transport);
        async.elapse(thirtySeconds * 2);

        expect(requests, hasLength(3));
        expect(rejections, isEmpty);
      });
    });

    test('keeps polling on its interval after a 429', () {
      fakeAsync((async) {
        final transport = transportAnswering([http.Response('', 429)]);
        final rejections = rejectionsOf(transport);

        startConnecting(transport);
        async.elapse(thirtySeconds * 2);

        expect(requests, hasLength(3));
        expect(rejections, isEmpty);
      });
    });

    test('schedules no poll when a rejected poll is answered after close', () {
      fakeAsync((async) {
        final answer = Completer<http.Response>();
        final transport = PollingTransport(
          optionsWith(
            MockClient((request) {
              requests.add(request);
              return answer.future;
            }),
            pollingInterval: thirtySeconds,
          ),
        );
        addTearDown(transport.dispose);
        final rejections = rejectionsOf(transport);
        startConnecting(transport);
        async.flushMicrotasks();

        transport.close();
        answer.complete(http.Response('not found', 404));
        async.elapse(const Duration(minutes: 5));

        expect(requests, hasLength(1));
        expect(rejections, isEmpty);
      });
    });

    test('counts no rejection when a poll replaced by a newer connect is '
        'rejected', () {
      fakeAsync((async) {
        final answers = [
          Completer<http.Response>(),
          Completer<http.Response>(),
        ];
        final transport = disposedAfterTheTest(
          PollingTransport(
            optionsWith(
              MockClient((request) {
                requests.add(request);
                return answers[requests.length - 1].future;
              }),
              pollingInterval: thirtySeconds,
            ),
          ),
        );
        final rejections = rejectionsOf(transport);
        startConnecting(transport);
        async.flushMicrotasks();
        startConnecting(transport);
        async.flushMicrotasks();

        answers[0].complete(http.Response('not found', 404));
        answers[1].complete(http.Response('not found', 404));
        async.flushMicrotasks();

        expect(rejections.map((rejection) => rejection.message), [
          endsWith('The client will try again in 30 seconds.'),
        ]);
      });
    });

    test('logs the status of a poll replaced by a newer connect that is '
        'rejected', () {
      fakeAsync((async) {
        final answer = Completer<http.Response>();
        final transport = disposedAfterTheTest(
          PollingTransport(
            optionsWith(
              MockClient((request) {
                requests.add(request);
                return requests.length == 1
                    ? answer.future
                    : Future.value(http.Response(configSetBody(), 200));
              }),
              pollingInterval: thirtySeconds,
            ),
          ),
        );
        startConnecting(transport);
        async.flushMicrotasks();
        startConnecting(transport);
        async.flushMicrotasks();

        answer.complete(http.Response('not found', 401));
        async.flushMicrotasks();

        expect(logger.errors, [contains('Connection failed with status: 401')]);
      });
    });

    test('sends nothing once it is closed during the rejection wait', () {
      fakeAsync((async) {
        final transport = transportAnswering([http.Response('not found', 401)]);
        startConnecting(transport);
        async.elapse(const Duration(seconds: 1));

        transport.close();
        async.elapse(const Duration(minutes: 5));

        expect(requests, hasLength(1));
      });
    });
  });
}
