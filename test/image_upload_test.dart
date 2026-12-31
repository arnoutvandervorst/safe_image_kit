import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';
import 'package:safe_image_kit/safe_image_kit.dart';
import 'package:safe_image_kit/testing.dart';

import 'support.dart';

/// The upload state machine against a scripted transport: the scenarios a
/// phone produces — slow, stalled, cancelled mid-flight, failed after one
/// image landed, disposed while running — and the eager two-image path the
/// composer runs.
void main() {
  ScrubbedImage scrubbed({bool thumb = true}) => ScrubbedImage(
    bytes: Uint8List(1000),
    contentType: 'image/jpeg',
    thumbnailBytes: thumb ? Uint8List(100) : null,
    dominantColorHex: 'abcdef',
  );

  late FakeUploadTransport transport;
  late int stalls;

  ImageUploadDeps deps({String? uid = 'u1', ScrubbedImage? Function()? scrub}) => ImageUploadDeps(
    transport: transport,
    uid: () => uid,
    scrub: (_) async => scrub == null ? scrubbed() : scrub(),
    onStalled: () => stalls++,
  );

  setUp(() {
    transport = FakeUploadTransport();
    stalls = 0;
  });

  tearDown(() => transport.closeAll());

  Future<void> settle() => pumpEventQueue();

  group('SingleImageUploadState', () {
    test('happy path: progress, complete, UploadedImage with url + thumbnail + colour', () async {
      final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
      addTearDown(state.dispose);
      final seen = <UploadTaskState>[];
      final stop = state.uploadTaskState.subscribe(seen.add);
      addTearDown(stop);
      UploadedImage? result;

      final run = state.startUploadTask(ImageType.photo, onComplete: (image) async => result = image);
      await settle();

      expect(transport.mains.single.fullPath, matches(RegExp(r'^images/PHOTO/u1/[0-9a-f-]{36}$')));
      expect(transport.contentTypes.values, everyElement('image/jpeg'));
      expect(transport.maxRetryTime, kUploadMaxRetryTime);

      final main = transport.mains.single;
      main.zeroByteTick(); // SDK quirk: must not be treated as progress
      main.progress(250);
      main.progress(750);
      await settle();
      expect(seen.whereType<UploadTaskStateRunning>().map((s) => s.progress), [0.25, 0.75]);

      transport.thumbs.single.complete();
      main.complete();
      await run;

      expect(result!.url, 'https://fake/${main.fullPath}');
      expect(result!.thumbnailUrl, 'https://fake/${main.fullPath}_thumb');
      expect(result!.thumbnailFullPath, '${main.fullPath}_thumb');
      expect(result!.dominantColorHex, 'abcdef');
      expect(seen.last, isA<UploadTaskStateReady>(), reason: 'complete then cleanup → ready for the next pick');
      expect(seen.whereType<UploadTaskStateComplete>(), hasLength(1));
    });

    test('a failed thumbnail is non-fatal: no thumbnailUrl, upload still completes', () async {
      final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
      addTearDown(state.dispose);
      UploadedImage? result;
      final run = state.startUploadTask(ImageType.avatar, onComplete: (image) async => result = image);
      await settle();
      transport.thumbs.single.fail();
      transport.mains.single.complete();
      await run;
      expect(result!.url, isNotEmpty);
      expect(result!.thumbnailUrl, '');
      expect(result!.thumbnailFullPath, '');
    });

    test('scrub failure uploads the original file, no thumbnail', () async {
      final state = SingleImageUploadState(deps: deps(scrub: () => null))..setImageFile(XFile('/tmp/orig.heic'));
      addTearDown(state.dispose);
      final run = state.startUploadTask(ImageType.photo, onComplete: (_) async {});
      await settle();
      expect(transport.fileUploads.values, ['/tmp/orig.heic']);
      expect(transport.thumbs, isEmpty);
      transport.mains.single.complete();
      await run;
    });

    test('no signed-in user → StateError before anything is uploaded', () async {
      final state = SingleImageUploadState(deps: deps(uid: null))..setImageFile(XFile('a.jpg'));
      addTearDown(state.dispose);
      await expectLater(state.startUploadTask(ImageType.photo, onComplete: (_) async {}), throwsStateError);
      expect(transport.handles, isEmpty);
      expect(state.uploadTaskState.value, isA<UploadTaskStateError>());
    });

    test('slow network: no bytes for 8s → stalled (+ degraded once); a byte delta recovers; pause disarms', () {
      fakeAsync((async) {
        final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
        state.startUploadTask(ImageType.photo, onComplete: (_) async {});
        async.flushMicrotasks();
        final main = transport.mains.single;

        main.progress(100);
        async.flushMicrotasks();
        expect(state.uploadTaskState.value, isA<UploadTaskStateRunning>());

        async.elapse(kUploadStallAfter - const Duration(seconds: 1));
        expect(state.uploadTaskState.value, isA<UploadTaskStateRunning>(), reason: 'not yet');
        async.elapse(const Duration(seconds: 1));
        expect(state.uploadTaskState.value, isA<UploadTaskStateStalled>());
        expect((state.uploadTaskState.value as UploadTaskStateStalled).progress, 0.1);
        expect(stalls, 1);

        //* A repeated snapshot with the SAME byte count must not re-arm.
        main.progress(100);
        async.flushMicrotasks();
        async.elapse(kUploadStallAfter);
        expect(stalls, 1);

        main.progress(300);
        async.flushMicrotasks();
        expect(state.uploadTaskState.value, isA<UploadTaskStateRunning>());

        main.pause(300);
        async.flushMicrotasks();
        expect(state.uploadTaskState.value, isA<UploadTaskStatePaused>());
        async.elapse(kUploadStallAfter * 2);
        expect(stalls, 1, reason: 'paused is not stalled');

        transport.thumbs.single.complete();
        main.complete();
        async.flushMicrotasks();
        async.elapse(kUploadStallAfter * 2);
        expect(stalls, 1, reason: 'a terminal state cancels the watchdog');
        state.dispose();
      });
    });

    test('cancelled mid-flight: handles cancelled, landed blobs deleted, state canceled', () async {
      final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
      addTearDown(state.dispose);
      final run = state.startUploadTask(ImageType.photo, onComplete: (_) async {});
      await settle();
      final main = transport.mains.single;
      main.progress(400);
      await settle();

      state.cancelUpload();
      await settle();
      await run;

      expect(main.cancelled, isTrue);
      expect(transport.thumbs.single.cancelled, isTrue);
      expect(state.uploadTaskState.value, isA<UploadTaskStateCanceled>());
    });

    test('cancel with nothing in flight does not flash a state (reset after a save)', () async {
      final state = SingleImageUploadState(deps: deps());
      addTearDown(state.dispose);
      final seen = <UploadTaskState>[];
      final stop = state.uploadTaskState.subscribe(seen.add);
      addTearDown(stop);
      state.cancelUpload();
      expect(seen, hasLength(1), reason: 'only the initial value');
      expect(seen.single, isA<UploadTaskStateReady>());
    });

    test('a transport error → error state, and the batch\'s landed blobs are deleted', () async {
      final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
      addTearDown(state.dispose);
      final run = state.startUploadTask(ImageType.photo, onComplete: (_) async {});
      await settle();
      transport.mains.single.fail();
      await expectLater(run, throwsStateError);
      expect(state.uploadTaskState.value, isA<UploadTaskStateError>());
      expect(transport.thumbs.single.cancelled, isTrue, reason: 'in-flight companion cancelled');
    });

    test('a failing onComplete (e.g. the doc write) deletes the just-uploaded blobs', () async {
      final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
      addTearDown(state.dispose);
      final run = state.startUploadTask(ImageType.photo, onComplete: (_) async => throw StateError('firestore down'));
      await settle();
      final main = transport.mains.single;
      transport.thumbs.single.complete();
      main.complete();
      await expectLater(run, throwsStateError);
      await settle();
      expect(state.uploadTaskState.value, isA<UploadTaskStateError>());
      expect(transport.deleted, containsAll([main.fullPath, '${main.fullPath}_thumb']));
    });

    test('a failing onComplete surfaces its own error, not "Image upload failed"', () async {
      final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
      addTearDown(state.dispose);
      final run = state.startUploadTask(ImageType.avatar, onComplete: (_) async => throw const FormatException('denied'));
      await settle();
      transport.thumbs.single.complete();
      transport.mains.single.complete();
      await expectLater(run, throwsFormatException);
    });

    test('disposed mid-flight: later snapshots write nothing, no throw', () async {
      final state = SingleImageUploadState(deps: deps())..setImageFile(XFile('a.jpg'));
      final run = state.startUploadTask(ImageType.photo, onComplete: (_) async {});
      await settle();
      final main = transport.mains.single;
      main.progress(100);
      await settle();
      state.dispose();
      main.progress(900);
      main.complete();
      await settle();
      await run;
      expect(state.isDisposed, isTrue);
    });
  });

  group('MultiImageUploadState — the comparison composer (two eager uploads)', () {
    test('picking starts the upload immediately; removing cancels it; a landed one is deleted', () async {
      final state = MultiImageUploadState(deps: deps());
      addTearDown(state.dispose);
      final fileA = XFile('a.jpg');
      final fileB = XFile('b.jpg');
      state.addImageFileEager(fileA, ImageType.photo);
      await settle();
      expect(transport.mains, hasLength(1));

      state.addImageFileEager(fileB, ImageType.photo);
      await settle();
      final b = transport.mains[1];
      transport.thumbs[1].complete();
      b.complete();
      await settle();

      state.removeImageFileEager(fileB);
      await settle();
      expect(transport.deleted, containsAll([b.fullPath, '${b.fullPath}_thumb']), reason: 'no orphan for a dropped draft');

      state.removeImageFileEager(fileA);
      expect(transport.mains[0].cancelled, isTrue);
      expect(state.imageFiles.value, isEmpty);
    });

    test('a crop result replaces the draft: old upload discarded, new one started, order kept', () async {
      final state = MultiImageUploadState(deps: deps());
      addTearDown(state.dispose);
      final fileA = XFile('a.jpg');
      state.addImageFileEager(fileA, ImageType.photo);
      state.addImageFileEager(XFile('b.jpg'), ImageType.photo);
      await settle();
      final oldA = transport.mains[0];

      state.replaceImageFileEager(fileA, _cropped('a_cropped.jpg'), ImageType.photo);
      await settle();

      expect(oldA.cancelled, isTrue);
      expect(transport.mains, hasLength(3));
      expect(state.imageFiles.value.map((f) => f.path), ['a_cropped.jpg', 'b.jpg']);
    });

    test('submit awaits the two uploads in picker order and hands them over together', () async {
      final state = MultiImageUploadState(deps: deps());
      addTearDown(state.dispose);
      state.addImageFileEager(XFile('a.jpg'), ImageType.photo);
      state.addImageFileEager(XFile('b.jpg'), ImageType.photo);
      await settle();
      List<UploadedImage>? result;
      final run = state.startUploadTaskFromEager(ImageType.photo, onComplete: (images) async => result = images);
      await settle();
      expect(state.uploadTaskState.value, isA<UploadTaskStateRunning>());

      //* Second finishes first — the result must still be [a, b].
      transport.thumbs[1].complete();
      transport.mains[1].complete();
      await settle();
      expect(result, isNull, reason: 'still waiting on the first');
      transport.thumbs[0].complete();
      transport.mains[0].complete();
      await run;

      expect(result!.map((i) => i.fullPath), [transport.mains[0].fullPath, transport.mains[1].fullPath]);
      expect(state.uploadTaskState.value, isA<UploadTaskStateReady>());
    });

    test('an eager upload that failed is retried once on submit', () async {
      final state = MultiImageUploadState(deps: deps());
      addTearDown(state.dispose);
      state.addImageFileEager(XFile('a.jpg'), ImageType.photo);
      await settle();
      transport.mains[0].fail();
      await settle();

      final run = state.startUploadTaskFromEager(ImageType.photo, onComplete: (_) async {});
      await settle();
      expect(transport.mains, hasLength(2), reason: 'one retry');
      transport.thumbs[1].complete();
      transport.mains[1].complete();
      await run;
      expect(state.uploadTaskState.value, isA<UploadTaskStateReady>());
    });

    test('a retry that fails too → error, the other image\'s landed blob is deleted, submit throws', () async {
      final state = MultiImageUploadState(deps: deps());
      addTearDown(state.dispose);
      state.addImageFileEager(XFile('a.jpg'), ImageType.photo);
      state.addImageFileEager(XFile('b.jpg'), ImageType.photo);
      await settle();
      transport.thumbs[0].complete();
      transport.mains[0].complete();
      transport.mains[1].fail();
      await settle();

      final run = state.startUploadTaskFromEager(ImageType.photo, onComplete: (_) async {});
      await settle();
      transport.mains[2].fail(); // the retry of b
      await expectLater(run, throwsException);
      expect(state.uploadTaskState.value, isA<UploadTaskStateError>());
      expect(transport.deleted, contains(transport.mains[0].fullPath), reason: 'a half-posted pair leaks nothing');
    });

    test('bookkeeping is cleared BEFORE onComplete, so a cancel inside the callback deletes nothing', () async {
      final state = MultiImageUploadState(deps: deps());
      addTearDown(state.dispose);
      state.addImageFileEager(XFile('a.jpg'), ImageType.photo);
      await settle();
      transport.thumbs[0].complete();
      transport.mains[0].complete();
      await settle();

      await state.startUploadTaskFromEager(ImageType.photo, onComplete: (_) async {
        //* SnapCreateState.reset() → cancelUpload() runs here in production.
        state.cancelUpload();
      });
      await settle();
      expect(transport.deleted, isEmpty, reason: 'the blobs now belong to the saved document');
    });

    test('onComplete throwing before keepUploaded (e.g. the document refused) deletes the handed-over blobs', () async {
      final state = MultiImageUploadState(deps: deps());
      addTearDown(state.dispose);
      state.addImageFileEager(XFile('a.jpg'), ImageType.photo);
      await settle();
      transport.thumbs[0].complete();
      transport.mains[0].complete();
      await settle();

      final run = state.startUploadTaskFromEager(ImageType.photo, onComplete: (_) async => throw StateError('denied'));
      await expectLater(run, throwsStateError);
      await settle();
      expect(transport.deleted, containsAll([transport.mains[0].fullPath, '${transport.mains[0].fullPath}_thumb']));
    });

    test('keepUploaded after the document write: a later throw deletes nothing', () async {
      final state = MultiImageUploadState(deps: deps());
      addTearDown(state.dispose);
      state.addImageFileEager(XFile('a.jpg'), ImageType.photo);
      await settle();
      transport.thumbs[0].complete();
      transport.mains[0].complete();
      await settle();

      final run = state.startUploadTaskFromEager(ImageType.photo, onComplete: (_) async {
        state.keepUploaded();
        throw StateError('message refused');
      });
      await expectLater(run, throwsStateError);
      await settle();
      expect(transport.deleted, isEmpty);
    });

    test('overall progress across two uploads is (completed + fraction) / 2', () {
      final state = MultiImageUploadState(deps: deps());
      addTearDown(state.dispose);
      const half = UploadSnapshot(phase: UploadPhase.running, bytesTransferred: 500, totalBytes: 1000);
      const unknownTotal = UploadSnapshot(phase: UploadPhase.running, bytesTransferred: 10, totalBytes: 0);
      expect(state.overallProgress(half, completedUploads: 0, totalUploads: 2), 0.25);
      expect(state.overallProgress(half, completedUploads: 1, totalUploads: 2), 0.75);
      expect(state.overallProgress(half, completedUploads: 0, totalUploads: 0), 0);
      expect(state.snapshotProgress(unknownTotal), 0);
    });

    test('imageFiles bookkeeping: add / replace / remove / clear keep order; replacing an unknown file is a no-op', () {
      final state = MultiImageUploadState(deps: deps());
      addTearDown(state.dispose);
      final fileA = XFile('a.jpg');
      final fileB = XFile('b.jpg');
      state.addImageFile(fileA);
      state.addImageFile(fileB);
      state.replaceImageFile(fileA, _cropped('a2.jpg'));
      expect(state.imageFiles.value.map((f) => f.path), ['a2.jpg', 'b.jpg']);
      state.replaceImageFile(XFile('zzz.jpg'), _cropped('never.jpg'));
      expect(state.imageFiles.value.map((f) => f.path), ['a2.jpg', 'b.jpg']);
      state.removeImageFile(fileB);
      expect(state.imageFiles.value.map((f) => f.path), ['a2.jpg']);
      state.clearImageFiles();
      expect(state.imageFiles.value, isEmpty);
    });
  });
}

CroppedFile _cropped(String path) => CroppedFile(path);
