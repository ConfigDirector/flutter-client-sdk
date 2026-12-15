import '../errors.dart';
import '../types.dart';
import 'client_events.dart';
import 'client_options.dart';
import 'default_config_director_client.dart';

/// The ConfigDirector SDK client.
///
/// Applications should create a single instance and call [initialize] during
/// application startup.
///
/// ```dart
/// final client = ConfigDirectorClient(clientSdkKey: 'YOUR-SDK-KEY');
/// await client.initialize(const ConfigDirectorContext(id: 'user-123'));
/// final darkMode = client.getValue('dark-mode', false);
/// ```
///
/// After initialization, call [updateContext] to re-evaluate configs against a
/// new context, and [dispose] when the client is no longer needed.
abstract interface class ConfigDirectorClient {
  /// Creates a client for [clientSdkKey], the client SDK key from the
  /// ConfigDirector dashboard.
  ///
  /// The client is not ready to serve config values until [initialize]
  /// completes. Until then, every config evaluates to its default value, or
  /// to the value kept on the device from the last launch of the same context
  /// (see [CachingOptions]).
  ///
  /// [clientSdkKey] may be left out in [ConnectionMode.offline], which never
  /// connects:
  ///
  /// ```dart
  /// final client = ConfigDirectorClient(
  ///   options: const ConfigDirectorClientOptions(
  ///     connection: ConnectionOptions(
  ///       mode: ConnectionMode.offline,
  ///       values: {'new-checkout': true},
  ///     ),
  ///   ),
  /// );
  /// ```
  ///
  /// In every other mode, a missing or blank [clientSdkKey] throws a
  /// [ConfigDirectorValidationException].
  factory ConfigDirectorClient({
    String? clientSdkKey,
    ConfigDirectorClientOptions? options,
  }) {
    return DefaultConfigDirectorClient(clientSdkKey, options: options);
  }

  /// Connects to ConfigDirector to retrieve config evaluations. Until
  /// initialization succeeds, every config returns the default value passed to
  /// [watch] or [getValue], or the value kept on the device from the last
  /// launch of the same context (see [CachingOptions]); the client is not
  /// ready while it serves kept values.
  ///
  /// If the connection fails or is interrupted by a transient error (a network
  /// error, an internal server error, and so on) the client keeps trying to
  /// connect. If ConfigDirector rejects the connection or a poll (a 4xx answer
  /// other than 429, like a 401 for an SDK key it does not accept), this
  /// returns at once with the client not ready, an error is logged, and the
  /// client keeps retrying with longer waits, from about a minute up to an
  /// hour. In [ConnectionMode.polling] the next poll waits the longer of
  /// [ConnectionOptions.pollingInterval] and that wait.
  ///
  /// In [ConnectionMode.offline] it opens no connection and completes once the
  /// values given in [ConnectionOptions.values] are loaded, with the client
  /// ready. It throws a [ConfigDirectorInitializationException] when they
  /// cannot be loaded, and the client is then not ready.
  ///
  /// [context] is the current user's context, used to evaluate targeting rules.
  /// A [context] whose [ConfigDirectorContext.kind] is invalid, or whose
  /// [ConfigDirectorContext.id], [ConfigDirectorContext.name] or
  /// [ConfigDirectorContext.traits] is over its size limit, is ignored as a
  /// whole: the client logs an error and evaluates configs as if no context
  /// was given, so the `context` getter reads `null` afterwards.
  Future<void> initialize([ConfigDirectorContext? context]);

  /// Updates the user's context and re-evaluates every config against it.
  ///
  /// A [context] whose [ConfigDirectorContext.kind] is invalid, or whose
  /// [ConfigDirectorContext.id], [ConfigDirectorContext.name] or
  /// [ConfigDirectorContext.traits] is over its size limit, is ignored as a
  /// whole: the client logs an error, stops using the previous context, and
  /// evaluates configs as if no context was given, so the `context` getter
  /// reads `null` afterwards.
  ///
  /// In [ConnectionMode.offline] the new context takes effect at once and no
  /// config value changes.
  Future<void> updateContext(ConfigDirectorContext context);

  /// The context the client is currently evaluating configs against, or `null`
  /// when there is none, as after a context with an invalid
  /// [ConfigDirectorContext.kind], or one over a size limit, was ignored.
  ///
  /// This does not change the moment [updateContext] is called: configs are
  /// evaluated against the previous context until the underlying connection
  /// succeeds, times out or is rejected. In [ConnectionMode.offline] it
  /// changes at once.
  ConfigDirectorContext? get context;

  /// Whether the client is ready, meaning the connection to the server
  /// succeeded and config state was received. In [ConnectionMode.offline] it
  /// is ready once [initialize] has loaded the offline values.
  bool get isReady;

  /// Whether the client is trying to get its very first config state from the
  /// server.
  ///
  /// It is `false` on creation, becomes `true` when [initialize] is called on a
  /// client that has never received config state, stays `true` through timeouts
  /// and retries, and becomes `false` when the first config state arrives, when
  /// ConfigDirector rejects the connection (a 4xx answer other than 429, such as
  /// a 401 for an SDK key it does not accept), or on [dispose]. After a rejected
  /// connection or poll the client keeps retrying while this stays `false`.
  /// [updateContext] and [resumeNetwork] never set it.
  bool get isInitializing;

  /// Evaluates [configKey] against the current context and targeting rules.
  ///
  /// Returns [defaultValue] when config state is unavailable — for instance
  /// when called before initialization completes, or when the server value
  /// cannot be represented as `T`.
  ///
  /// `T` is inferred from [defaultValue] and may be [String], [bool], [int],
  /// [double], [num], or, for JSON configs, any type the decoded document is
  /// assignable to (usually `Map<String, dynamic>` or `List<dynamic>`).
  T getValue<T extends Object>(String configKey, T defaultValue);

  /// Evaluates [configKey] the way [getValue] does, and says why it evaluated
  /// the way it did and which variation was served.
  ///
  /// The returned [ConfigEvaluation.value] is what [getValue] would have
  /// returned, so it is [defaultValue] whenever the config could not be served
  /// as `T`, and [ConfigEvaluation.reason] says why. Use this where the reason
  /// or the [ConfigEvaluation.variation] matters at the point of the read, such
  /// as when reporting an evaluation to another system; [getValue] is enough
  /// everywhere else. Like every read, it is emitted on [onConfigEvaluated] and
  /// counted in telemetry.
  ///
  /// ```dart
  /// final evaluation = client.evaluate('dark-mode', false);
  /// if (evaluation.reason == EvaluationReason.clientNotReady) { ... }
  /// ```
  ConfigEvaluation evaluate<T extends Object>(String configKey, T defaultValue);

  /// Watches [configKey] for changes, which can come from an update in the
  /// ConfigDirector dashboard or from a call to [updateContext].
  ///
  /// The returned stream emits the config's current value on subscription and
  /// then every time the evaluated value changes. Consecutive identical values
  /// are not re-emitted. When a full update no longer carries [configKey], the
  /// stream emits [defaultValue], as [getValue] would now return it. Cancel the
  /// subscription to stop watching.
  ///
  /// ```dart
  /// StreamBuilder<bool>(
  ///   stream: client.watch('dark-mode', false),
  ///   builder: (context, snapshot) => MyApp(dark: snapshot.data ?? false),
  /// )
  /// ```
  Stream<T> watch<T extends Object>(String configKey, T defaultValue);

  /// Closes every stream currently watching [configKey].
  void unwatch(String configKey);

  /// Closes every stream returned by [watch].
  void unwatchAll();

  /// Emitted when the client becomes ready after connecting.
  Stream<ClientReadyEvent> get onClientReady;

  /// Emitted whenever config state is received from the server, with the keys
  /// the update carried and the keys a full update removed.
  Stream<ConfigsUpdatedEvent> get onConfigsUpdated;

  /// Emitted once a new context has taken effect.
  Stream<ContextUpdatedEvent> get onContextUpdated;

  /// Emits once the values kept on the device from the last payload are loaded
  /// and served, before live values arrive. See [CachingOptions].
  Stream<CachedValuesLoadedEvent> get onCachedValuesLoaded;

  /// Emitted every time a config is evaluated, by [getValue] or by a [watch]
  /// stream.
  Stream<ConfigEvaluatedEvent> get onConfigEvaluated;

  /// Reports to ConfigDirector that something happened for the current context,
  /// such as a completed checkout, so it can be counted. The event is sent with
  /// the next telemetry batch. It never throws, and does nothing in
  /// [ConnectionMode.offline].
  ///
  /// An event counts for an experiment only when the current context has an
  /// `id`, the one the experiment's config was evaluated for. Before the client
  /// has a context, or for a context without an `id`, the event is still
  /// reported. The `id` of a context marked anonymous is not sent.
  ///
  /// [eventName] has 1 to 150 characters. An event with any other name is not
  /// reported and a warning is logged.
  ///
  /// ```dart
  /// client.track(
  ///   'checkout-completed',
  ///   const TrackOptions(value: 49.9, details: {'plan': 'pro'}),
  /// );
  /// ```
  void track(String eventName, [TrackOptions? options]);

  /// Pauses the network connection without discarding config state, event
  /// listeners, or watch streams.
  ///
  /// The client does this on its own while the app is backgrounded, unless
  /// [ConnectionOptions.pauseWhileBackgrounded] is disabled. Call
  /// [resumeNetwork] to re-establish the connection. It does nothing in
  /// [ConnectionMode.offline].
  void pauseNetwork();

  /// Resumes a connection paused by [pauseNetwork], reusing the last context
  /// given to [initialize] or [updateContext], or no context when that one was
  /// ignored for an invalid [ConfigDirectorContext.kind] or for being over a
  /// size limit. It does nothing in [ConnectionMode.offline].
  Future<void> resumeNetwork();

  /// Disposes of the client: closes the connection, every watch stream, and
  /// every event stream, and reports whatever telemetry is left.
  ///
  /// Call this when your application shuts down. The client cannot be used
  /// afterwards.
  void dispose();
}
