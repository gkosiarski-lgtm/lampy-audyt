import 'dart:async';
import 'package:flutter_test/flutter_test.dart';

class _PhotoAbortedException implements Exception {
  const _PhotoAbortedException();
}

class _FakeHttpClient {
  bool closed = false;
  Completer<void>? inFlight;

  void close() {
    closed = true;
    final c = inFlight;
    if (c != null && !c.isCompleted) {
      c.completeError(const _PhotoAbortedException());
    }
  }
}

class _FakePrioritySyncRunner {
  final List<String> events = [];
  final List<String> loggedErrors = [];
  final List<String> textQueue = [];
  final Map<String, int> photoSynced = {};

  bool _textPriorityPending = false;
  bool _abortPhotoUpload = false;
  _FakeHttpClient? _activePhotoClient;

  void notifyHighPriorityTextQueued() {
    _textPriorityPending = true;
    _abortPhotoUpload = true;
    final client = _activePhotoClient;
    _activePhotoClient = null;
    client?.close();
  }

  void enqueueText(String item) {
    textQueue.add(item);
    notifyHighPriorityTextQueued();
  }

  void enqueuePhoto(String photoName) {
    photoSynced[photoName] = 0;
  }

  Future<void> run() async {
    while (true) {
      // Kolejka 1: dane tekstowe + pobranie zmian z bazy
      _textPriorityPending = false;
      _abortPhotoUpload = false;

      while (textQueue.isNotEmpty) {
        final item = textQueue.removeAt(0);
        events.add('text:$item');
      }
      events.add('pull');

      if (_textPriorityPending) {
        continue;
      }

      final pendingPhotos = photoSynced.entries
          .where((e) => e.value == 0)
          .map((e) => e.key)
          .toList();
      if (pendingPhotos.isEmpty) {
        break;
      }

      // Kolejka 2: wysyłka zdjęcia z możliwością przerwania w locie przez zamknięcie klienta HTTP
      final currentPhoto = pendingPhotos.first;
      events.add('photo_start:$currentPhoto');
      final client = _FakeHttpClient()..inFlight = Completer<void>();
      _activePhotoClient = client;

      try {
        await client.inFlight!.future;
        if (_abortPhotoUpload || _textPriorityPending) {
          events.add('photo_aborted:$currentPhoto');
          continue;
        }
        photoSynced[currentPhoto] = 1;
        events.add('photo_done:$currentPhoto');
      } on _PhotoAbortedException {
        // Celowe przerwanie na słabym GSM — NIE zapisujemy błędu synchronizacji, synced zostaje 0.
        events.add('photo_aborted:$currentPhoto');
        continue;
      } catch (e) {
        loggedErrors.add(e.toString());
        rethrow;
      } finally {
        if (identical(_activePhotoClient, client)) {
          _activePhotoClient = null;
        }
        client.close();
      }
    }
  }

  void completeActivePhotoSuccessfully() {
    final c = _activePhotoClient?.inFlight;
    if (c != null && !c.isCompleted) {
      c.complete();
    }
  }
}

void main() {
  test('notifyHighPriorityTextQueued zamyka klienta HTTP, przerywa upload bez błędu i zostawia synced=0', () async {
    final runner = _FakePrioritySyncRunner();
    runner.enqueueText('row-1');
    runner.enqueuePhoto('photo-1.jpg');

    final runFuture = runner.run();

    await Future<void>.delayed(Duration.zero);
    expect(runner.events, equals(['text:row-1', 'pull', 'photo_start:photo-1.jpg']));
    expect(runner.photoSynced['photo-1.jpg'], equals(0));

    // Nowy wpis tekstowy (jak przy enqueueAction) przerywa aktywny upload zdjęcia
    runner.enqueueText('row-2');

    await Future<void>.delayed(Duration.zero);
    expect(
      runner.events,
      equals([
        'text:row-1',
        'pull',
        'photo_start:photo-1.jpg',
        'photo_aborted:photo-1.jpg',
        'text:row-2',
        'pull',
        'photo_start:photo-1.jpg',
      ]),
    );
    expect(runner.loggedErrors, isEmpty);
    expect(runner.photoSynced['photo-1.jpg'], equals(0));

    // Wznowienie po Kolejce 1 + pull kończy zdjęcie poprawnie
    runner.completeActivePhotoSuccessfully();
    await runFuture;

    expect(runner.photoSynced['photo-1.jpg'], equals(1));
    expect(runner.loggedErrors, isEmpty);
    expect(runner.events, contains('photo_done:photo-1.jpg'));
  });
}