import 'dart:async';

import 'package:just_audio/just_audio.dart';
import 'package:audio_service/audio_service.dart';
import 'package:bookfin/playback/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:bookfin/playback/playback.dart';
import 'package:flutter_test/flutter_test.dart';

import 'playback_test.dart'
    show
        LocalFiles,
        TestEngine,
        MemoryResume,
        account,
        title,
        recording,
        second;

void main() {
  test('a playing decoder reports its place once a second', () {
    fakeAsync((async) {
      final decoder = PlayingDecoder();
      final audio = LocalAudioEngine(player: decoder);
      final samples = <AudioSample>[];
      final subscription = audio.samples.listen(samples.add);
      async.elapse(const Duration(seconds: 10));
      // Each sample wakes the app; a place to the second is all it needs.
      expect(samples.length, inInclusiveRange(9, 11));
      unawaited(subscription.cancel());
      unawaited(audio.close());
      async.flushMicrotasks();
    });
  });

  test('Pause during reactivation retains confirmed source and resumes its position', () async {
    final decoder = TransitionDecoder();
    final audio = LocalAudioEngine(player: decoder);
    final samples = <AudioSample>[];
    final subscription = audio.samples.listen(samples.add);
    decoder.event = decoder.event.copyWith(currentIndex: 1);
    decoder.states.add(PlayerState(false, ProcessingState.ready));
    decoder.event = PlaybackEvent(
      currentIndex: 0,
      processingState: ProcessingState.loading,
      updatePosition: Duration.zero,
    );
    decoder.states.add(PlayerState(true, ProcessingState.loading));
    await audio.pause();
    expect(samples.last.fileIndex, 1);
    expect(samples.last.milliseconds, 90000);
    expect(samples.last.playing, isFalse);
    await audio.play();
    expect(decoder.playedIndex, 1);
    expect(decoder.playedPosition, 90000);
    await audio.seek(1, 0);
    expect(samples.last.milliseconds, 0);
    await audio.pause();
    await audio.play();
    expect(decoder.playedPosition, 0);
    await subscription.cancel();
    await audio.close();
  });

  test(
    'native Pause retains the recorded position while releasing the decoder',
    () async {
      final decoder = TransitionDecoder();
      final audio = LocalAudioEngine(player: decoder);
      final samples = <AudioSample>[];
      final subscription = audio.samples.listen(samples.add);
      await audio.pause();
      expect(samples, isNotEmpty);
      expect(samples.every((sample) => sample.milliseconds == 90000), isTrue);
      expect(samples.last.playing, isFalse);
      await subscription.cancel();
      await audio.close();
    },
  );

  test('a paused seek publishes the confirmed position while the decoder is stopped', () async {
    final decoder = TransitionDecoder();
    decoder.event = decoder.event.copyWith(
      processingState: ProcessingState.idle,
    );
    final audio = LocalAudioEngine(player: decoder);
    final samples = <AudioSample>[];
    final subscription = audio.samples.listen(samples.add);
    await audio.seek(1, 30000);
    expect(samples, isNotEmpty);
    expect(samples.last.fileIndex, 1);
    expect(samples.last.milliseconds, 30000);
    expect(samples.last.playing, isFalse);
    await subscription.cancel();
    await audio.close();
  });

  test(
    'decoder reactivation does not publish placeholder loading positions',
    () async {
      final decoder = TransitionDecoder();
      final audio = LocalAudioEngine(player: decoder);
      final samples = <AudioSample>[];
      final subscription = audio.samples.listen(samples.add);
      for (final state in [ProcessingState.idle, ProcessingState.loading]) {
        decoder.event = PlaybackEvent(
          currentIndex: 0,
          processingState: state,
          updatePosition: Duration.zero,
        );
        decoder.states.add(PlayerState(true, state));
      }
      expect(samples, isEmpty);
      decoder.event = PlaybackEvent(
        currentIndex: 0,
        processingState: ProcessingState.ready,
        updatePosition: const Duration(seconds: 170),
      );
      decoder.states.add(PlayerState(true, ProcessingState.ready));
      expect(samples.single.milliseconds, 170000);
      await subscription.cancel();
      await audio.close();
    },
  );

  test('a cross-file seek never publishes its target time under the previous source', () async {
    final decoder = TransitionDecoder();
    final audio = LocalAudioEngine(player: decoder);
    final samples = <AudioSample>[];
    final subscription = audio.samples.listen(samples.add);
    await audio.seek(1, 30000);
    expect(samples, isNotEmpty);
    expect(samples.every((sample) => sample.fileIndex == 1), isTrue);
    expect(samples.every((sample) => sample.milliseconds == 30000), isTrue);
    await subscription.cancel();
    await audio.close();
  });

  test('native samples keep source identity with its recorded position during a file transition', () async {
    final decoder = TransitionDecoder();
    final audio = LocalAudioEngine(player: decoder);
    final samples = <AudioSample>[];
    final subscription = audio.samples.listen(samples.add);
    decoder.transition();
    expect(samples, hasLength(1));
    expect(samples.single.fileIndex, 1);
    expect(samples.single.milliseconds, 0);
    await subscription.cancel();
    await audio.close();
  });

  test(
    'owner pause cancels decoder recovery even when already interrupted',
    () async {
      final decoder = InterruptedDecoder();
      final audio = LocalAudioEngine(player: decoder);
      await audio.pause();
      decoder.endInterruption();
      expect(decoder.playing, isFalse);
      await audio.close();
    },
  );
  late Playback playback;
  late TestEngine engine;
  late LocalFiles downloads;
  late PlaybackHandler handler;
  setUp(() async {
    downloads = LocalFiles();
    engine = TestEngine();
    playback = Playback(
      downloads: downloads,
      engine: engine,
      store: MemoryResume(),
    );
    await playback.bind(account(), [title]);
    await playback.open(title, recording);
    handler = PlaybackHandler()..attach(playback);
  });
  tearDown(() async {
    await playback.close();
    downloads.dispose();
  });
  test('media controls share edition seeking and recorded-time position with the visible player', () async {
    await handler.seek(const Duration(seconds: 65));
    expect(playback.position?.sourceKey, second.key);
    expect(playback.position?.milliseconds, 5000);
    expect(
      handler.playbackState.value.updatePosition,
      const Duration(seconds: 65),
    );
    expect(handler.mediaItem.value?.duration, const Duration(seconds: 150));
    await handler.pause();
    expect(playback.playing, isFalse);
    await handler.play();
    expect(playback.playing, isTrue);
  });
  test(
    'stopped media controls stay stopped when a late paused sample arrives',
    () async {
      await handler.seek(const Duration(seconds: 75));
      await handler.stop();
      engine.emit(1, 15000);
      expect(
        handler.playbackState.value.processingState,
        AudioProcessingState.idle,
      );
      expect(playback.position?.sourceKey, second.key);
      await handler.play();
      expect(
        handler.playbackState.value.processingState,
        AudioProcessingState.ready,
      );
      expect(playback.playing, isTrue);
    },
  );
  test(
    'system seek-forward and seek-backward use the same configured short jumps',
    () async {
      await playback.setJumps(15, 45);
      await handler.seek(const Duration(seconds: 30));
      await handler.seekForward(true);
      await handler.seekForward(false);
      expect(playback.editionMilliseconds, 75000);
      await handler.seekBackward(true);
      await handler.seekBackward(false);
      expect(playback.editionMilliseconds, 60000);
    },
  );
}

/// Plays a ten-hour recording and reports its place as the pinned
/// just_audio does: each position stream runs a timer at the recording's
/// duration over [steps], clipped to the given periods.
class PlayingDecoder implements AudioPlayer {
  var _elapsed = Duration.zero;
  final _timers = <Timer>[];
  @override
  Duration? get duration => const Duration(hours: 10);
  @override
  Stream<Duration> createPositionStream({
    int steps = 800,
    Duration minPeriod = const Duration(milliseconds: 200),
    Duration maxPeriod = const Duration(milliseconds: 200),
  }) {
    var period = duration! ~/ steps;
    if (period < minPeriod) period = minPeriod;
    if (period > maxPeriod) period = maxPeriod;
    final positions = StreamController<Duration>.broadcast();
    _timers.add(
      Timer.periodic(period, (_) {
        positions.add(_elapsed += period);
      }),
    );
    return positions.stream;
  }

  @override
  Stream<Duration> get positionStream => createPositionStream(
    minPeriod: const Duration(milliseconds: 16),
    maxPeriod: const Duration(milliseconds: 200),
  );
  @override
  PlaybackEvent get playbackEvent => PlaybackEvent(
    currentIndex: 0,
    processingState: ProcessingState.ready,
    updatePosition: _elapsed,
  );
  @override
  Duration get position => _elapsed;
  @override
  bool get playing => true;
  @override
  Stream<PlayerState> get playerStateStream => const Stream.empty();
  @override
  Stream<int?> get currentIndexStream => const Stream.empty();
  @override
  Stream<PlayerException> get errorStream => const Stream.empty();
  @override
  Future<void> dispose() async {
    for (final timer in _timers) {
      timer.cancel();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class TransitionDecoder implements AudioPlayer {
  int? playedIndex;
  int? playedPosition;
  @override
  Future<void> play() async {
    playedIndex = event.currentIndex;
    playedPosition = event.updatePosition.inMilliseconds;
  }

  final states = StreamController<PlayerState>.broadcast(sync: true);
  PlaybackEvent event = PlaybackEvent(
    currentIndex: 0,
    processingState: ProcessingState.ready,
    updatePosition: const Duration(seconds: 90),
  );
  void transition() {
    event = PlaybackEvent(
      currentIndex: 1,
      processingState: ProcessingState.ready,
      updatePosition: Duration.zero,
    );
    states.add(PlayerState(false, ProcessingState.ready));
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    event = event.copyWith(updatePosition: position);
    states.add(PlayerState(false, ProcessingState.ready));
    await Future<void>.value();
    event = event.copyWith(currentIndex: index);
    states.add(PlayerState(false, ProcessingState.ready));
  }

  @override
  Future<void> stop() async {
    event = event.copyWith(updatePosition: Duration.zero);
    states.add(PlayerState(false, ProcessingState.ready));
    await Future<void>.value();
    event = event.copyWith(processingState: ProcessingState.idle);
    states.add(PlayerState(false, ProcessingState.idle));
  }

  @override
  PlaybackEvent get playbackEvent => event;
  @override
  int? get currentIndex => 0;
  @override
  Duration get position => event.updatePosition;
  @override
  bool get playing => false;
  @override
  ProcessingState get processingState => ProcessingState.ready;
  @override
  Stream<PlayerState> get playerStateStream => states.stream;
  @override
  Stream<int?> get currentIndexStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Stream<Duration> createPositionStream({
    int steps = 800,
    Duration minPeriod = const Duration(milliseconds: 200),
    Duration maxPeriod = const Duration(milliseconds: 200),
  }) => const Stream.empty();
  @override
  Stream<PlayerException> get errorStream => const Stream.empty();
  @override
  Future<void> dispose() => states.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Models the pinned decoder's documented interruption flag: pause on an already
// paused decoder returns early; stop always revokes automatic recovery.
class InterruptedDecoder implements AudioPlayer {
  bool recover = true;
  bool active = false;
  void endInterruption() {
    if (recover) active = true;
  }

  @override
  bool get playing => active;
  @override
  PlaybackEvent get playbackEvent => PlaybackEvent(
    currentIndex: 0,
    processingState: ProcessingState.ready,
    updatePosition: Duration.zero,
  );
  @override
  Duration get position => Duration.zero;
  @override
  Stream<PlayerState> get playerStateStream => const Stream.empty();
  @override
  Stream<int?> get currentIndexStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Stream<Duration> createPositionStream({
    int steps = 800,
    Duration minPeriod = const Duration(milliseconds: 200),
    Duration maxPeriod = const Duration(milliseconds: 200),
  }) => const Stream.empty();
  @override
  Stream<PlayerException> get errorStream => const Stream.empty();
  @override
  Future<void> pause() async {
    if (!active) return;
    active = false;
    recover = false;
  }

  @override
  Future<void> stop() async {
    active = false;
    recover = false;
  }

  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
