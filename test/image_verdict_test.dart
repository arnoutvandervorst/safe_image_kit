import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:safe_image_kit/safe_image_kit.dart';
import 'package:safe_image_kit/testing.dart';

import 'support.dart';

/// Waiting for the backend's answer between "uploaded" and "saved".
void main() {
  late FakeUploadTransport transport;
  late Map<String, StreamController<ImageVerdict?>> answers;

  ImageUploadDeps deps() => ImageUploadDeps(
    transport: transport,
    uid: () => 'u1',
    scrub: (_) async => ScrubbedImage(bytes: Uint8List(10), contentType: 'image/jpeg'),
    onStalled: () {},
  );
  Stream<ImageVerdict?> source(String path) => (answers[path] = StreamController<ImageVerdict?>()).stream;

  setUp(() {
    transport = FakeUploadTransport();
    answers = {};
  });
  tearDown(() => transport.closeAll());

  SingleImageUploadState single() =>
      SingleImageUploadState(deps: deps(), verdicts: source)..setImageFile(XFile('a.jpg'));

  test('a clean photo: checking first, then saved exactly once', () async {
    final state = single();
    addTearDown(state.dispose);
    var saves = 0;
    final run = state.startUploadTask(ImageType.avatar, onComplete: (_) async => saves++);
    await pumpEventQueue();
    transport.mains.single.complete();
    await pumpEventQueue();
    expect(state.uploadTaskState.value, isA<UploadTaskStateChecking>());
    expect(saves, 0);

    answers.values.single.add(null); // no answer yet
    await pumpEventQueue();
    expect(saves, 0);
    answers.values.single.add(const ImageClean());
    await run;
    expect(saves, 1);
    expect(state.uploadTaskState.value, isA<UploadTaskStateReady>());
    expect(answers.values.single.hasListener, isFalse);
    expect(transport.deleted, isEmpty);
  });

  test('a refused photo is never saved, its file goes, and the caller hears why', () async {
    final state = single();
    addTearDown(state.dispose);
    final run = state.startUploadTask(ImageType.avatar, onComplete: (_) async => fail('must not save'));
    final refused = expectLater(
      run,
      throwsA(isA<ImageRejectedException>().having((e) => e.reason, 'reason', ImageRejection.adult)),
    );
    await pumpEventQueue();
    transport.mains.single.complete();
    await pumpEventQueue();
    answers.values.single.add(const ImageRejected(ImageRejection.adult));
    await refused;
    expect((state.uploadTaskState.value as UploadTaskStateRejected).reason, ImageRejection.adult);
    expect(transport.deleted, [transport.mains.single.fullPath]);
  });

  test('no answer within the time limit: saved anyway', () {
    fakeAsync((async) {
      final state = single();
      var saves = 0;
      state.startUploadTask(ImageType.avatar, onComplete: (_) async => saves++);
      async.flushMicrotasks();
      transport.mains.single.complete();
      async.flushMicrotasks();
      async.elapse(kVerdictTimeout - const Duration(seconds: 1));
      expect(saves, 0);
      async.elapse(const Duration(seconds: 1));
      expect(saves, 1);
      state.dispose();
    });
  });

  test('an answer that cannot be read: saved anyway', () async {
    final state = single();
    addTearDown(state.dispose);
    var saves = 0;
    final run = state.startUploadTask(ImageType.avatar, onComplete: (_) async => saves++);
    await pumpEventQueue();
    transport.mains.single.complete();
    await pumpEventQueue();
    answers.values.single.addError(StateError('permission-denied'));
    await run;
    expect(saves, 1);
  });

  for (final (what, stop) in [
    ('the screen closed', (SingleImageUploadState s) => s.dispose()),
    ('cancelled', (SingleImageUploadState s) => s.cancelUpload()),
  ]) {
    test('$what while checking: nothing saved, no file left, the caller\'s await ends', () async {
      final state = single();
      final run = state.startUploadTask(ImageType.avatar, onComplete: (_) async => fail('must not save'));
      await pumpEventQueue();
      transport.mains.single.complete();
      await pumpEventQueue();
      stop(state);
      await run;
      await pumpEventQueue();
      expect(answers.values.single.hasListener, isFalse);
      expect(transport.deleted, contains(transport.mains.single.fullPath));
      state.dispose();
    });
  }

  for (final eager in [false, true]) {
    test('several at once${eager ? ', uploaded eagerly' : ''}: one refused, none saved, the refused one named', () async {
      final state = MultiImageUploadState(deps: deps(), verdicts: source);
      addTearDown(state.dispose);
      for (final name in ['a.jpg', 'b.jpg']) {
        eager ? state.addImageFileEager(XFile(name), ImageType.photo) : state.addImageFile(XFile(name));
      }
      Future<void> never(List<UploadedImage> _) async => fail('must not save');
      final run = eager
          ? state.startUploadTaskFromEager(ImageType.photo, onComplete: never)
          : state.startUploadTask(ImageType.photo, onComplete: never);
      final refused = expectLater(run, throwsA(isA<ImageRejectedException>().having((e) => e.index, 'index', 1)));
      await pumpEventQueue();
      final paths = [for (final h in transport.mains) h.fullPath];
      for (final h in transport.mains) {
        h.complete();
      }
      await pumpEventQueue();
      expect(state.uploadTaskState.value, isA<UploadTaskStateChecking>());
      answers[paths[0]]!.add(const ImageClean());
      answers[paths[1]]!.add(const ImageRejected(ImageRejection.violence));
      await refused;
      await pumpEventQueue();
      expect(state.uploadTaskState.value, isA<UploadTaskStateRejected>());
      expect(transport.deleted, containsAll(paths));
      expect(state.imageFiles.value, hasLength(2), reason: 'the picks stay, so one can be swapped');
    });
  }

  test('cancelled while an eager upload still runs: the submit saves nothing unchecked', () async {
    final state = MultiImageUploadState(deps: deps(), verdicts: source);
    addTearDown(state.dispose);
    state
      ..addImageFileEager(XFile('a.jpg'), ImageType.photo)
      ..addImageFileEager(XFile('b.jpg'), ImageType.photo);
    await pumpEventQueue();
    transport.mains.first.complete();
    await pumpEventQueue();
    var saves = 0;
    final run = state.startUploadTaskFromEager(ImageType.photo, onComplete: (_) async => saves++);
    await pumpEventQueue();
    // The second lands in the same turn as the cancel.
    transport.mains.last.complete();
    state.cancelUpload();
    await run.catchError((_) {});
    expect(saves, 0);
  });

  test('several at once, all clean: saved once in picker order', () async {
    final state = MultiImageUploadState(deps: deps(), verdicts: source);
    addTearDown(state.dispose);
    state
      ..addImageFile(XFile('a.jpg'))
      ..addImageFile(XFile('b.jpg'));
    final saved = <List<String>>[];
    final run = state.startUploadTask(
      ImageType.photo,
      onComplete: (images) async => saved.add([for (final i in images) i.fullPath]),
    );
    await pumpEventQueue();
    final paths = [for (final h in transport.mains) h.fullPath];
    for (final h in transport.mains.reversed) {
      h.complete();
    }
    await pumpEventQueue();
    for (final a in answers.values) {
      a.add(const ImageClean());
    }
    await run;
    expect(saved, [paths]);
  });
}
