import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:safe_image_kit/safe_image_kit.dart';
import 'package:safe_image_kit/testing.dart';

import 'support.dart';

/// A cancel, a close or a second tap at an awkward moment: nothing is saved
/// that was cancelled, nothing deleted that was saved, nothing left behind.
class _SlowUrls extends FakeUploadTransport {
  Completer<void>? gate;

  @override
  Future<String> downloadUrl(String fullPath) async {
    await gate?.future;
    return super.downloadUrl(fullPath);
  }
}

void main() {
  late _SlowUrls transport;
  late List<String> logged;
  late int stalls;

  ImageUploadDeps deps({Future<ScrubbedImage?> Function(XFile file)? scrub}) => ImageUploadDeps(
    transport: transport,
    uid: () => 'u1',
    scrub: scrub ?? (_) async => ScrubbedImage(bytes: Uint8List(1000), contentType: 'image/jpeg'),
    onStalled: () => stalls++,
    onError: (message, _, _) => logged.add(message),
  );

  setUp(() {
    transport = _SlowUrls();
    logged = [];
    stalls = 0;
  });
  tearDown(() => transport.closeAll());

  Future<void> settle() => pumpEventQueue();

  for (final close in [false, true]) {
    final what = close ? 'closed' : 'cancelled';

    test('$what while the url is fetched, without a check: not saved, file gone', () async {
      transport.gate = Completer();
      final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
      final run = state.startUploadTask(ImageType.photo, onComplete: (_) async => fail('must not save'));
      await settle();
      transport.mains.single.complete();
      await settle();
      close ? state.dispose() : state.cancelUpload();
      transport.gate!.complete();
      await settle();
      await run.timeout(const Duration(seconds: 1));
      expect(transport.deleted, [transport.mains.single.fullPath]);
      expect(logged, isEmpty);
      if (!close) {
        expect(state.uploadTaskState.value, isA<UploadTaskStateCanceled>());
        state.dispose();
      }
    });

    test('several, $what while the last url is fetched: not saved, all files gone', () async {
      final state = MultiImageUploadState(deps: deps())
        ..addImageFile(XFile('a.jpg'))
        ..addImageFile(XFile('b.jpg'));
      final run = state.startUploadTask(ImageType.photo, onComplete: (_) async => fail('must not save'));
      await settle();
      transport.mains[0].complete();
      await settle();
      transport.gate = Completer();
      transport.mains[1].complete();
      await settle();
      close ? state.dispose() : state.cancelUpload();
      transport.gate!.complete();
      await settle();
      await run.timeout(const Duration(seconds: 1));
      expect(transport.deleted, unorderedEquals([for (final main in transport.mains) main.fullPath]));
      if (!close) state.dispose();
    });

    test('$what while the app saves: the saved file stays', () async {
      final saving = Completer<void>();
      final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
      final run = state.startUploadTask(ImageType.photo, onComplete: (_) => saving.future);
      await settle();
      transport.mains.single.complete();
      await settle();
      close ? state.dispose() : state.cancelUpload();
      saving.complete();
      await run.timeout(const Duration(seconds: 1));
      await settle();
      expect(transport.deleted, isEmpty);
      if (!close) {
        expect(state.uploadTaskState.value, isA<UploadTaskStateReady>());
        state.dispose();
      }
    });

    test('several, $what while the app saves: the saved files stay', () async {
      final saving = Completer<void>();
      final state = MultiImageUploadState(deps: deps())
        ..addImageFile(XFile('a.jpg'))
        ..addImageFile(XFile('b.jpg'));
      final run = state.startUploadTask(ImageType.photo, onComplete: (_) => saving.future);
      await settle();
      for (final main in transport.mains) {
        main.complete();
      }
      await settle();
      close ? state.dispose() : state.cancelUpload();
      saving.complete();
      await run.timeout(const Duration(seconds: 1));
      await settle();
      expect(transport.deleted, isEmpty);
      if (!close) state.dispose();
    });
  }

  test('closing stops a running upload', () async {
    final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
    final run = state.startUploadTask(ImageType.photo, onComplete: (_) async => fail('must not save'));
    await settle();
    transport.mains.single.progress(100);
    await settle();
    state.dispose();
    await run.timeout(const Duration(seconds: 1));
    expect(transport.mains.single.cancelled, isTrue);
  });

  test('closing deletes a photo that was uploaded ahead and never saved', () async {
    final state = MultiImageUploadState(deps: deps())..addImageFileEager(XFile('a.jpg'), ImageType.photo);
    await settle();
    transport.mains.single.complete();
    await settle();
    state.dispose();
    await settle();
    expect(transport.deleted, [transport.mains.single.fullPath]);
  });

  test('several, one cannot be read: the one that landed is deleted', () async {
    final b = Completer<ScrubbedImage?>();
    final state = MultiImageUploadState(
      deps: deps(
        scrub: (file) async => file.path == 'b.jpg' ? b.future : ScrubbedImage(bytes: Uint8List(1000), contentType: 'image/jpeg'),
      ),
      config: const ImageUploadConfig(),
    )
      ..addImageFile(XFile('a.jpg'))
      ..addImageFile(XFile('b.jpg'));
    addTearDown(state.dispose);
    final run = state.startUploadTask(ImageType.photo, onComplete: (_) async => fail('must not save'));
    final refused = expectLater(run, throwsA(isA<UndecodableImageException>()));
    await settle();
    transport.mains.single.complete();
    await settle();
    b.complete(null);
    await refused;
    await settle();
    expect(transport.deleted, [transport.mains.single.fullPath]);
  });

  test('no url for an uploaded photo: error, and the file is deleted', () async {
    final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
    addTearDown(state.dispose);
    final run = state.startUploadTask(ImageType.photo, onComplete: (_) async => fail('must not save'));
    final failed = expectLater(run, throwsStateError);
    await settle();
    final main = transport.mains.single;
    transport.failDownloadUrlFor.add(main.fullPath);
    main.complete();
    await failed;
    await settle();
    expect(transport.deleted, [main.fullPath]);
  });

  test('a cancel also stops the stall watch', () {
    fakeAsync((async) {
      final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
      state.startUploadTask(ImageType.photo, onComplete: (_) async {});
      async.flushMicrotasks();
      transport.mains.single.progress(100);
      async.flushMicrotasks();
      state.cancelUpload();
      state.setRunning(0);
      async.elapse(const Duration(seconds: 9));
      expect(stalls, 0);
      expect(state.uploadTaskState.value, isA<UploadTaskStateRunning>());
      state.dispose();
    });
  });

  test('two uploads at once: the bar adds them up and never goes back', () async {
    final state = MultiImageUploadState(deps: deps())
      ..addImageFile(XFile('a.jpg'))
      ..addImageFile(XFile('b.jpg'));
    addTearDown(state.dispose);
    final seen = <double>[];
    addTearDown(state.uploadTaskState.subscribe((value) {
      if (value is UploadTaskStateRunning) seen.add(value.progress);
    }));
    final run = state.startUploadTask(ImageType.photo, onComplete: (_) async {});
    await settle();
    final [a, b] = transport.mains;
    for (final tick in [() => a.progress(900), () => b.progress(100), a.complete, () => b.progress(200)]) {
      tick();
      await settle();
    }
    expect(seen, [0, 0.45, 0.5, 0.6]);
    b.complete();
    await run;
  });

  test('a double tap on submit saves once, and both calls wait for it', () async {
    final state = MultiImageUploadState(deps: deps())..addImageFileEager(XFile('a.jpg'), ImageType.photo);
    addTearDown(state.dispose);
    await settle();
    var saves = 0;
    final taps = [
      for (var i = 0; i < 2; i++) state.startUploadTaskFromEager(ImageType.photo, onComplete: (_) async => saves++),
    ];
    await settle();
    transport.mains.single.complete();
    await Future.wait(taps);
    expect(saves, 1);
    expect(transport.deleted, isEmpty);
  });

  test('a new upload while the previous one is being saved: both are saved', () async {
    final first = Completer<void>();
    final saved = <String>[];
    final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
    addTearDown(state.dispose);
    final runA = state.startUploadTask(ImageType.photo, onComplete: (_) async {
      await first.future;
      saved.add('a');
    });
    await settle();
    transport.mains[0].complete();
    await settle();
    final runB = state.startUploadTask(ImageType.photo, onComplete: (_) async => saved.add('b'));
    await settle();
    first.complete();
    await runA.timeout(const Duration(seconds: 1));
    transport.mains[1].complete();
    await runB.timeout(const Duration(seconds: 1));
    expect(saved, ['a', 'b']);
    expect(transport.deleted, isEmpty);
  });

  test('an upload ahead that failed and is retried leaves no thumbnail behind', () async {
    final state = MultiImageUploadState(
      deps: deps(
        scrub: (_) async => ScrubbedImage(bytes: Uint8List(1000), contentType: 'image/jpeg', thumbnailBytes: Uint8List(10)),
      ),
    )..addImageFileEager(XFile('a.jpg'), ImageType.photo);
    addTearDown(state.dispose);
    await settle();
    transport.thumbs.first.complete();
    transport.mains.first.fail();
    await settle();
    final run = state.startUploadTaskFromEager(ImageType.photo, onComplete: (_) async {});
    await settle();
    transport.thumbs.last.complete();
    transport.mains.last.complete();
    await run;
    await settle();
    expect(transport.deleted, [transport.thumbs.first.fullPath]);
  });

  test('removing a photo that is still uploading is no error', () async {
    final photo = XFile('a.jpg');
    final state = MultiImageUploadState(deps: deps())..addImageFileEager(photo, ImageType.photo);
    addTearDown(state.dispose);
    await settle();
    state.removeImageFileEager(photo);
    await settle();
    expect(transport.mains.single.cancelled, isTrue);
    expect(logged, isEmpty);
  });
}
