import 'dart:math';

const List<int> _doublingRejectionStepsMinutes = [1, 2, 4, 8, 16, 32];
const int _longestRejectionStepMinutes = 60;
const int _largestReconnectStepExponent = 9;

typedef RandomFraction = double Function();

final Random _random = Random();

double randomFractionBelowOne() => _random.nextDouble();

typedef TelemetryPause = ({int rejectedReportsInARow, Duration duration});

sealed class RetryOfAFailedRequest {
  int get rejectionsInARow;
}

sealed class RetryOfAFailedPoll {
  int get rejectionsInARow;
}

sealed class _RetryOfARejectedRequest
    implements RetryOfAFailedRequest, RetryOfAFailedPoll {}

final class RejectionReportedInFull implements _RetryOfARejectedRequest {
  const RejectionReportedInFull({
    required this.rejectionsInARow,
    required this.wait,
  });

  @override
  final int rejectionsInARow;

  final Duration wait;
}

final class RejectionLoggedAsAWarning implements _RetryOfARejectedRequest {
  const RejectionLoggedAsAWarning({
    required this.rejectionsInARow,
    required this.wait,
  });

  @override
  final int rejectionsInARow;

  final Duration wait;
}

final class AnotherFailure implements RetryOfAFailedRequest {
  const AnotherFailure({required this.rejectionsInARow, required this.wait});

  @override
  final int rejectionsInARow;

  final Duration wait;
}

final class AnotherPollFailure implements RetryOfAFailedPoll {
  const AnotherPollFailure({required this.rejectionsInARow});

  @override
  final int rejectionsInARow;
}

bool isRejectionStatus(int? status) =>
    status != null && status >= 400 && status < 500 && status != 429;

RetryOfAFailedRequest retryOfAFailedRequest({
  required bool requestRejected,
  required int rejectionsInARowBefore,
  required int failedAttemptsInARow,
  required bool applicationAskedForTheRequest,
  required double randomFraction,
}) {
  if (!requestRejected) {
    return AnotherFailure(
      rejectionsInARow: rejectionsInARowBefore,
      wait: _waitSpreadOverStep(
        _reconnectStep(failedAttemptsInARow),
        randomFraction,
      ),
    );
  }

  return _retryOfARejectedRequest(
    rejectionsInARowBefore: rejectionsInARowBefore,
    applicationAskedForTheRequest: applicationAskedForTheRequest,
    randomFraction: randomFraction,
    shortestWait: Duration.zero,
  );
}

RetryOfAFailedPoll retryOfAFailedPoll({
  required bool pollRejected,
  required int rejectionsInARowBefore,
  required bool applicationAskedForThePoll,
  required double randomFraction,
  required Duration pollingInterval,
}) {
  if (!pollRejected) {
    return AnotherPollFailure(rejectionsInARow: rejectionsInARowBefore);
  }

  return _retryOfARejectedRequest(
    rejectionsInARowBefore: rejectionsInARowBefore,
    applicationAskedForTheRequest: applicationAskedForThePoll,
    randomFraction: randomFraction,
    shortestWait: pollingInterval,
  );
}

TelemetryPause telemetryPauseAfterARejectedReport({
  required int rejectedReportsInARowBefore,
  required double randomFraction,
}) {
  final rejectedReportsInARow = rejectedReportsInARowBefore + 1;
  return (
    rejectedReportsInARow: rejectedReportsInARow,
    duration: _waitSpreadOverStep(
      _rejectionStep(rejectedReportsInARow),
      randomFraction,
    ),
  );
}

String nextAttemptInWords(Duration wait) =>
    'The client will try again in ${waitInWords(wait)}.';

String waitInWords(Duration wait) {
  final wholeSeconds = (wait.inMilliseconds / Duration.millisecondsPerSecond)
      .round();
  if (wholeSeconds < Duration.secondsPerMinute) {
    return _countInWords(wholeSeconds, 'second');
  }
  return _countInWords(
    (wait.inMilliseconds / Duration.millisecondsPerMinute).round(),
    'minute',
  );
}

_RetryOfARejectedRequest _retryOfARejectedRequest({
  required int rejectionsInARowBefore,
  required bool applicationAskedForTheRequest,
  required double randomFraction,
  required Duration shortestWait,
}) {
  final rejectionsInARow = rejectionsInARowBefore + 1;
  final wait = _longerOf(
    shortestWait,
    _waitSpreadOverStep(_rejectionStep(rejectionsInARow), randomFraction),
  );
  final rejectionIsTheFirstInARow = rejectionsInARowBefore == 0;
  if (rejectionIsTheFirstInARow || applicationAskedForTheRequest) {
    return RejectionReportedInFull(
      rejectionsInARow: rejectionsInARow,
      wait: wait,
    );
  }
  return RejectionLoggedAsAWarning(
    rejectionsInARow: rejectionsInARow,
    wait: wait,
  );
}

Duration _rejectionStep(int rejectionsInARow) {
  final stepMinutes = rejectionsInARow <= _doublingRejectionStepsMinutes.length
      ? _doublingRejectionStepsMinutes[rejectionsInARow - 1]
      : _longestRejectionStepMinutes;
  return Duration(minutes: stepMinutes);
}

Duration _reconnectStep(int failedAttemptsInARow) => Duration(
  seconds: pow(
    2,
    min(failedAttemptsInARow, _largestReconnectStepExponent),
  ).toInt(),
);

Duration _waitSpreadOverStep(Duration step, double randomFraction) {
  final fixedHalf = step.inMilliseconds / 2;
  return Duration(
    milliseconds: (fixedHalf + randomFraction * fixedHalf).floor(),
  );
}

Duration _longerOf(Duration first, Duration second) =>
    first > second ? first : second;

String _countInWords(int count, String unit) =>
    count == 1 ? '$count $unit' : '$count ${unit}s';
