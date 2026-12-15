import 'dart:async';

import 'package:configdirector_flutter_client_sdk/src/client/client_events.dart';
import 'package:configdirector_flutter_client_sdk/src/errors.dart';
import 'package:configdirector_flutter_client_sdk/src/transport/transport.dart';
import 'package:configdirector_flutter_client_sdk/src/types.dart';
import 'package:flutter_test/flutter_test.dart';

const Duration _connectTimeout = Duration(seconds: 3);

T disposedAfterTheTest<T extends Transport>(T transport) {
  addTearDown(transport.dispose);
  return transport;
}

List<ConfigDirectorConnectionException> rejectionsOf(Transport transport) {
  final rejections = <ConfigDirectorConnectionException>[];
  transport.connectionRejections.listen(rejections.add);
  return rejections;
}

void startConnecting(Transport transport) => unawaited(
  transport.connect(
    const ConfigDirectorContext(),
    _connectTimeout,
    ClientConnectAction.initialization,
  ),
);
