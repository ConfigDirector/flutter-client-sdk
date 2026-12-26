# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- The provider knows the evaluation reason `prerequisiteNotMet`, which returns a config's not-met
  value because the context does not meet the config's prerequisites, and resolves it with the
  OpenFeature reason `DEFAULT`. Only server SDKs report that reason: in Flutter a not-met value still
  resolves with `TARGETING_MATCH`, as every value ConfigDirector evaluated does. The reason is in
  `configdirector_flutter_client_sdk`, in the version this release will require.

## [0.1.0-beta.10] - 2026-12-15

### Changed

- Requires version 1.10.0 of `configdirector_flutter_client_sdk`, which computes value ids with
  SHA-384, bounds telemetry reports and keeps retrying after a rejected request, as described below.
- The provider now computes the ids it reports to ConfigDirector for in-code default values, and the
  digest of the client SDK key it keeps with the values on the device, with SHA-384 instead of
  SHA-256. The key the values are kept under in `shared_preferences` changes with the digest. The
  entry kept under the former key is neither read nor removed, so an app that starts without a
  network on its first start after the upgrade serves in-code default values until it connects
  once; an entry kept by a `CachingProvider` of your own carries the former digest and is removed
  as unreadable, with the same effect. ConfigDirector resolves ids reported under either algorithm,
  so nothing changes in what you call or in the values served. The change is in
  `configdirector_flutter_client_sdk`, which this release will require.
- The variant the provider reports for a value served without a variation, in offline mode or by
  the test client, is that value's id, so it now differs from the variant an earlier version gave
  the same value. A test that compares it with a fixed string needs the new id. The change is in
  `configdirector_flutter_client_sdk`, which this release will require.
- A telemetry report is now bounded at 10,485,760 bytes, the most ConfigDirector accepts, the same
  way the other ConfigDirector SDKs bound their reports: a report fills up with the tracked events
  first, then the evaluations, and the evaluations that do not fit are dropped at that flush and
  counted in the report's dropped counts, with one warning per report naming how many were left out.
  A report holds at most 1,000 tracked events and 1,000 evaluations, so in practice it stays under
  the limit and is sent as before; the bound is a safeguard. The change is in
  `configdirector_flutter_client_sdk`, which this release will require.
- A streaming connection or a poll that ConfigDirector rejects, meaning it answers with a 4xx status
  other than 429 such as a 401 for a client SDK key it does not accept or a 404, no longer ends the
  connection for the life of the provider. The provider now keeps retrying on a rejection schedule
  whose steps are 1, 2, 4, 8, 16 and 32 minutes, then 60 minutes every time, counted by the
  rejections in a row, and it starts over at the first step once a connection or a poll succeeds.
  In polling mode the next poll after a rejected one waits the longer of the polling interval and
  the rejection wait, and polling returns to its interval once a poll is accepted. When a retry is
  accepted the provider emits `ready` and serves the configs' values, so an app recovers without a
  restart once the cause is repaired.
- The first rejection in a row is reported as before: `setProviderAndWait` throws an
  `OpenFeatureException` without waiting for the connection timeout, the provider reports the
  `error` status, or `stale` while it serves the values kept on the device, and an error is logged.
  The logged error now names the status and the next wait, for example 'Connection failed with
  status: 401. The client will try again in 45 seconds.', where it said the error was
  unrecoverable. Each later rejection in a row logs one warning naming the next wait.
- Every wait before a new streaming connection attempt, after a rejection or after any other
  failure, is now a random length between half its step and the whole step, so clients that lost
  their connection together do not all come back together: the first reconnect after a network
  failure comes after 1 to 2 seconds where it came after exactly 2.
- A telemetry report that ConfigDirector rejects, meaning it answers with a 4xx status other than
  413 and 429, no longer ends telemetry for the life of the provider. The provider now pauses
  telemetry for the wait of the same schedule, counted by the rejected reports in a row: it
  discards the telemetry it holds, collects and sends nothing during the pause, then collects again
  and reports at its next flush. The count starts over once a report is accepted. Evaluations and
  tracked events during a pause are not reported and are not counted as dropped. Each rejected
  report logs one warning naming the pause, for example 'A telemetry report was rejected with
  status 401. Telemetry is paused for 45 seconds.' A report rejected while the provider is shutting
  down logs the warning without a pause. These changes are in `configdirector_flutter_client_sdk`,
  which this release will require.

## [0.1.0-beta.9] - 2026-11-25

### Changed

- Requires version 1.9.0 of `configdirector_flutter_client_sdk`, which checks the context size
  limits described below.
- An evaluation context over the context size limits is now ignored before it is sent: a
  `targetingKey` (or `id`) or a `name` longer than 256 characters, or `traits` over 64 KB once
  written as JSON (65,536 bytes in UTF-8). Initialization and context changes still succeed, flags
  resolve to the values for no context, and the SDK logs an error that names the limit.
  ConfigDirector receives a count of these context changes by limit, never the context's identifier,
  name or traits. ConfigDirector already ignores such a context when it arrives, so the values served
  do not change; the provider now stops sending it.

## [0.1.0-beta.8] - 2026-11-06

### Added

- The provider now implements OpenFeature's tracking. `client.track(name, details: details)` reports
  to ConfigDirector that something happened, such as a completed checkout, so ConfigDirector can show
  it on the live feed and count it for each variation of a running experiment. Before, a `track` call
  did nothing. The details' `value` is sent as the event's value and their attributes as the event's
  details. The event goes with the context the underlying client currently has, not the one handed to
  the call, as flag resolutions do.
- An event counts for an experiment only when that context has a `targetingKey` or `id`, the one the
  experiment's flag was resolved for. Without one, the event is still reported. The identifier of a
  context marked `anonymous` is not sent.
- Tracked events are sent with the next telemetry batch, at most 1,000 per batch; events beyond that
  are not reported. An event whose name does not have 1 to 150 characters is not reported. Attributes
  with more than 20 top-level keys or larger than 1 KB as JSON, and a `value` that is not a finite
  number, are left out and the event is still reported. Each of these logs one warning per telemetry
  batch. A `DateTime` attribute is sent as ISO 8601 text and a number that is not finite as `null`.
  `track` never throws, and does nothing in offline mode.

### Changed

- Requires version 1.8.0 of `configdirector_flutter_client_sdk`, which adds the variation to
  evaluations and `track`. Provider 0.1.0-beta.7 does not compile against that version, so an app on
  it that picked up the new SDK needs this provider to build again.
- The `variant` in evaluation details is now the variation's name when the config has variations
  and the variation served has a name, such as `treatment`. Before, it was always the value id. It
  stays the value id for a config without variations and for an unnamed variation. If you send
  `variant` to an analytics tool, an experiment's evaluations now show up under the variation names.
- The evaluation counts the provider sends to ConfigDirector now say which variation was served, and
  which percentage rollout and share served it, so ConfigDirector can count the contexts each
  variation of an experiment reached. This holds for values kept on the device as well.

### Fixed

- A telemetry report larger than ConfigDirector accepts is now discarded with a warning, and the next
  report is still sent. Before, the provider stopped sending telemetry until the app restarted.

## [0.1.0-beta.7] - 2026-11-01

### Changed

- Requires version 1.7.2 of `configdirector_flutter_client_sdk`, which fixes two issues. The values
  kept on the device no longer include the client SDK key, only its SHA-256 digest; values kept by
  an earlier version are removed on the first start after the upgrade, so that start resolves flags
  to their in-code default values until live values arrive. In polling mode, a context change now
  always gets the values for the new context: before, when no config had changed since the last
  values arrived, flags kept resolving against the previous context's values and the provider
  reported an error at the connection timeout. The configuration-changed event that follows a
  context change in polling mode now lists every flag.

## [0.1.0-beta.6] - 2026-10-23

### Added

- `ConnectionMode.offline` runs the provider without connecting to ConfigDirector, for example in
  a suite of UI tests that pins every flag to a known value. `ConnectionOptions.values` takes the
  values to serve, one per config key, and every evaluation context receives the same value with
  the reason `TARGETING_MATCH`; a flag without a value there resolves to its default with the
  `flagNotFound` error code. Registration completes at once with the provider ready, nothing is
  sent to ConfigDirector, and nothing is kept on the device. When the values cannot be loaded, for
  example a `null` value, `setProviderAndWait` throws the `ConfigDirectorInitializationException`
  the Flutter SDK throws, which the provider now exports, and the provider is not registered. See
  version 1.7.0 of `configdirector_flutter_client_sdk` for the values accepted.
- The provider serves the values the underlying client kept on the device from its last payload on
  the next launch of the same context, until live values arrive, so an app opened without a network
  resolves flags to the values ConfigDirector last sent instead of the default values passed to the
  OpenFeature client. Such a flag resolves with the reason `CACHED` and the value id as its variant.
  The provider reports `stale` when the kept values are loaded; `setProviderAndWait` still throws
  an `OpenFeatureException` when the connection times out, and the provider then reports `error`
  followed by `stale` again while it serves the kept values, and `ready` once live values arrive. A
  context change that cannot connect reports `reconciling`, `error` and `stale`. The `caching`
  field of `ConfigDirectorClientOptions` turns this off or replaces the store; `CachingOptions` and
  `CachingProvider` are exported from the provider. Requires version 1.7.0 of
  `configdirector_flutter_client_sdk`, which adds the values kept on the device.

### Changed

- `ConfigDirectorProvider` no longer requires `clientSdkKey`: it can be left out, or be empty, in
  offline mode. In `streaming` and `polling` mode a missing or blank key still throws a
  `ConfigDirectorValidationException` when the provider is created, so leaving it out there is now
  caught at that point instead of by the compiler.

## [0.1.0-beta.5] - 2026-10-15

### Added

- A top-level `kind` attribute of the evaluation context, beside `targetingKey`, is sent as the
  ConfigDirector context kind. It is read the way `id` is, so any value is sent as its text: `42`
  as `"42"` and `true` as `"true"`. Leaving it out means `user`, as before, and a `kind` inside
  `traits` stays an ordinary trait. Initializing or changing the context with an invalid context
  kind still succeeds and reports ready or a context change, never an error: the SDK logs an
  error, ignores the whole context, and flags resolve as if no context was set. Requires version
  1.6.0 of `configdirector_flutter_client_sdk`, which adds context kinds.

## [0.1.0-beta.4] - 2026-10-01

### Changed

- Configuration-changed events list the keys of configs that a full update removed after the keys
  the update carried, so flags backed by a removed config re-evaluate to their default values.
  Requires version 1.4.0 of `configdirector_flutter_client_sdk`.
- `ConnectionOptions.pollingInterval` defaults to 60 seconds and has a minimum of 30 seconds. In
  polling mode, a value below the minimum is raised to 30 seconds with a warning from the
  underlying `configdirector_flutter_client_sdk` client, which no longer throws for a zero or
  negative interval.
- Requires version 1.5.0 of `configdirector_flutter_client_sdk`.

## [0.1.0-beta.3] - 2026-09-26

### Changed

- Bumped the dependency to the latest `configdirector_flutter_client_sdk` which includes telemetry fixes

## [0.1.0-beta.2] - 2026-09-25

### Changed

- Bumped the dependency to the latest `configdirector_flutter_client_sdk` which includes evaluation type mismatch fixes

## [0.1.0-beta.1] - 2026-09-22

### Added

- `ConfigDirectorProvider`, an OpenFeature provider for the static-context Dart client SDK
  (`openfeature_dart_client_sdk`) backed by the ConfigDirector Flutter client SDK. A resolution
  carries the served value's id as its variant and `TARGETING_MATCH`, `DEFAULT` or an error code
  as its reason. The provider reports itself to the server as
  `flutter-openfeature-client-provider` at its own version.
