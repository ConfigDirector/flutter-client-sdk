import 'dart:async';
import 'dart:convert';

import 'package:configdirector_flutter_client_sdk/src/client/client_events.dart';
import 'package:configdirector_flutter_client_sdk/src/client_session.dart';
import 'package:configdirector_flutter_client_sdk/src/transport/streaming_transport.dart';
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

void main() {
  late RecordingLogger logger;
  late List<http.BaseRequest> requests;
  late List<StreamController<List<int>>> bodies;
  late List<Duration> requestedRetryDelays;

  setUp(() {
    logger = RecordingLogger();
    requests = [];
    bodies = [];
    requestedRetryDelays = [];
  });

  tearDown(() {
    for (final body in bodies) {
      if (!body.isClosed) {
        unawaited(body.close());
      }
    }
  });

  TransportOptions transportOptions(
    http.Client client, {
    required ConnectionRetryDelay? connectionRetryDelay,
    bool ephemeral = false,
    double randomFraction = 0,
  }) => TransportOptions(
    clientSdkKey: 'a-client-sdk-key',
    baseUrl: Uri.parse('https://sdk.example.com'),
    metaContext: const SdkMetaContext(
      sdkName: 'flutter-client-sdk',
      sdkVersion: '0.0.1',
    ),
    clientSession: ClientSession(
      instanceId: 'instance-id',
      ephemeral: ephemeral,
    ),
    logger: logger,
    connectionRetryDelay: connectionRetryDelay,
    httpClient: client,
    randomFraction: () => randomFraction,
  );

  TransportOptions optionsWith(
    http.Client client, {
    bool ephemeral = false,
    double randomFraction = 0,
  }) => transportOptions(
    client,
    connectionRetryDelay: (attempt) {
      final delay = Duration(milliseconds: attempt);
      requestedRetryDelays.add(delay);
      return delay;
    },
    ephemeral: ephemeral,
    randomFraction: randomFraction,
  );

  /// A client that opens a server-sent events stream the test can write to.
  MockClient streamingClient({int status = 200}) =>
      MockClient.streaming((request, _) async {
        requests.add(request);
        final body = StreamController<List<int>>();
        bodies.add(body);
        return http.StreamedResponse(
          body.stream,
          status,
          headers: const {'content-type': 'text/event-stream'},
        );
      });

  void sendEvent(String data) =>
      bodies.last.add(utf8.encode('data: $data\n\n'));

  String configSetBody({
    Map<String, Object?> configs = const {},
    String kind = 'full',
  }) => jsonEncode({
    'environmentId': 'env-id',
    'projectId': 'project-id',
    'kind': kind,
    'configs': configs,
  });

  test('opens a stream against the SSE endpoint with the payload', () async {
    final transport = StreamingTransport(optionsWith(streamingClient()));
    addTearDown(transport.dispose);

    await transport.connect(
      const ConfigDirectorContext(id: 'user-1'),
      _timeout,
      ClientConnectAction.initialization,
    );

    final request = requests.single as http.Request;
    expect(request.method, 'POST');
    expect(request.url, Uri.parse('https://sdk.example.com/client/sse/v1'));
    expect(request.headers['Accept'], 'text/event-stream');
    expect(jsonDecode(request.body), {
      'givenContext': {'id': 'user-1'},
      'metaContext': {'sdkName': 'flutter-client-sdk', 'sdkVersion': '0.0.1'},
      'clientSdkKey': 'a-client-sdk-key',
      'instanceId': 'instance-id',
    });
  });

  test('sends the context kind in the given context', () async {
    final transport = StreamingTransport(optionsWith(streamingClient()));
    addTearDown(transport.dispose);

    await transport.connect(
      const ConfigDirectorContext(id: 'device-42', kind: 'device'),
      _timeout,
      ClientConnectAction.initialization,
    );

    final request = requests.single as http.Request;
    expect(jsonDecode(request.body)['givenContext'], {
      'id': 'device-42',
      'kind': 'device',
    });
  });

  test(
    'marks the instance ID ephemeral in the payload when it is not backed by '
    'storage',
    () async {
      final transport = StreamingTransport(
        optionsWith(streamingClient(), ephemeral: true),
      );
      addTearDown(transport.dispose);

      await transport.connect(
        const ConfigDirectorContext(),
        _timeout,
        ClientConnectAction.initialization,
      );

      final request = requests.single as http.Request;
      expect(
        jsonDecode(request.body),
        allOf(
          containsPair('instanceId', 'instance-id'),
          containsPair('ephemeral', true),
        ),
      );
    },
  );

  test('emits a config set for every message received', () async {
    final transport = StreamingTransport(optionsWith(streamingClient()));
    addTearDown(transport.dispose);

    final configSets = <ConfigSet>[];
    transport.configSets.listen(configSets.add);
    await transport.connect(
      const ConfigDirectorContext(),
      _timeout,
      ClientConnectAction.initialization,
    );

    sendEvent(
      configSetBody(
        configs: {
          'dark-mode': {
            'id': 'dark-mode-id',
            'key': 'dark-mode',
            'type': 'boolean',
            'value': 'true',
            'valueId': 'value-id',
          },
        },
      ),
    );
    sendEvent(configSetBody(kind: 'delta'));
    await pumpEventQueue();

    expect(configSets.length, 2);
    expect(configSets.first.configs['dark-mode']?.value, 'true');
    expect(configSets.last.kind, ConfigSetKind.delta);
  });

  test(
    'logs and skips a malformed message instead of failing the stream',
    () async {
      final transport = StreamingTransport(optionsWith(streamingClient()));
      addTearDown(transport.dispose);

      final configSets = <ConfigSet>[];
      transport.configSets.listen(configSets.add);
      await transport.connect(
        const ConfigDirectorContext(),
        _timeout,
        ClientConnectAction.initialization,
      );

      sendEvent('not json');
      sendEvent(configSetBody());
      await pumpEventQueue();

      expect(configSets.length, 1);
      expect(
        logger.messages.any(
          (message) => message.contains('Error parsing and dispatching'),
        ),
        isTrue,
      );
    },
  );

  test('logs and skips a message that is not a JSON object', () async {
    final transport = StreamingTransport(optionsWith(streamingClient()));
    addTearDown(transport.dispose);

    final configSets = <ConfigSet>[];
    transport.configSets.listen(configSets.add);
    await transport.connect(
      const ConfigDirectorContext(),
      _timeout,
      ClientConnectAction.initialization,
    );

    sendEvent('[1, 2, 3]');
    sendEvent(configSetBody());
    await pumpEventQueue();

    expect(configSets.length, 1);
    expect(logger.messages, contains(contains('not a JSON object')));
  });

  test('logs and skips a message whose fields have the wrong types', () async {
    final transport = StreamingTransport(optionsWith(streamingClient()));
    addTearDown(transport.dispose);

    final configSets = <ConfigSet>[];
    transport.configSets.listen(configSets.add);
    await transport.connect(
      const ConfigDirectorContext(),
      _timeout,
      ClientConnectAction.initialization,
    );

    sendEvent(
      configSetBody(
        configs: {
          'dark-mode': {'id': 1, 'key': 'dark-mode', 'type': 'boolean'},
        },
      ),
    );
    sendEvent(configSetBody());
    await pumpEventQueue();

    expect(configSets.length, 1);
    expect(
      logger.messages.any(
        (message) => message.contains('Error parsing and dispatching'),
      ),
      isTrue,
    );
  });

  test('reports the connection as established once the stream opens', () async {
    final transport = StreamingTransport(optionsWith(streamingClient()));
    addTearDown(transport.dispose);

    final outcome = await transport.connect(
      const ConfigDirectorContext(),
      _timeout,
      ClientConnectAction.initialization,
    );

    expect(outcome, ConnectOutcome.connected);
  });

  test('retries after a recoverable failure', () async {
    var attempts = 0;
    final client = MockClient.streaming((request, _) async {
      requests.add(request);
      attempts++;
      if (attempts == 1) {
        return http.StreamedResponse(const Stream<List<int>>.empty(), 503);
      }
      final body = StreamController<List<int>>();
      bodies.add(body);
      return http.StreamedResponse(body.stream, 200);
    });
    final transport = StreamingTransport(optionsWith(client));
    addTearDown(transport.dispose);

    await transport.connect(
      const ConfigDirectorContext(),
      _timeout,
      ClientConnectAction.initialization,
    );

    expect(attempts, 2);
    expect(requestedRetryDelays, [const Duration(milliseconds: 1)]);
  });

  test('retries after a rate limit response', () async {
    var attempts = 0;
    final client = MockClient.streaming((request, _) async {
      requests.add(request);
      attempts++;
      if (attempts == 1) {
        return http.StreamedResponse(const Stream<List<int>>.empty(), 429);
      }
      final body = StreamController<List<int>>();
      bodies.add(body);
      return http.StreamedResponse(body.stream, 200);
    });
    final transport = StreamingTransport(optionsWith(client));
    addTearDown(transport.dispose);

    await transport.connect(
      const ConfigDirectorContext(),
      _timeout,
      ClientConnectAction.initialization,
    );

    expect(attempts, 2);
    expect(requestedRetryDelays, [const Duration(milliseconds: 1)]);
  });

  test('returns once the timeout elapses without failing', () async {
    final client = MockClient.streaming((request, _) {
      requests.add(request);
      return Completer<http.StreamedResponse>().future;
    });
    final transport = StreamingTransport(optionsWith(client));
    addTearDown(transport.dispose);

    await expectLater(
      transport.connect(
        const ConfigDirectorContext(),
        const Duration(milliseconds: 20),
        ClientConnectAction.initialization,
      ),
      completion(ConnectOutcome.connected),
    );
  });

  test('reconnecting replaces the previous stream', () async {
    final transport = StreamingTransport(optionsWith(streamingClient()));
    addTearDown(transport.dispose);

    final configSets = <ConfigSet>[];
    transport.configSets.listen(configSets.add);
    await transport.connect(
      const ConfigDirectorContext(id: 'user-1'),
      _timeout,
      ClientConnectAction.initialization,
    );
    final firstBody = bodies.last;

    await transport.connect(
      const ConfigDirectorContext(id: 'user-2'),
      _timeout,
      ClientConnectAction.initialization,
    );
    firstBody.add(utf8.encode('data: ${configSetBody()}\n\n'));
    sendEvent(configSetBody());
    await pumpEventQueue();

    expect(requests.length, 2);
    expect(configSets.length, 1);
  });

  test(
    'close stops the connection but leaves the transport reusable',
    () async {
      final transport = StreamingTransport(optionsWith(streamingClient()));
      addTearDown(transport.dispose);

      await transport.connect(
        const ConfigDirectorContext(),
        _timeout,
        ClientConnectAction.initialization,
      );
      transport.close();

      final configSets = <ConfigSet>[];
      transport.configSets.listen(configSets.add);
      sendEvent(configSetBody());
      await pumpEventQueue();
      expect(configSets, isEmpty);

      await transport.connect(
        const ConfigDirectorContext(),
        _timeout,
        ClientConnectAction.initialization,
      );
      sendEvent(configSetBody());
      await pumpEventQueue();

      expect(configSets.length, 1);
    },
  );

  group('a rejected request', () {
    MockClient serverAnswering(List<int> statuses) =>
        MockClient.streaming((request, _) async {
          requests.add(request);
          final status =
              statuses[requests.length - 1 < statuses.length
                  ? requests.length - 1
                  : statuses.length - 1];
          final body = StreamController<List<int>>();
          bodies.add(body);
          return http.StreamedResponse(
            body.stream,
            status,
            headers: const {'content-type': 'text/event-stream'},
          );
        });

    StreamingTransport transportAnswering(
      List<int> statuses, {
      double randomFraction = randomFractionOfTheShortestWait,
    }) => disposedAfterTheTest(
      StreamingTransport(
        optionsWith(serverAnswering(statuses), randomFraction: randomFraction),
      ),
    );

    test('is rejected for a 401, naming the next wait', () async {
      final transport = transportAnswering([401]);
      final rejections = rejectionsOf(transport);

      final outcome = await transport.connect(
        const ConfigDirectorContext(),
        _timeout,
        ClientConnectAction.initialization,
      );

      expect(outcome, ConnectOutcome.rejected);
      expect(
        rejections.single.message,
        'Connection failed with status: 401. The client will try again in 30 '
        'seconds.',
      );
      expect(rejections.single.status, 401);
    });

    test('returns from connect before the timeout once the server rejects the '
        'request', () {
      fakeAsync((async) {
        final transport = transportAnswering([401]);

        ConnectOutcome? outcome;
        unawaited(
          transport
              .connect(
                const ConfigDirectorContext(),
                _timeout,
                ClientConnectAction.initialization,
              )
              .then((value) => outcome = value),
        );
        async.flushMicrotasks();

        expect(outcome, ConnectOutcome.rejected);
      });
    });

    test('serves the new values once the server accepts the request after a '
        '401', () {
      fakeAsync((async) {
        final transport = transportAnswering([401, 200]);
        final configSets = <ConfigSet>[];
        transport.configSets.listen(configSets.add);

        startConnecting(transport);
        async.elapse(const Duration(seconds: 30));
        sendEvent(configSetBody());
        async.flushMicrotasks();

        expect(requests, hasLength(2));
        expect(configSets, hasLength(1));
      });
    });

    test('sends no request before the wait spread over the whole step is '
        'over', () {
      fakeAsync((async) {
        final transport = transportAnswering([
          401,
        ], randomFraction: randomFractionOfTheLongestWait);

        startConnecting(transport);
        async.elapse(const Duration(milliseconds: 59998));
        expect(requests, hasLength(1));

        async.elapse(const Duration(milliseconds: 1));
        expect(requests, hasLength(2));
      });
    });

    test('waits the second step after a second rejected request in a row', () {
      fakeAsync((async) {
        final transport = transportAnswering([401]);

        startConnecting(transport);
        async.elapse(const Duration(seconds: 30));
        async.elapse(
          const Duration(seconds: 60) - const Duration(milliseconds: 1),
        );
        expect(requests, hasLength(2));

        async.elapse(const Duration(milliseconds: 1));
        expect(requests, hasLength(3));
      });
    });

    test('reports one rejection in full for rejected requests in a row', () {
      fakeAsync((async) {
        final transport = transportAnswering([401]);
        final rejections = rejectionsOf(transport);

        startConnecting(transport);
        async.elapse(const Duration(seconds: 90));

        expect(requests, hasLength(3));
        expect(rejections, hasLength(1));
      });
    });

    test('logs one warning naming the next wait for a later rejection in a '
        'row', () {
      fakeAsync((async) {
        final transport = transportAnswering([401]);

        startConnecting(transport);
        async.elapse(const Duration(seconds: 30));

        expect(logger.warnings, [
          '[StreamingTransport] Connection failed with status: 401 again. The '
              'client will try again in 1 minute.',
        ]);
      });
    });

    test('reports a rejection in full again once the stream has opened', () {
      fakeAsync((async) {
        final transport = transportAnswering([401, 200, 401]);
        final rejections = rejectionsOf(transport);

        startConnecting(transport);
        async.elapse(const Duration(seconds: 30));
        unawaited(bodies.last.close());
        async.elapse(const Duration(milliseconds: 1));

        expect(requests, hasLength(3));
        expect(rejections.map((rejection) => rejection.message), [
          endsWith('The client will try again in 30 seconds.'),
          endsWith('The client will try again in 30 seconds.'),
        ]);
      });
    });

    test('reports in full the first rejection of a new connect, waiting the '
        'next step', () {
      fakeAsync((async) {
        final transport = transportAnswering([401]);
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

    test('reports no rejection for a 429', () {
      fakeAsync((async) {
        final transport = transportAnswering([429]);
        final rejections = rejectionsOf(transport);

        startConnecting(transport);
        async.elapse(const Duration(seconds: 5));

        expect(requests.length, greaterThan(1));
        expect(rejections, isEmpty);
      });
    });

    test('sends no retry once it is closed during the rejection wait', () {
      fakeAsync((async) {
        final transport = transportAnswering([401]);
        startConnecting(transport);
        async.elapse(const Duration(seconds: 1));

        transport.close();
        async.elapse(const Duration(minutes: 5));

        expect(requests, hasLength(1));
      });
    });
  });

  group('another failure', () {
    StreamingTransport transportSpreadingTheRetryDelay({
      required double randomFraction,
    }) {
      final transport = StreamingTransport(
        transportOptions(
          MockClient.streaming((request, _) async {
            requests.add(request);
            return http.StreamedResponse(const Stream<List<int>>.empty(), 500);
          }),
          connectionRetryDelay: null,
          randomFraction: randomFraction,
        ),
      );
      addTearDown(transport.dispose);
      return transport;
    }

    test('waits half of the first step of two seconds at the lowest random '
        'fraction', () {
      fakeAsync((async) {
        final transport = transportSpreadingTheRetryDelay(randomFraction: 0);

        unawaited(
          transport.connect(
            const ConfigDirectorContext(),
            _timeout,
            ClientConnectAction.initialization,
          ),
        );
        async.elapse(const Duration(milliseconds: 999));
        expect(requests, hasLength(1));

        async.elapse(const Duration(milliseconds: 1));
        expect(requests, hasLength(2));
      });
    });

    test('waits up to the whole first step of two seconds', () {
      fakeAsync((async) {
        final transport = transportSpreadingTheRetryDelay(
          randomFraction: randomFractionOfTheLongestWait,
        );

        unawaited(
          transport.connect(
            const ConfigDirectorContext(),
            _timeout,
            ClientConnectAction.initialization,
          ),
        );
        async.elapse(const Duration(milliseconds: 1998));
        expect(requests, hasLength(1));

        async.elapse(const Duration(milliseconds: 1));
        expect(requests, hasLength(2));
      });
    });
  });
}
