import 'package:bookfin/playback/playback.dart';
import 'package:flutter_test/flutter_test.dart';

import 'playback_test.dart';

/// How often playback writes the listening place while audio plays
/// (boo-d3h5). A save costs a durable write and a sync action, so a playing
/// book saves once per [Playback.saveIntervalMs] of book time, and at once
/// at each chapter or file change. A kill loses at most that much listening.
void main() {
  late LocalFiles downloads;
  late TestEngine engine;
  late CountingResume store;
  late Playback playback;
  setUp(() async {
    downloads = LocalFiles();
    engine = TestEngine();
    store = CountingResume();
    playback = Playback(downloads: downloads, engine: engine, store: store);
    await playback.bind(account(), [title]);
    await playback.open(title, recording);
    await playback.play();
  });
  tearDown(() async {
    await playback.close();
    downloads.dispose();
  });

  int? savedPlace() =>
      store
              .values[account().scope.key]?['resumes']?['recording']
              ?.single['milliseconds']
          as int?;

  test('playing saves the place once per 30 seconds of the book', () async {
    final saves = store.saves;
    for (var second = 1; second < 30; second++) {
      engine.emit(0, second * 1000, playing: true);
    }
    await Future<void>.delayed(Duration.zero);
    expect(store.saves, saves);
    engine.emit(0, 30000, playing: true);
    await Future<void>.delayed(Duration.zero);
    expect(store.saves, saves + 1);
    expect(savedPlace(), 30000);
  });

  test('playing into the next chapter saves the place at once', () async {
    engine.emit(0, 30000, playing: true);
    for (var second = 31; second < 40; second++) {
      engine.emit(0, second * 1000, playing: true);
    }
    await Future<void>.delayed(Duration.zero);
    expect(savedPlace(), 30000);
    engine.emit(0, 40000, playing: true);
    await Future<void>.delayed(Duration.zero);
    expect(savedPlace(), 40000);
  });

  test('playing into the next file saves the place at once', () async {
    engine.emit(0, 31000, playing: true);
    // Less than 30 s of the book after the saved place, in the next file.
    engine.emit(1, 5000, playing: true);
    await Future<void>.delayed(Duration.zero);
    final saved =
        store.values[account().scope.key]!['resumes']['recording'].single;
    expect(saved['source'], second.key);
    expect(saved['milliseconds'], 5000);
  });

  test('a seek writes its place in one save', () async {
    final saves = store.saves;
    await playback.seekEdition(75000);
    expect(store.saves, saves + 1);
    final saved =
        store.values[account().scope.key]!['resumes']['recording'].single;
    expect(saved['source'], second.key);
    expect(saved['milliseconds'], 15000);
  });

  test('a flush saves the place that is heard now', () async {
    engine.emit(0, 12000, playing: true);
    await playback.flush();
    expect(savedPlace(), 12000);
  });
}

class CountingResume extends MemoryResume {
  int saves = 0;
  @override
  Future<void> save(String accountKey, ListeningChanges changes) {
    saves++;
    return super.save(accountKey, changes);
  }
}
