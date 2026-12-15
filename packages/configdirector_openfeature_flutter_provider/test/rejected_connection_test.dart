import 'dart:async';
import 'dart:convert';

import 'package:configdirector_openfeature_flutter_provider/configdirector_openfeature_flutter_provider.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openfeature_dart_client_sdk/openfeature_dart_client_sdk_experimental.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late OpenFeatureAPI api;
  late List<StreamController<List<int>>> streams;

  setUp(() {
    api = createIsolatedOpenFeatureAPI(
      lifecycleTimeout: const Duration(seconds: 2),
    );
    streams = [];
  });

  tearDown(() => api.shutdown());

  tearDown(() {
    for (final stream in streams) {
      unawaited(stream.close());
    }
  });

  String darkModeConfigSet() => jsonEncode({
    'environmentId': 'env-id',
    'projectId': 'project-id',
    'kind': 'full',
    'configs': {
      'dark-mode': {
        'id': 'dark-mode-id',
        'key': 'dark-mode',
        'type': 'boolean',
        'value': 'true',
        'valueId': 'value-id',
      },
    },
  });

  MockClient serverRejectingTheFirstConnection() {
    var connections = 0;
    return MockClient.streaming((request, _) async {
      connections++;
      final stream = StreamController<List<int>>();
      streams.add(stream);
      if (connections == 1) {
        return http.StreamedResponse(stream.stream, 401);
      }
      stream.add(utf8.encode('data: ${darkModeConfigSet()}\n\n'));
      return http.StreamedResponse(
        stream.stream,
        200,
        headers: const {'content-type': 'text/event-stream'},
      );
    });
  }

  test('reports ready once when a retry is accepted after ConfigDirector '
      'rejected the client SDK key', () {
    fakeAsync((async) {
      http.runWithClient(() {
        final client = api.getClient();
        final reportedEvents = <ProviderEventDetails>[];
        final reportedStatuses = <ProviderStatus>[];
        for (final eventType in ProviderEventType.values) {
          api.addHandler(eventType, (event) {
            reportedEvents.add(event);
            reportedStatuses.add(client.providerStatus);
          });
        }
        final provider = ConfigDirectorProvider(
          clientSdkKey: 'a-client-sdk-key',
          options: ConfigDirectorClientOptions(
            logger: ConsoleLogger(level: ConfigDirectorLogLevel.off),
            metadata: const ConfigDirectorMetaContext(
              appName: 'test-app',
              appVersion: '1.2.3',
            ),
            caching: const CachingOptions(enabled: false),
            connection: const ConnectionOptions(pauseWhileBackgrounded: false),
          ),
        );
        Object? registrationFailure;
        unawaited(
          api.setProviderAndWait(provider).catchError((Object error) {
            registrationFailure = error;
          }),
        );
        async.elapse(const Duration(seconds: 1));
        reportedStatuses.add(client.providerStatus);

        expect(registrationFailure, isA<OpenFeatureException>());
        expect(client.providerStatus, ProviderStatus.error);

        async.elapse(const Duration(seconds: 60));
        reportedStatuses.add(client.providerStatus);

        expect(client.providerStatus, ProviderStatus.ready);
        expect(
          reportedEvents.where(
            (event) => event.type == ProviderEventType.ready,
          ),
          hasLength(1),
        );
        expect(client.getBooleanValue('dark-mode', false), isTrue);
        expect(reportedStatuses, everyElement(isNot(ProviderStatus.fatal)));
        expect(
          reportedEvents.map((event) => event.errorCode),
          everyElement(isNot(ErrorCode.providerFatal)),
        );
      }, serverRejectingTheFirstConnection);
    });
  });
}
