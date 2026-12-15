import 'package:configdirector_flutter_client_sdk/src/transport/retry_of_a_failed_request.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/random_fractions.dart';

RetryOfAFailedRequest _rejection(
  int rejectionsInARowBefore,
  double randomFraction,
) => retryOfAFailedRequest(
  requestRejected: true,
  rejectionsInARowBefore: rejectionsInARowBefore,
  failedAttemptsInARow: rejectionsInARowBefore + 1,
  applicationAskedForTheRequest: false,
  randomFraction: randomFraction,
);

RetryOfAFailedRequest _anotherFailure(
  int failedAttemptsInARow,
  double randomFraction,
) => retryOfAFailedRequest(
  requestRejected: false,
  rejectionsInARowBefore: 0,
  failedAttemptsInARow: failedAttemptsInARow,
  applicationAskedForTheRequest: false,
  randomFraction: randomFraction,
);

Duration _waitAfterAFailedRequest(RetryOfAFailedRequest retry) =>
    switch (retry) {
      RejectionReportedInFull(:final wait) => wait,
      RejectionLoggedAsAWarning(:final wait) => wait,
      AnotherFailure(:final wait) => wait,
    };

Duration? _waitAfterAFailedPoll(RetryOfAFailedPoll retry) => switch (retry) {
  RejectionReportedInFull(:final wait) => wait,
  RejectionLoggedAsAWarning(:final wait) => wait,
  AnotherPollFailure() => null,
};

void main() {
  group('isRejectionStatus', () {
    test('a 400 is a rejection', () {
      expect(isRejectionStatus(400), isTrue);
    });

    test('a 401 is a rejection', () {
      expect(isRejectionStatus(401), isTrue);
    });

    test('a 404 is a rejection', () {
      expect(isRejectionStatus(404), isTrue);
    });

    test('a 499 is a rejection', () {
      expect(isRejectionStatus(499), isTrue);
    });

    test('a 429 is not a rejection', () {
      expect(isRejectionStatus(429), isFalse);
    });

    test('a 500 is not a rejection', () {
      expect(isRejectionStatus(500), isFalse);
    });

    test('a 200 is not a rejection', () {
      expect(isRejectionStatus(200), isFalse);
    });

    test('an attempt without a status is not a rejection', () {
      expect(isRejectionStatus(null), isFalse);
    });
  });

  group('the wait after a rejected request', () {
    test('is at least 30 seconds after the first rejection', () {
      expect(
        _waitAfterAFailedRequest(
          _rejection(0, randomFractionOfTheShortestWait),
        ),
        const Duration(milliseconds: 30000),
      );
    });

    test('is under 1 minute after the first rejection', () {
      expect(
        _waitAfterAFailedRequest(_rejection(0, randomFractionOfTheLongestWait)),
        const Duration(milliseconds: 59999),
      );
    });

    test('is at least 1 minute after the second rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(
          _rejection(1, randomFractionOfTheShortestWait),
        ),
        const Duration(milliseconds: 60000),
      );
    });

    test('is under 2 minutes after the second rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(_rejection(1, randomFractionOfTheLongestWait)),
        const Duration(milliseconds: 119999),
      );
    });

    test('is at least 2 minutes after the third rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(
          _rejection(2, randomFractionOfTheShortestWait),
        ),
        const Duration(milliseconds: 120000),
      );
    });

    test('is under 4 minutes after the third rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(_rejection(2, randomFractionOfTheLongestWait)),
        const Duration(milliseconds: 239999),
      );
    });

    test('is at least 4 minutes after the fourth rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(
          _rejection(3, randomFractionOfTheShortestWait),
        ),
        const Duration(milliseconds: 240000),
      );
    });

    test('is under 8 minutes after the fourth rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(_rejection(3, randomFractionOfTheLongestWait)),
        const Duration(milliseconds: 479999),
      );
    });

    test('is at least 8 minutes after the fifth rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(
          _rejection(4, randomFractionOfTheShortestWait),
        ),
        const Duration(milliseconds: 480000),
      );
    });

    test('is under 16 minutes after the fifth rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(_rejection(4, randomFractionOfTheLongestWait)),
        const Duration(milliseconds: 959999),
      );
    });

    test('is at least 16 minutes after the sixth rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(
          _rejection(5, randomFractionOfTheShortestWait),
        ),
        const Duration(milliseconds: 960000),
      );
    });

    test('is under 32 minutes after the sixth rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(_rejection(5, randomFractionOfTheLongestWait)),
        const Duration(milliseconds: 1919999),
      );
    });

    test('is at least 30 minutes after the seventh rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(
          _rejection(6, randomFractionOfTheShortestWait),
        ),
        const Duration(milliseconds: 1800000),
      );
    });

    test('is under 60 minutes after the seventh rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(_rejection(6, randomFractionOfTheLongestWait)),
        const Duration(milliseconds: 3599999),
      );
    });

    test('is at least 30 minutes after the twentieth rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(
          _rejection(19, randomFractionOfTheShortestWait),
        ),
        const Duration(milliseconds: 1800000),
      );
    });

    test('is under 60 minutes after the twentieth rejection in a row', () {
      expect(
        _waitAfterAFailedRequest(
          _rejection(19, randomFractionOfTheLongestWait),
        ),
        const Duration(milliseconds: 3599999),
      );
    });

    test('adds one to the rejections in a row', () {
      expect(
        _rejection(3, randomFractionOfTheShortestWait).rejectionsInARow,
        4,
      );
    });
  });

  group('how a rejected request is reported', () {
    test('the first rejection in a row is reported in full', () {
      expect(
        _rejection(0, randomFractionOfTheShortestWait),
        isA<RejectionReportedInFull>(),
      );
    });

    test('a later rejection in a row is logged as a warning', () {
      expect(
        _rejection(1, randomFractionOfTheShortestWait),
        isA<RejectionLoggedAsAWarning>(),
      );
    });

    test('a later rejection of a request the application asked for is '
        'reported in full', () {
      final retry = retryOfAFailedRequest(
        requestRejected: true,
        rejectionsInARowBefore: 2,
        failedAttemptsInARow: 1,
        applicationAskedForTheRequest: true,
        randomFraction: randomFractionOfTheShortestWait,
      );

      expect(retry, isA<RejectionReportedInFull>());
      expect(retry.rejectionsInARow, 3);
      expect(
        _waitAfterAFailedRequest(retry),
        const Duration(milliseconds: 120000),
      );
    });
  });

  group('the wait after another failure', () {
    test('is at least 1 second after the first failed attempt', () {
      expect(
        _waitAfterAFailedRequest(
          _anotherFailure(1, randomFractionOfTheShortestWait),
        ),
        const Duration(milliseconds: 1000),
      );
    });

    test('is under 2 seconds after the first failed attempt', () {
      expect(
        _waitAfterAFailedRequest(
          _anotherFailure(1, randomFractionOfTheLongestWait),
        ),
        const Duration(milliseconds: 1999),
      );
    });

    test('is at least 4 seconds after the third failed attempt in a row', () {
      expect(
        _waitAfterAFailedRequest(
          _anotherFailure(3, randomFractionOfTheShortestWait),
        ),
        const Duration(milliseconds: 4000),
      );
    });

    test('is under 8 seconds after the third failed attempt in a row', () {
      expect(
        _waitAfterAFailedRequest(
          _anotherFailure(3, randomFractionOfTheLongestWait),
        ),
        const Duration(milliseconds: 7999),
      );
    });

    test('is at least 256 seconds after the ninth failed attempt in a row', () {
      expect(
        _waitAfterAFailedRequest(
          _anotherFailure(9, randomFractionOfTheShortestWait),
        ),
        const Duration(milliseconds: 256000),
      );
    });

    test('is under 512 seconds after the ninth failed attempt in a row', () {
      expect(
        _waitAfterAFailedRequest(
          _anotherFailure(9, randomFractionOfTheLongestWait),
        ),
        const Duration(milliseconds: 511999),
      );
    });

    test(
      'is at least 256 seconds after the thirtieth failed attempt in a row',
      () {
        expect(
          _waitAfterAFailedRequest(
            _anotherFailure(30, randomFractionOfTheShortestWait),
          ),
          const Duration(milliseconds: 256000),
        );
      },
    );

    test(
      'is under 512 seconds after the thirtieth failed attempt in a row',
      () {
        expect(
          _waitAfterAFailedRequest(
            _anotherFailure(30, randomFractionOfTheLongestWait),
          ),
          const Duration(milliseconds: 511999),
        );
      },
    );

    test('is not a rejection', () {
      expect(
        _anotherFailure(1, randomFractionOfTheShortestWait),
        isA<AnotherFailure>(),
      );
    });

    test('leaves the count of rejections in a row as it was', () {
      final retry = retryOfAFailedRequest(
        requestRejected: false,
        rejectionsInARowBefore: 3,
        failedAttemptsInARow: 4,
        applicationAskedForTheRequest: false,
        randomFraction: randomFractionOfTheShortestWait,
      );

      expect(retry.rejectionsInARow, 3);
    });
  });

  group('the wait after a failed poll', () {
    test('the second rejected poll in a row waits out the rejection wait when '
        'it is longer than the polling interval', () {
      final retry = retryOfAFailedPoll(
        pollRejected: true,
        rejectionsInARowBefore: 1,
        applicationAskedForThePoll: false,
        randomFraction: randomFractionOfTheShortestWait,
        pollingInterval: const Duration(seconds: 30),
      );

      expect(_waitAfterAFailedPoll(retry), const Duration(milliseconds: 60000));
    });

    test('a rejected poll waits out the polling interval when it is longer '
        'than the rejection wait', () {
      final retry = retryOfAFailedPoll(
        pollRejected: true,
        rejectionsInARowBefore: 0,
        applicationAskedForThePoll: false,
        randomFraction: randomFractionOfTheLongestWait,
        pollingInterval: const Duration(seconds: 300),
      );

      expect(
        _waitAfterAFailedPoll(retry),
        const Duration(milliseconds: 300000),
      );
    });

    test('the seventh rejected poll in a row waits up to 60 minutes', () {
      final retry = retryOfAFailedPoll(
        pollRejected: true,
        rejectionsInARowBefore: 6,
        applicationAskedForThePoll: false,
        randomFraction: randomFractionOfTheLongestWait,
        pollingInterval: const Duration(seconds: 300),
      );

      expect(
        _waitAfterAFailedPoll(retry),
        const Duration(milliseconds: 3599999),
      );
    });

    test('a rejected poll adds one to the rejections in a row', () {
      final retry = retryOfAFailedPoll(
        pollRejected: true,
        rejectionsInARowBefore: 2,
        applicationAskedForThePoll: false,
        randomFraction: randomFractionOfTheShortestWait,
        pollingInterval: const Duration(seconds: 30),
      );

      expect(retry.rejectionsInARow, 3);
    });

    test('the first rejected poll in a row is reported in full', () {
      final retry = retryOfAFailedPoll(
        pollRejected: true,
        rejectionsInARowBefore: 0,
        applicationAskedForThePoll: false,
        randomFraction: randomFractionOfTheShortestWait,
        pollingInterval: const Duration(seconds: 30),
      );

      expect(retry, isA<RejectionReportedInFull>());
    });

    test('a later rejected poll in a row is logged as a warning', () {
      final retry = retryOfAFailedPoll(
        pollRejected: true,
        rejectionsInARowBefore: 1,
        applicationAskedForThePoll: false,
        randomFraction: randomFractionOfTheShortestWait,
        pollingInterval: const Duration(seconds: 30),
      );

      expect(retry, isA<RejectionLoggedAsAWarning>());
    });

    test(
      'a later rejected poll the application asked for is reported in full',
      () {
        final retry = retryOfAFailedPoll(
          pollRejected: true,
          rejectionsInARowBefore: 1,
          applicationAskedForThePoll: true,
          randomFraction: randomFractionOfTheShortestWait,
          pollingInterval: const Duration(seconds: 30),
        );

        expect(retry, isA<RejectionReportedInFull>());
      },
    );

    test('a poll that failed without being rejected is another failure', () {
      final retry = retryOfAFailedPoll(
        pollRejected: false,
        rejectionsInARowBefore: 0,
        applicationAskedForThePoll: false,
        randomFraction: randomFractionOfTheShortestWait,
        pollingInterval: const Duration(seconds: 30),
      );

      expect(retry, isA<AnotherPollFailure>());
    });

    test('a poll that failed without being rejected leaves the rejections in '
        'a row as they were', () {
      final retry = retryOfAFailedPoll(
        pollRejected: false,
        rejectionsInARowBefore: 3,
        applicationAskedForThePoll: false,
        randomFraction: randomFractionOfTheShortestWait,
        pollingInterval: const Duration(seconds: 30),
      );

      expect(retry.rejectionsInARow, 3);
    });
  });

  group('the telemetry pause after a rejected report', () {
    test('is at least 30 seconds after the first rejected report', () {
      final pause = telemetryPauseAfterARejectedReport(
        rejectedReportsInARowBefore: 0,
        randomFraction: randomFractionOfTheShortestWait,
      );

      expect(pause.duration, const Duration(milliseconds: 30000));
    });

    test('is under 1 minute after the first rejected report', () {
      final pause = telemetryPauseAfterARejectedReport(
        rejectedReportsInARowBefore: 0,
        randomFraction: randomFractionOfTheLongestWait,
      );

      expect(pause.duration, const Duration(milliseconds: 59999));
    });

    test('is at least 2 minutes after the third rejected report in a row', () {
      final pause = telemetryPauseAfterARejectedReport(
        rejectedReportsInARowBefore: 2,
        randomFraction: randomFractionOfTheShortestWait,
      );

      expect(pause.duration, const Duration(milliseconds: 120000));
    });

    test(
      'is under 60 minutes after the twentieth rejected report in a row',
      () {
        final pause = telemetryPauseAfterARejectedReport(
          rejectedReportsInARowBefore: 19,
          randomFraction: randomFractionOfTheLongestWait,
        );

        expect(pause.duration, const Duration(milliseconds: 3599999));
      },
    );

    test('adds one to the rejected reports in a row', () {
      final pause = telemetryPauseAfterARejectedReport(
        rejectedReportsInARowBefore: 2,
        randomFraction: randomFractionOfTheShortestWait,
      );

      expect(pause.rejectedReportsInARow, 3);
    });
  });

  group('waitInWords', () {
    test('names a wait under a minute in whole seconds', () {
      expect(waitInWords(const Duration(milliseconds: 43200)), '43 seconds');
    });

    test('names a wait of one second in the singular', () {
      expect(waitInWords(const Duration(milliseconds: 1000)), '1 second');
    });

    test('names a wait that rounds up to sixty seconds as a minute', () {
      expect(waitInWords(const Duration(milliseconds: 59999)), '1 minute');
    });

    test('names a wait of a minute in the singular', () {
      expect(waitInWords(const Duration(milliseconds: 60000)), '1 minute');
    });

    test('names a longer wait in whole minutes', () {
      expect(waitInWords(const Duration(milliseconds: 2700000)), '45 minutes');
    });
  });
}
