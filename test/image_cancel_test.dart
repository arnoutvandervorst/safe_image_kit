import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:safe_image_kit/safe_image_kit.dart';
import 'package:safe_image_kit/testing.dart';

import 'support.dart';

/// Cancelling or closing before the bytes are on their way, and mid-submit.
void main() {
  late FakeUploadTransport transport;
  late Completer<void> scrubbing;

  ImageUploadDeps deps() => ImageUploadDeps(
    transport: transport,
    uid: () => 'u1',
    scrub: (_) async {
      await scrubbing.future;
      return ScrubbedImage(bytes: Uint8List(10), contentType: 'image/jpeg');
    },
    onStalled: () {},
  );

  setUp(() {
    transport = FakeUploadTransport();
    scrubbing = Completer<void>();
  });
  tearDown(() => transport.closeAll());

  for (final close in [false, true]) {
    final what = close ? 'closed' : 'cancelled';

    test('single, $what while the metadata is being removed: nothing uploaded', () async {
      final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
      final run = state.startUploadTask(ImageType.photo, onComplete: (_) async => fail('must not save'));
      await pumpEventQueue();
      close ? state.dispose() : state.cancelUpload();
      scrubbing.complete();
      await run.timeout(const Duration(seconds: 1));
      expect(transport.handles, isEmpty);
      if (!close) state.dispose();
    });

    test('several, $what while the metadata is being removed: nothing uploaded, no bar left running', () async {
      final state = MultiImageUploadState(deps: deps())
        ..addImageFile(XFile('a.jpg'))
        ..addImageFile(XFile('b.jpg'));
      final run = state.startUploadTask(ImageType.photo, onComplete: (_) async => fail('must not save'));
      await pumpEventQueue();
      close ? state.dispose() : state.cancelUpload();
      if (!close) expect(state.uploadTaskState.value, isA<UploadTaskStateCanceled>());
      scrubbing.complete();
      await run.timeout(const Duration(seconds: 1));
      expect(transport.handles, isEmpty);
      if (!close) state.dispose();
    });

    test('eager, $what while submitting: no second upload, nothing saved', () async {
      scrubbing.complete();
      final state = MultiImageUploadState(deps: deps())
        ..addImageFileEager(XFile('a.jpg'), ImageType.photo)
        ..addImageFileEager(XFile('b.jpg'), ImageType.photo);
      await pumpEventQueue();
      transport.mains.first.complete();
      await pumpEventQueue();
      final run = state.startUploadTaskFromEager(ImageType.photo, onComplete: (_) async => fail('must not save'));
      await pumpEventQueue();
      state.cancelUpload();
      if (close) state.dispose();
      await run.timeout(const Duration(seconds: 1));
      expect(transport.mains, hasLength(2));
      if (!close) state.dispose();
    });
  }
}
