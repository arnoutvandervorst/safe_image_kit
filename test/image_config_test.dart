import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:safe_image_kit/safe_image_kit.dart';
import 'package:safe_image_kit/testing.dart';

import 'support.dart';

void main() {
  late FakeUploadTransport transport;
  ImageUploadDeps deps({bool readable = true}) => ImageUploadDeps(
    transport: transport,
    uid: () => 'u1',
    scrub: (_) async => readable
        ? ScrubbedImage(bytes: Uint8List(10), contentType: 'image/jpeg', thumbnailBytes: Uint8List(2))
        : null,
    onStalled: () {},
  );

  setUp(() => transport = FakeUploadTransport());
  tearDown(() => transport.closeAll());

  test('by default a photo that cannot be read is refused: its location would leave the device', () async {
    final state = SingleImageUploadState(deps: deps(readable: false), config: const ImageUploadConfig())
      ..setImageFile(XFile('a.heic'));
    addTearDown(state.dispose);
    await expectLater(
      state.startUploadTask(ImageType.avatar, onComplete: (_) async => fail('nothing to save')),
      throwsA(isA<UndecodableImageException>()),
    );
    expect(transport.handles, isEmpty);
    expect(state.uploadTaskState.value, isA<UploadTaskStateError>());
  });

  test('several at once: the unreadable one is named, also when it was uploaded eagerly', () async {
    final state = MultiImageUploadState(deps: deps(readable: false), config: const ImageUploadConfig());
    addTearDown(state.dispose);
    state.addImageFileEager(XFile('a.heic'), ImageType.photo);
    await pumpEventQueue();
    await expectLater(
      state.startUploadTaskFromEager(ImageType.photo, onComplete: (_) async => fail('nothing to save')),
      throwsA(isA<UndecodableImageException>()),
    );
    expect(transport.handles, isEmpty);
  });

  test('thumbnail: false uploads one file; path decides where', () async {
    final state = SingleImageUploadState(
      deps: deps(),
      config: ImageUploadConfig(thumbnail: false, path: (type, uid, name) => 'photos/$uid/$type-$name'),
    )..setImageFile(XFile('a.jpg'));
    addTearDown(state.dispose);
    UploadedImage? result;
    final run = state.startUploadTask(ImageType.avatar, onComplete: (image) async => result = image);
    await pumpEventQueue();
    expect(transport.handles.single.fullPath, startsWith('photos/u1/AVATAR-'));
    transport.handles.single.complete();
    await run;
    expect(result!.thumbnailUrl, '');
  });
}
