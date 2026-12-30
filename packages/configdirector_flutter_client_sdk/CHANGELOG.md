# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.11.0] - 2026-12-30

### Changed

- `EvaluationReason` gains `prerequisiteNotMet`: a config's not-met value was returned because the
  context does not meet the config's prerequisites. Only server SDKs report it, and this SDK reports
  `foundMatch` for every value ConfigDirector evaluated for it, but a `switch` that lists every
  `EvaluationReason` needs a case for it. `configdirector_openfeature_flutter_provider` up to
  0.1.0-beta.10 has such a `switch` and does not compile against this version, so upgrade the
  provider along with the SDK.

## [1.10.0] - 2026-12-15

### Changed

- The SDK now computes the ids it reports to ConfigDirector for in-code default values, and the
  digest of the client SDK key it keeps with the values on the device, with SHA-384 instead of
  SHA-256. The key the values are kept under in `shared_preferences` changes with the digest. The
  entry kept under the former key is neither read nor removed, so an app that starts without a
  network on its first start after the upgrade serves in-code default values until it connects
  once; an entry kept by a `CachingProvider` of your own carries the former digest and is removed
  as unreadable, with the same effect. ConfigDirector resolves ids reported under either algorithm,
  so nothing changes in what you call or in the values served.
- `ConfigEvaluation.valueId` of a value served in offline mode or by the test client is now derived
  from the value's SHA-384 digest instead of its SHA-256 digest, so it differs from the id an
  earlier version gave the same value. The OpenFeature provider reports this id as the variant of a
  value served without a variation, so that variant changes too. A test that compares either with a
  fixed string needs the new id.
- A telemetry report is now bounded at 10,485,760 bytes, the most ConfigDirector accepts, the same
  way the other ConfigDirector SDKs bound their reports: a report fills up with the tracked events
  first, then the evaluations, and the evaluations that do not fit are dropped at that flush and
  counted in the report's dropped counts, with one warning per report naming how many were left out.
  A report of this SDK holds at most 1,000 tracked events and 1,000 evaluations, so in practice it
  stays under the limit and is sent as before; the bound is a safeguard.
- A streaming connection or a poll that ConfigDirector rejects, meaning it answers with a 4xx status
  other than 429 such as a 401 for a client SDK key it does not accept or a 404, no longer ends the
  connection for the life of the client. The client now keeps retrying on a rejection schedule
  whose steps are 1, 2, 4, 8, 16 and 32 minutes, then 60 minutes every time, counted by the
  rejections in a row, and it starts over at the first step once a connection or a poll succeeds.
  In polling mode the next poll after a rejected one waits the longer of the polling interval and
  the rejection wait, and polling returns to its interval once a poll is accepted. When a retry is
  accepted the client becomes ready and `onClientReady` emits, so an app recovers without a restart
  once the cause is repaired.
- The first rejection in a row is reported as before: `initialize` returns at once with the client
  not ready, `isInitializing` turns `false`, and an error is logged. The error is now logged as
  '[ConfigDirectorClient] The connection was rejected.' with a `ConfigDirectorConnectionException`
  that carries the status and names the next wait, for example 'Connection failed with status: 401.
  The client will try again in 45 seconds.', where the streaming and polling connections each
  logged that the error was unrecoverable. In polling mode the message still carries
  ConfigDirector's answer in parentheses. Each later rejection in a row logs one warning naming the
  next wait; a rejection that follows a successful connection is reported in full again. Calling
  `initialize` again, updating the context or resuming the network, as when the app returns to the
  foreground, tries at once, and a rejection of that attempt is reported in full and counts as the
  next rejection in a row. The timeout warning no longer says the client retries only as long as no
  fatal errors are detected.
- A rejected `initialize` or `updateContext` now takes its context on when the rejection is
  reported, as a call that timed out already takes it on: `context` returns the new context,
  `onContextUpdated` emits, and the retries and a later `resumeNetwork` carry it. Before, the client
  kept the previous context.
- Every wait before a new streaming connection attempt, after a rejection or after any other
  failure, is now a random length between half its step and the whole step, so clients that lost
  their connection together do not all come back together: the first reconnect after a network
  failure comes after 1 to 2 seconds where it came after exactly 2.
- A telemetry report that ConfigDirector rejects, meaning it answers with a 4xx status other than
  413 and 429, no longer ends telemetry for the life of the client. The client now pauses telemetry
  for the wait of the same schedule, counted by the rejected reports in a row: it discards the
  telemetry it holds, collects and sends nothing during the pause, then collects again and reports
  at its next flush. The count starts over once a report is accepted. Evaluations and tracked events
  during a pause are not reported and are not counted as dropped. Each rejected report logs one
  warning naming the pause, for example 'A telemetry report was rejected with status 401. Telemetry
  is paused for 45 seconds.' A report rejected while the client is being disposed logs the warning
  without a pause.

## [1.9.0] - 2026-11-25

### Changed

- `initialize` and `updateContext` now ignore a context over the context size limits before sending
  it: an `id` or a `name` longer than 256 characters, or `traits` over 64 KB once written as JSON
  (65,536 bytes in UTF-8). It is ignored as a context with an invalid context kind is: the call
  completes and connects as if no context had been supplied, so configs are evaluated for no
  context, `context` reads `null`, and `onContextUpdated` reports `null`. The SDK logs one error
  that names the limit, and ConfigDirector receives a count of these calls by limit, never the
  context's id, name or traits. ConfigDirector already ignores such a context when it arrives, so
  the values served do not change; the client now stops sending it. The test client records such a
  call as an empty context in `contextUpdates`.

## [1.8.1] - 2026-11-23

### Fixed

- In polling mode, a response to `initialize`, `updateContext` or `resumeNetwork` that arrives after
  the app updated the context or paused the network is now ignored, and so is a poll that was under
  way at that moment. Before, after `updateContext`, for example when a user signed in during a slow
  start, the late response replaced the new context's values while `context` already returned the
  new context. The client kept those values, on the device too, until a config changed. After a
  pause, by `pauseNetwork` or by the app going to the background, the client became ready and
  emitted `onClientReady` and `onConfigsUpdated` while paused. Now it stays paused and not ready:
  the call that was waiting for that response returns once its timeout runs out, with the usual
  timeout warning. The next `resumeNetwork`, such as the app coming back to the foreground,
  reconnects with the context that call was given.
- An `initialize`, `updateContext` or `resumeNetwork` that a later call replaced now returns once the
  client is ready. Before, when the later call came before the earlier call's values arrived, for
  example when a user signed in during a slow start, `initialize` returned while the new context's
  values were still on their way, so `isReady` was still false right after it. When the earlier
  call was already waiting for its values, it waited until its timeout ran out, even though the
  later call had already made the client ready. Now each call returns as soon as the client is
  ready, the client is disposed, or its own timeout runs out. In streaming mode, a call replaced
  before its connection opened still returns at its timeout. A replaced call that times out now
  logs the timeout warning too.

## [1.8.0] - 2026-11-06

### Added

- `evaluate` and the `onConfigEvaluated` event now carry `variation`: the `id` and `name` of the
  variation that was served. It is `null` when the config has no variations or the in-code default
  value is returned, and an unnamed variation has a `null` `name`. The new `Variation` class is
  exported.
- `track(eventName, [options])` on the client reports to ConfigDirector that something happened for
  the current context, such as a completed checkout, so ConfigDirector can show it on the live feed
  and count it for each variation of a running experiment. `options` is a `TrackOptions` with a
  `value`, an `int` or a `double` such as an amount of money, a count or a duration, and `details`, a
  map whose values are strings, numbers, booleans, or nested maps and lists. The new `TrackOptions`,
  `TrackedEventDetails` and `TrackedEventDetailValue` types are exported.
- An event counts for an experiment only when the client's context has an `id`, the one the
  experiment's config was evaluated for. Before the client has a context, or for a context without
  an `id`, the event is still reported. The `id` of a context marked `anonymous` is not sent.
- Tracked events are sent with the next telemetry batch, at most 1,000 per batch; events beyond that
  are not reported. An event whose name does not have 1 to 150 characters is not reported. Details
  with more than 20 top-level keys, larger than 1 KB as JSON, or holding a value with no JSON form,
  and a `value` that is not a finite number, are left out and the event is still reported. Each of
  these logs one warning per telemetry batch. A `DateTime` inside details is sent as ISO 8601 text
  and a number that is not finite as `null`. `track` never throws, and does nothing in offline mode.
- The test client from `testing.dart` records the events the code under test tracked in
  `testClient.trackedEvents`, in call order, as `TrackedEvent(name, context, value, details)`. An
  event whose name the SDK would not report is not recorded, and a value or details the SDK would
  leave out are missing from the record. The limit of 1,000 events per telemetry batch does not apply
  to the record. The list stays the same for the life of the test client and `replaceValues` leaves
  it alone, so a shared test client clears it with `trackedEvents.clear()`. The new `TrackedEvent`
  class is exported from `testing.dart`.

### Changed

- The evaluation counts the SDK sends to ConfigDirector now say which variation was served, and
  which percentage rollout and share served it, so ConfigDirector can count the contexts each
  variation of an experiment reached. This holds for values kept on the device as well; values kept
  by an earlier version carry none of this until live values arrive.
- `EvaluationReason` gains `rolloutSkippedNoIdentifier`. Only server SDKs report it and this SDK
  never returns it, but a `switch` that lists every `EvaluationReason` needs a case for it.
  `configdirector_openfeature_flutter_provider` up to 0.1.0-beta.7 has such a `switch` and does not
  compile against this version, so upgrade the provider along with the SDK.
- `ConfigDirectorClient` has a new method, `track`, so a class of your own that implements it, such
  as a fake in your tests, needs it too.

### Fixed

- A telemetry report larger than ConfigDirector accepts is now discarded with a warning, and the next
  report is still sent. Before, the SDK stopped sending telemetry until the app restarted.

## [1.7.2] - 2026-11-01

### Fixed

- The values the client keeps on the device, in `shared_preferences` or a `CachingProvider` of your
  own, no longer include the client SDK key, only its SHA-256 digest. Values kept by an earlier
  version are removed without a warning on the first start after the upgrade, so that start serves
  in-code default values until live values arrive.
- In polling mode, `updateContext` and `resumeNetwork` now always get the values for their context.
  Before, when no config had changed since the client last got values, `updateContext` kept
  serving the previous context's values under the new context until a config changed, and returned
  at its timeout with a timeout warning. After `resumeNetwork`, or the app coming back to the
  foreground, the client stayed not ready, with a timeout warning, until a config changed. Each
  `initialize`, `updateContext` and `resumeNetwork` now downloads the full set of configs, so
  `onConfigsUpdated` lists every config after each of them.

## [1.7.1] - 2026-10-25

### Changed

- The client now sends its instance ID with telemetry, the same ID it connects with, so
  ConfigDirector can tell which app install, or on the web which browser, the telemetry came from.

## [1.7.0] - 2026-10-23

### Added

- The client keeps the last values it received from ConfigDirector on the device, through
  `shared_preferences`, and serves them on the next launch of the same context until live values
  arrive, so an app opened without a network shows the values ConfigDirector last sent instead of
  the in-code default values. Every evaluation served this way carries the new evaluation reason
  `EvaluationReason.cached`, with `isDefaultValue` false; a `switch` that lists every
  `EvaluationReason` needs a case for it. The client is not ready while it serves them: `isReady`
  stays false, `isInitializing` stays true, `initialize` still waits for live values or its
  timeout, and `onClientReady` emits when live values arrive; the new `onCachedValuesLoaded`
  stream emits a `CachedValuesLoadedEvent` when the kept values are loaded, followed by
  `onConfigsUpdated` with their keys. A class that implements `ConfigDirectorClient` needs the new
  getter. The new `ConfigDirectorClientOptions.caching`, a `CachingOptions`, turns this off with
  `enabled: false` or replaces the store with a `CachingProvider` of your own (`read`, `write`,
  `remove` and `sizeLimit` in bytes), both exported; the default store keeps the entry under a key
  derived from the client SDK key with a size limit of 256 KB, above which nothing is kept.
  Nothing is kept in `ConnectionMode.offline`, and the test client keeps nothing.
- `ConnectionMode.offline` runs the client without connecting to ConfigDirector, for example in a
  suite of UI tests that pins every flag to a known value. `ConnectionOptions.values` takes the
  values to serve, one per config key, typed the way the test client types them: a `bool`, an
  `int`, a `double`, a `String`, or a `Map` with `String` keys or a `List` for a JSON config. The
  result of `jsonDecode` can be passed as it is. Every context receives the same value, and the
  values are read when the client is created. Without `values`, every config serves its in-code
  default value with the `configStateMissing` reason. An offline client opens no connection,
  sends no telemetry, does not follow the app lifecycle, and reads neither the app name and
  version nor a stored instance ID from the platform, so the app is invisible to the
  ConfigDirector dashboard. `initialize` completes once the values are loaded, with the client
  ready and `onClientReady` emitted once, and served values keep the `foundMatch` reason.
  `updateContext` takes the new context at once and changes no value, `pauseNetwork` and
  `resumeNetwork` do nothing, and `timeout`, `pollingInterval`, `baseUrl` and
  `pauseWhileBackgrounded` have no effect. A `switch` that lists every `ConnectionMode` needs a
  case for `offline`.
- `ConfigDirectorInitializationException`, thrown by `initialize` when the offline values cannot be
  loaded: a `null` value, a non-finite number, on the web an integer beyond 2^53 − 1 in either
  direction, a value of another type, a blank key, or `values` given in `streaming` or `polling`
  mode. The client is then not ready. In every other case
  `initialize` still throws nothing.

### Changed

- `ConfigDirectorClient` no longer requires `clientSdkKey`: it can be left out, or be empty, in
  offline mode. In `streaming` and `polling` mode a missing or blank key still throws a
  `ConfigDirectorValidationException` when the client is created, so leaving it out there is now
  caught at that point instead of by the compiler. `createWrapperClient` in `wrapper.dart` takes
  the key the same way.
- The test client refuses a `null` value with a message that no longer suggests `removeValue`. The
  exception is still a `ConfigDirectorValidationException`.
- The instance ID the SDK stores with `shared_preferences` now lasts for the life of the install,
  or on the web until the site's data is cleared, instead of being replaced six hours after it was
  created, so a person using the app without a context ID counts as one monthly active user a
  month. An instance ID stored by an earlier version is kept.

## [1.6.0] - 2026-10-14

### Added

- A context can now carry a context kind, such as `device` or `organization`, passed as
  `ConfigDirectorContext(id: '42', kind: 'device')` and read back as `ConfigDirectorContext.kind`.
  Leaving it out means `user`, as before, and `kind` then reads `null`. A context kind has 1 to 64
  characters, using only lowercase ASCII letters, digits, `-` and `_`, and is sent exactly as
  given. `==`, `hashCode` and `toString` include it, so a context without a context kind and one
  with context kind `user` are not equal, though both are evaluated as `user`. Existing call sites
  compile unchanged.
- `initialize` and `updateContext` ignore a context whose context kind is invalid. They log an
  error each time, stop using the previous context, and evaluate configs as if no context was
  given, so `context`, `ContextUpdatedEvent.context` and `ConfigEvaluation.context` are `null`
  afterwards and `resumeNetwork` reconnects without a context. Creating the context never throws
  because of its context kind. Telemetry counts each ignored context with its context kind, never
  its id, name or traits.
- The test client (`testing.dart`) records an empty context in `contextUpdates` for an
  `initialize` or `updateContext` whose context has an invalid context kind, since the client
  connects without it.

### Changed

- The client now keeps its instance ID in the app's own `shared_preferences` and reuses it for six
  hours from when it was generated, so an app reopened within six hours continues the same client
  session instead of starting a new one. Before, every app start counted as a new client session.
  The ID is stored per app install, needs no permission, and is gone with an uninstall or a clear
  of the app's data. The first connection waits for the stored ID, for at most one second; when
  the ID could not be read within that time, or could not be read or stored at all, the client
  tells the server that the ID is ephemeral and that app start counts as a new client session, as
  before. The SDK now depends on the `shared_preferences` package.

## [1.5.0] - 2026-10-01

### Added

- `package:configdirector_flutter_client_sdk/testing.dart`, with `createTestClient` and `TestClient`:
  the SDK's real client connected to an in-memory server the test controls. `setValue`,
  `removeValue`, and `replaceValues` change the served values and reach `watch` streams,
  `onConfigsUpdated`, and reads; `holdInitialization`, `completeInitialization`,
  `failInitialization`, and their `ContextUpdate` counterparts control readiness; `contextUpdates`
  records the context of every `initialize` and `updateContext`. No network connection is opened, no
  telemetry is sent, and no platform channel is used.

### Changed

- `isInitializing` now means the client is trying to get its very first config state. It becomes
  `true` when `initialize` is called on a client that has never received config state, stays
  `true` through timeouts and retries, and becomes `false` when the first config state arrives,
  when an unrecoverable connection error stops the retries, or on `dispose`. Before, it turned
  `false` as soon as `initialize` returned, including after a timeout while the client kept
  retrying, and a later `initialize` on a client that already had config state set it again.

### Fixed

- `initialize` returns as soon as the server rejects the connection with an unrecoverable status
  (for example an invalid SDK key) instead of waiting out the connection timeout, no longer logs
  that the client will keep retrying, and no longer applies the context or emits
  `ContextUpdatedEvent` for a connection that was never established. The client stays not ready
  and every read serves the in-code default value, as before.

## [1.4.0] - 2026-09-29

### Added

- `ConfigsUpdatedEvent.removedKeys`: the keys a full update no longer carried, so a listener can
  tell a config that was removed from one that was updated. `keys` still lists only the keys the
  update carried. It is an optional named constructor parameter defaulting to an empty list, so
  existing `ConfigsUpdatedEvent(keys)` calls compile.

### Changed

- `ConnectionOptions.pollingInterval` defaults to 60 seconds and has a minimum of 30 seconds. In
  polling mode, a value below the minimum (including zero or a negative duration) is raised to
  30 seconds and a single warning is logged when the client is created, instead of the client
  throwing a `ConfigDirectorValidationException`. The options object keeps the configured value.

## [1.3.1] - 2026-09-26

### Fixed

- The telemetry report now includes the app name and version, so that evaluations can be shown in
  the activity graphs per app.

## [1.3.0] - 2026-09-25

### Changed

- A boolean, integer, or float config requested as a `String` now evaluates to the default value
  with the `typeMismatch` reason, instead of the value's text with `foundMatch`. Reading a JSON
  config as a `String` still returns its raw document.

## [1.2.0] - 2026-09-22

### Added

- `evaluate`, returning the `ConfigEvaluation` that `getValue` would have emitted: the value,
  whether it is the default, the reason, and the value id. Use it where the reason matters at the
  point of the read; `getValue` is enough everywhere else.
- `SdkIdentity` and `createWrapperClient`, through which a wrapper maintained by ConfigDirector
  reports its own name and version to the server in place of the SDK's. The set of identities is
  closed: there is a factory per wrapper, and no way to build one from an arbitrary name. Both live
  in the separate `wrapper.dart` library, since an application has no use for them. This is
  groundwork for the OpenFeature provider.

## [1.1.0] - 2026-09-17

### Fixed

- HTTP 429 response codes from the SDK server are no longer treated as a fatal error. These need to be handled as transient errors so the client continues to retry and reconnects once the rate limit is cleared.

## [1.0.0] - 2026-09-04

### Changed

- **Breaking:** `ConfigDirectorConnectionError` and `ConfigDirectorValidationError` are renamed to
  `ConfigDirectorConnectionException` and `ConfigDirectorValidationException`. Both implement
  `Exception`, and Dart reserves the `Error` suffix for programming errors that are not meant to
  be caught.

### Removed

- **Breaking:** `ConnectionMode.oneTime`. The client connects by streaming or polling only. To
  fetch config state once per context, poll with a long `pollingInterval` and call
  `updateContext` when it should be re-fetched.

### Fixed

- A streaming update whose fields have unexpected types is logged and skipped instead of
  surfacing as an uncaught `TypeError`. The same response from the polling endpoint is reported
  as a `ConfigDirectorConnectionError`.
- A server-sent `retry:` field too large for an integer is ignored instead of throwing.
- When `updateContext` is called again before the previous update has connected, the newer
  context wins: `context`, `onContextUpdated`, and telemetry attribution no longer end up on the
  older one. Resuming the network after a pause that interrupted `initialize` reconnects with the
  context that was passed to `initialize`.
- In polling mode, a context update issued while the previous fetch was still in flight no
  longer leaves a second poll running with the old context, and pausing the network during the
  initial fetch no longer starts polling once that fetch completes.
- Flushing telemetry twice in quick succession, which happens every time the app is
  backgrounded, no longer leaves an extra flush timer running for the life of the client.
- Pausing the network while the streaming connection was still being established no longer
  leaves that connection open in the background once the server answers.
- The time spent reading the app name and version from the platform no longer counts against
  the initialization timeout, so a slow platform channel on cold start no longer makes
  `initialize` give up on the first config set early.
- `isInitializing` returns to `false` once `initialize` completes, including when the connection
  failed or timed out. It used to stay `true` forever in those cases.
- A `watch` stream of a JSON config no longer re-emits the same document on every update; only
  a document whose content changed is emitted.
- In polling mode, a transient failure on the first fetch (a timeout, a server error, a malformed
  response) no longer leaves `context` and telemetry on the previous context while polling
  continues with the new one. The failure is logged and the next poll retries. An unrecoverable
  failure, such as an invalid SDK key, is logged as well rather than thrown.
- In streaming mode, an unrecoverable failure to connect, such as an invalid SDK key, is logged
  rather than thrown from the transport, so no transport can throw into the application.
- `ConfigDirectorContext` equality compares nested traits by value rather than by identity.
- The client rejects a `timeout` that is not positive, and a `pollingInterval` that is not
  positive in polling mode, with a `ConfigDirectorValidationException` at construction. A zero
  polling interval used to turn polling into a one-time fetch silently.
- A `watch` stream now falls back to its default when a full config update no longer carries its
  config. It used to keep yielding the last value it had seen while `getValue` already returned
  the default.

## [0.10.0] - 2026-08-13

### Changed

- Telemetry reports carry the SDK name and version, which the ConfigDirector dashboard uses to
  break down evaluations by SDK.
- The example app is a single file, so it reads in full on pub.dev.

## [0.1.0] - 2026-08-02

### Added

- `ConfigDirectorClient`, evaluating `bool`, `int`, `double`, `String` and JSON configs against a
  `ConfigDirectorContext`, with typed defaults.
- Streaming and polling transports, selectable through `ConnectionOptions`.
- `watch` streams and client events (`ClientReadyEvent`, `ConfigsUpdatedEvent`,
  `ContextUpdatedEvent`, `ConfigEvaluatedEvent`) for reacting to config and context changes.
- Telemetry reporting of evaluated configs, off the main isolate on native platforms.
- Support for both native and web targets.
