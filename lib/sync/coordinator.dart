import 'dart:async';

import 'package:flutter/foundation.dart';

import '../catalog/jellyfin.dart';
import '../playback/record_codec.dart';
import '../playback/store.dart';
import 'journal.dart' show DeepCollectionEquality;
import 'record_address.dart';
import 'transport.dart';

export '../playback/record_codec.dart' show RecordConflicts;

/// What the Sync page shows about an action that the user started: Sync now
/// or a choice between saved versions.
/// - [busy]: the action runs now.
/// - [message]: what the latest such action tells the user beyond how its
///   sync ended, which [RecordSync.lastSyncNotifier] says: why a choice was
///   not saved. Null otherwise.
typedef RecordSyncStatus = ({bool busy, String? message});

/// Why a sync or the records refresh after it failed.
enum RecordSyncFailure {
  /// Jellyfin could not be reached: no network, a timeout, or a server
  /// error.
  unreachable,

  /// Jellyfin answered, but it has no Bookfin Storage plugin that this app
  /// can use: the plugin's routes are not found.
  pluginMissing,

  /// The exchange finished, but some retained server objects cannot be
  /// interpreted by this build. Later pages still arrived.
  remoteUnreadable,

  /// Jellyfin declined a pending local action. The action stays on this
  /// phone and discovery can continue, but the exchange is incomplete.
  uploadRejected,

  /// The server answered outside the discovery or upload contract.
  invalidResponse,

  /// The sync could not read the personal records on this phone.
  unreadable,

  /// The exchange with Jellyfin succeeded, but Playback or the reader
  /// could not refresh its records. The next sync retries that refresh.
  refreshFailed,

  /// Another cause, for example storage on this phone that could not be
  /// written, or a sign-in that expired.
  other,
}

/// How the latest sync ended.
/// - [at]: when it ended.
/// - [failure]: why the sync or the refresh failed, or null when both worked.
/// - [synced]: when the latest successful exchange with Jellyfin ended, or
///   null before the first one. A failed refresh still advances it.
/// - [replaced]: how many damaged records on this phone it replaced by the
///   server's copy.
typedef RecordSyncOutcome = ({
  DateTime at,
  RecordSyncFailure? failure,
  DateTime? synced,
  int replaced,
});

/// What one sync or choice tells the user who started it beyond how its
/// sync ended, or null when nothing.
typedef _Result = ({String? message});

/// Synchronizes personal records with Jellyfin for the signed-in account.
///
/// It alone decides when a background sync runs. Signing in ([bind]) makes
/// a sync due at once. While the app is in front, a periodic sync runs every
/// [_period]. In the background ([suspend]), idle polling stops. Writer
/// events and app hide request debounced uploads, after flushing local
/// changes, only when the durable store has pending actions. On
/// [resume], a sync that came due in the background runs at once, and the
/// period restarts.
///
/// A background sync is one that the app starts: [synchronize], from the
/// period, from [resume] and after sign-in. It shows no busy state and no
/// message. After a sync, Playback and the reader refresh only when the
/// store reports that records of their domain changed outside them, and the
/// conflicts notify only when they differ. A refresh that fails stops
/// nothing else, as [LocalResumeStore.refreshWriters] says. The user starts
/// [syncNow] and
/// [resolve], which show busy in [statusNotifier] until they end, and then
/// why a choice was not saved. Every sync sets [lastSyncNotifier], which
/// says how it ended and why it failed, and [conflictsNotifier].
///
/// One sync or choice runs at a time. A background sync that comes due while
/// another runs is skipped. Upload events wait for that sync and check the
/// durable pending actions again, so a save after its snapshot is not lost.
/// A save without an upload event stays pending on the phone until the next
/// event or sync. An action of the user waits for the running one and then runs.
///
/// Invariants, which [checkInvariants] proves:
/// - A signed-out coordinator is idle and holds no message, no outcome and
///   no conflicts.
/// - A signed-out, rejected or disposed coordinator retains no scheduled upload event.
class RecordSync {
  static const _period = Duration(seconds: 30);

  RecordSync({
    required this.records,
    RecordTransport? transport,
    this.now = DateTime.now,
  }) : transport = transport ?? RecordTransport(records) {
    _uploadSubscription = records.uploadRequests.listen(_requestUpload);
  }
  final RecordTransport transport;
  final LocalResumeStore records;
  final DateTime Function() now;
  JellyfinSession? _session;
  JellyfinClient? _client;
  Timer? _timer;
  late final StreamSubscription<String> _uploadSubscription;
  Timer? _uploadTimer;
  // These flags describe event handling, never whether records are pending.
  bool _uploadQueued = false;
  bool _uploadAgain = false;
  // When the latest sync of this account started, or null before the first,
  // which is due at once.
  DateTime? _periodStart;
  bool _suspended = false;
  int _generation = 0;
  bool _disposed = false;

  /// The sync or choice of this account that runs now, or null.
  Future<void>? _running;
  final _status = ValueNotifier<RecordSyncStatus>(_idle);
  final _lastSync = ValueNotifier<RecordSyncOutcome?>(null);
  final _conflicts = ValueNotifier<RecordConflicts>(const {});
  final _unreadable = ValueNotifier<int>(0);
  static const RecordSyncStatus _idle = (busy: false, message: null);

  /// The status of the action that the user started.
  ValueListenable<RecordSyncStatus> get statusNotifier => _status;

  /// How the latest sync ended, or null before the first one ends.
  ValueListenable<RecordSyncOutcome?> get lastSyncNotifier => _lastSync;

  /// The records with saved versions to choose between, by record address.
  ValueListenable<RecordConflicts> get conflictsNotifier => _conflicts;

  /// The current account's durable count, independent of the latest network
  /// outcome. Only the small notice subscribes to this signal.
  ValueListenable<int> get unreadableNotifier => _unreadable;

  bool get busy => _status.value.busy;
  String? get message => _status.value.message;
  RecordConflicts get conflicts => _conflicts.value;

  void bind(JellyfinSession? session) {
    if (_disposed) return;
    if (_session?.credentialIdentity == session?.credentialIdentity) {
      return;
    }
    ++_generation;
    _cancelUploads();
    _timer?.cancel();
    _client?.close();
    _session?.credentialChanges.removeListener(_credentialRejected);
    _session = session;
    session?.credentialChanges.addListener(_credentialRejected);
    // A sync of the earlier account stops at its next step, so the new
    // account does not wait for it.
    _running = null;
    _client = session == null || session.needsSignIn
        ? null
        : JellyfinClient(session.scope.server, deviceId: 'bookfin-record-sync');
    _periodStart = null;
    _schedule();
    if (_disposed) return;
    _status.value = _idle;
    _lastSync.value = null;
    _conflicts.value = const {};
    _unreadable.value = 0;
    if (session != null) {
      unawaited(_restoreUnreadable(session.scope.key, _generation));
    }
    if (!_suspended) unawaited(synchronize());
  }

  bool get _serverReady => _session != null && !_session!.needsSignIn;

  void _credentialRejected() {
    if (_disposed || _serverReady) return;
    ++_generation;
    _cancelUploads();
    _timer?.cancel();
    _client?.close();
    _client = null;
    _running = null;
    _status.value = _idle;
  }

  Future<void> _restoreUnreadable(String account, int generation) async {
    try {
      final count = await records.unreadableCount(account);
      if (_current(generation)) _unreadable.value = count;
    } on Exception {
      // A later sync reports storage failures. Startup remains cache-first.
    }
  }

  /// Tries again to read the kept copies of damaged records, as
  /// [LocalResumeStore.recoverKept] says, then refreshes Playback and the
  /// reader when records of their domain came back for the signed-in
  /// account. The app starts it after its first frame, in the background. A
  /// failure leaves the records and the kept copies as they were, and the
  /// next launch tries again, so it reports nothing. A refresh that fails
  /// also reports nothing: its domain stays stale, so the next sync
  /// refreshes it.
  Future<void> recoverKept() async {
    if (_disposed) return;
    try {
      await records.recoverKept();
    } on Exception {
      return;
    }
    final session = _session;
    if (_disposed || session == null) return;
    final generation = _generation;
    try {
      await records.retryUnreadable(session.scope.key);
      await _restoreUnreadable(session.scope.key, generation);
    } on Exception {
      // Retained originals stay available for the next launch's retry.
    }
    if (!_current(generation)) return;
    await records.refreshWriters(session.scope.key);
  }

  /// Stops idle polling and requests one final upload of locally saved
  /// changes. Playback events can still request uploads while hidden.
  void suspend() {
    _suspended = true;
    _timer?.cancel();
    if (_session case final session?) _requestUpload(session.scope.key);
  }

  /// Restarts the periodic sync when the app returns to the front, and syncs
  /// at once if a sync came due in the background. Pending local actions
  /// also get a debounced attempt even when discovery is not yet due.
  void resume() {
    if (!_suspended) return;
    _suspended = false;
    if (_session case final session?) _requestUpload(session.scope.key);
    final start = _periodStart;
    if (_session != null &&
        (start == null || now().difference(start) >= _period)) {
      unawaited(synchronize());
    }
    _schedule();
  }

  // A short debounce combines a pause, stop and lifecycle transition. A
  // hidden app keeps this one-shot timer; only its idle polling stops.
  void _requestUpload(String account) {
    if (_disposed || !_serverReady || _session?.scope.key != account) return;
    _uploadAgain = true;
    _uploadTimer?.cancel();
    _uploadTimer = Timer(const Duration(milliseconds: 250), () {
      _uploadTimer = null;
      unawaited(_uploadPending());
    });
  }

  // Keep one event-driven exchange queued behind any sync or user choice.
  // Events during that exchange cause another check, even after a failure.
  Future<void> _uploadPending() async {
    if (_disposed || !_serverReady || _uploadQueued) return;
    final generation = _generation;
    _uploadQueued = true;
    try {
      await _background(() {
        _uploadAgain = false;
        return _sync(onlyPending: true);
      });
    } finally {
      if (_current(generation)) {
        _uploadQueued = false;
        if (_uploadAgain) _requestUpload(_session!.scope.key);
      }
    }
  }

  // Account changes and disposal retire both scheduled and queued events.
  void _cancelUploads() {
    _uploadTimer?.cancel();
    _uploadTimer = null;
    _uploadQueued = false;
    _uploadAgain = false;
  }

  void _schedule() {
    _timer?.cancel();
    _timer = !_serverReady || _suspended || _disposed
        ? null
        : Timer.periodic(_period, (_) => unawaited(synchronize()));
  }

  /// A background sync. It replaces the result of an earlier action of the
  /// user, because the outcome of this sync is newer. While another sync or
  /// choice runs, it starts nothing and completes when that one ends.
  Future<void> synchronize() async {
    if (_running case final running?) return running;
    if (_disposed || _session == null) return;
    await _background(_sync);
  }

  // Every app-started exchange replaces an older user-action message when
  // it finishes, without hiding the busy state of a queued user action.
  Future<void> _background(Future<_Result?> Function() work) async {
    final generation = _generation;
    final result = await _exclusive(work);
    if (result != null && _current(generation) && !busy) {
      _status.value = _idle;
    }
  }

  /// A sync that the user started. It shows busy, then its result.
  Future<void> syncNow() => _act(_sync);

  /// Saves live changes and uploads every pending record of [confirmed].
  /// Completes only after durable acknowledgments leave no pending upload.
  /// A save, upload, or account/credential replacement failure throws an
  /// Exception. Programming errors propagate unchanged. An account with no
  /// pending changes needs no server connection. Uses the existing exchange
  /// queue, so a concurrent sync cannot stand in for this required check.
  Future<void> requireUploaded(JellyfinSession confirmed) async {
    final generation = _generation;
    void guard() {
      if (!_current(generation) ||
          _session?.scope.key != confirmed.scope.key ||
          _session?.credentialIdentity != confirmed.credentialIdentity) {
        throw Exception(
          'The account changed. Return to Settings and confirm Clear data again.',
        );
      }
    }

    guard();
    var completed = false;
    await _exclusive(() async {
      guard();
      await records.flushWriters(account: confirmed.scope.key);
      guard();
      while (await records.hasPendingUploads(confirmed.scope.key)) {
        guard();
        final client = _client;
        if (!_serverReady || client == null) {
          throw Exception(
            'Sign in again to upload your saved places before clearing data.',
          );
        }
        await transport.synchronize(confirmed, client);
        guard();
        // An exchange can wait while a live writer makes another change.
        // Its failed save is absent from the durable pending set, so check
        // writers again before that set can authorize removal.
        await records.flushWriters(account: confirmed.scope.key);
        guard();
      }
      guard();
      completed = true;
      return (message: null);
    });
    guard();
    if (!completed) {
      throw Exception('Records were not uploaded. Retry Clear data.');
    }
  }

  /// Keeps the saved version [identity] of [record], then syncs. It shows
  /// busy until the sync ends, then the result. The other saved places stay
  /// as bookmarks with the titles of [bookmarkTitles], as
  /// [LocalResumeStore.resolve] says.
  Future<void> resolve(
    RecordAddress record,
    String identity, {
    Map<String, String> bookmarkTitles = const {},
  }) => _act(() async {
    final session = _session!;
    final generation = _generation;
    try {
      await records.flushWriters();
      final accepted = await records.resolve(
        session.scope.key,
        record,
        identity,
        bookmarkTitles: bookmarkTitles,
      );
      if (!_current(generation)) return null;
      // Stale writers take the choice in before the sync that sends it. A
      // refresh that fails here reports nothing. After a choice that was
      // saved, the sync below refreshes the stale domain again and reports
      // how that ended. A choice that was not accepted changed no record.
      await records.refreshWriters(session.scope.key);
      if (!_current(generation)) return null;
      if (accepted) return await _sync();
      final conflicts = await records.conflicts(session.scope.key);
      if (!_current(generation)) return null;
      _publish(conflicts);
      return (
        message: 'This saved choice changed before it was selected. Review the current saved versions and choose again.',
      );
    } on Exception {
      // Only a step that saved no choice can fail into here: a flush or the
      // save itself, or the read of the versions of a choice that was not
      // accepted. The refresh and sync handle their own failures.
      if (!_current(generation)) return null;
      return (
        message: 'The choice was not saved. Both versions were kept. Retry after checking device storage.',
      );
    }
  });

  /// Runs [work] for the user: busy while it waits and runs, then its
  /// result. [work] returns null when the account changed meanwhile.
  Future<void> _act(Future<_Result?> Function() work) async {
    if (_disposed || _session == null || busy) return;
    final generation = _generation;
    _status.value = (busy: true, message: null);
    String? message;
    try {
      message = (await _exclusive(work))?.message;
    } finally {
      if (_current(generation)) _status.value = (busy: false, message: message);
    }
  }

  /// Runs [work] after the sync or choice that runs now, so that one runs at
  /// a time for this account. Returns null without running [work] when the
  /// account changed meanwhile.
  Future<_Result?> _exclusive(Future<_Result?> Function() work) async {
    final generation = _generation;
    while (_running != null) {
      await _running;
    }
    if (!_current(generation)) return null;
    final done = Completer<void>();
    final running = _running = done.future;
    try {
      return await work();
    } finally {
      // Clear ownership before waking a waiter, including one in another
      // zone. A completed running future must never remain installed.
      if (identical(_running, running)) _running = null;
      done.complete();
    }
  }

  /// Flushes local changes, syncs them, and reads the conflicts. Returns
  /// null when the account changed meanwhile.
  Future<_Result?> _sync({bool onlyPending = false}) async {
    final session = _session;
    final client = _client;
    if (_disposed || session == null) return null;
    final generation = _generation;
    SyncReport? report;
    Exception? exchangeFailure;
    try {
      await records.flushWriters();
      if (!_current(generation)) return null;
      if (onlyPending) {
        final pending = await records.hasPendingUploads(session.scope.key);
        if (!_current(generation) || !pending) return null;
      }
      if (_serverReady && client != null) {
        _periodStart = now();
        report = await transport.synchronize(session, client);
      }
    } on Exception catch (error) {
      if (error is CatalogFailure &&
          error.kind == CatalogFailureKind.unauthorized) {
        session.rejectCredential();
      }
      exchangeFailure = error;
    }
    if (!_current(generation)) return null;
    try {
      final unreadable = await records.unreadableCount(session.scope.key);
      if (!_current(generation)) return null;
      _unreadable.value = unreadable;
      // An incomplete exchange can still commit discovery pages. Refresh
      // their live readers through the same path as a completed exchange.
      final refreshed = await records.refreshWriters(session.scope.key);
      if (!_current(generation)) return null;
      final conflicts = await records.conflicts(session.scope.key);
      if (!_current(generation)) return null;
      _publish(conflicts);
      // Local choices and restored conflicts remain usable without claiming
      // that the server accepted anything.
      if (report == null && exchangeFailure == null) return null;
      // NOTE: Actions saved during the exchange wait for the next upload
      // event or sync. An event during the exchange already queues one more
      // pass (_uploadAgain). A pass for every save made during an exchange
      // started the next exchange at once while audio played, without end
      // on a slow network (boo-3kdg).
      // Keep an exchange failure even if refresh also fails. A completed
      // exchange can instead report refresh failure or retained unreadability.
      return _ended(
        failure: exchangeFailure != null
            ? _cause(exchangeFailure)
            : !refreshed
            ? RecordSyncFailure.refreshFailed
            : unreadable > 0
            ? RecordSyncFailure.remoteUnreadable
            : null,
        replaced: report?.replaced ?? 0,
        exchanged: report != null,
      );
    } on Exception {
      if (!_current(generation)) return null;
      return _ended(failure: RecordSyncFailure.unreadable);
    }
  }

  /// Why a sync that threw [error] failed, when the records on this phone
  /// could be read. [error] comes from a flush or from the sync with
  /// Jellyfin, never from a refresh, which
  /// [LocalResumeStore.refreshWriters] handles.
  static RecordSyncFailure _cause(Exception error) => switch (error) {
    CatalogFailure(kind: CatalogFailureKind.unavailable, status: 404) =>
      RecordSyncFailure.pluginMissing,
    CatalogFailure(kind: CatalogFailureKind.unavailable, status: 410) =>
      RecordSyncFailure.uploadRejected,
    RecordProtocolFailure() ||
    CatalogFailure(
      kind: CatalogFailureKind.invalidResponse,
    ) => RecordSyncFailure.invalidResponse,
    FormatException() => RecordSyncFailure.unreadable,
    CatalogFailure(kind: CatalogFailureKind.unavailable) =>
      RecordSyncFailure.unreachable,
    _ => RecordSyncFailure.other,
  };

  /// Shows [conflicts], unless they equal the ones shown.
  void _publish(RecordConflicts conflicts) {
    if (!const DeepCollectionEquality().equals(_conflicts.value, conflicts)) {
      _conflicts.value = Map.unmodifiable(conflicts);
    }
  }

  /// Records how this sync ended: its [failure], or else success, and the
  /// number of damaged records that it [replaced].
  _Result _ended({
    RecordSyncFailure? failure,
    int replaced = 0,
    bool exchanged = false,
  }) {
    final at = now();
    _lastSync.value = (
      at: at,
      failure: failure,
      synced: exchanged ? at : _lastSync.value?.synced,
      replaced: replaced,
    );
    return (message: null);
  }

  bool _current(int generation) => !_disposed && generation == _generation;

  void checkInvariants() {
    if ((_disposed || !_serverReady) &&
        (_uploadTimer != null || _uploadQueued || _uploadAgain)) {
      throw StateError('Retired record sync cannot retain upload events.');
    }
    if (_session == null &&
        (busy ||
            message != null ||
            _lastSync.value != null ||
            _conflicts.value.isNotEmpty ||
            _unreadable.value != 0)) {
      throw StateError('A signed-out record sync must hold no sync state.');
    }
  }

  void dispose() {
    _session?.credentialChanges.removeListener(_credentialRejected);
    _disposed = true;
    ++_generation;
    _cancelUploads();
    _timer?.cancel();
    _client?.close();
    unawaited(_uploadSubscription.cancel());
    _status.dispose();
    _lastSync.dispose();
    _conflicts.dispose();
    _unreadable.dispose();
  }
}
