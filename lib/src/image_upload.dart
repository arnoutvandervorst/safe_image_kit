import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';
import 'package:safe_image_kit/src/image_scrub.dart';
import 'package:safe_image_kit/src/image_verdict.dart';
import 'package:safe_image_kit/src/upload_state.dart';
import 'package:safe_image_kit/src/upload_transport.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:uuid/uuid.dart';

/// One uploaded photo, in the kit's terms; `toImage` makes it the app's model.
class UploadedImage {
  final String fullPath;
  final String url;
  final String thumbnailFullPath;
  final String thumbnailUrl;

  /// Average colour as `RRGGBB` hex; empty when unknown.
  final String dominantColorHex;

  const UploadedImage({
    required this.fullPath,
    required this.url,
    this.thumbnailFullPath = '',
    this.thumbnailUrl = '',
    this.dominantColorHex = '',
  });
}

/// What to do with a photo that cannot be decoded, so its metadata (GPS)
/// cannot be removed.
enum UndecodableImage { refuse, uploadOriginal }

/// Thrown when [UndecodableImage.refuse] stops a photo before the upload.
class UndecodableImageException implements Exception {
  final String path;

  const UndecodableImageException(this.path);

  @override
  String toString() => 'UndecodableImageException($path)';
}

String _defaultPath(String type, String uid, String name) => 'images/$type/$uid/$name';

class ImageUploadConfig {
  /// Where a photo goes. Keep the uid in it: storage rules read the owner
  /// from the path.
  final String Function(String type, String uid, String name) path;

  /// Also upload a ~384 px copy at `<path>_thumb`.
  final bool thumbnail;
  final UndecodableImage onUndecodable;

  const ImageUploadConfig({
    this.path = _defaultPath,
    this.thumbnail = true,
    this.onUndecodable = UndecodableImage.refuse,
  });
}

/// How long a submit waits for the safety check before it goes on.
const kVerdictTimeout = Duration(seconds: 10);

class _UploadRecord {
  final UploadHandle task;
  final String fullPath;

  //* Thumbnail companion upload (~384px JPEG from the EXIF-scrub decode).
  //* Null when scrubbing failed — the image then has no thumbnail and
  //* consumers fall back to the full url.
  final UploadHandle? thumbTask;
  final String thumbFullPath;

  //* Average color from the same decode (RRGGBB hex, empty when unavailable).
  final String dominantColorHex;

  UploadedImage? uploaded;
  _UploadRecord({
    required this.task,
    required this.fullPath,
    this.thumbTask,
    this.thumbFullPath = '',
    this.dominantColorHex = '',
  });
}

//* No byte movement for this long while "running" = the network stalled and
//* Storage is retrying under the hood. Surface it instead of a frozen bar.
const kUploadStallAfter = Duration(seconds: 8);

//* Storage's default silent retry budget is ~10 minutes; in a dead spot that
//* is 10 minutes of a bar that looks hung. Fail to the explicit error state
//* (with its retry affordance) after this instead.
const kUploadMaxRetryTime = Duration(minutes: 2);

/// The collaborators an upload state needs from the outside world. The
/// no-arg constructors wire Firebase; tests inject fakes and a fake clock.
class ImageUploadDeps {
  final ImageUploadTransport transport;
  final String? Function() uid;
  final Future<ScrubbedImage?> Function(XFile file) scrub;
  final void Function() onStalled;

  /// The app's log.
  final void Function(String message, Object error, StackTrace? stack) onError;

  const ImageUploadDeps({
    required this.transport,
    required this.uid,
    required this.scrub,
    required this.onStalled,
    this.onError = _printError,
  });

  factory ImageUploadDeps.firebase({
    void Function()? onStalled,
    void Function(String message, Object error, StackTrace? stack) onError = _printError,
  }) => ImageUploadDeps(
    transport: const FirebaseImageUploadTransport(),
    uid: () => FirebaseAuth.instance.currentUser?.uid,
    scrub: (file) => scrubImage(file, onError: onError),
    onStalled: onStalled ?? () {},
    onError: onError,
  );

  static void _printError(String message, Object error, StackTrace? stack) => debugPrint('$message: $error');
}

abstract class _BaseImageUpload<T, K extends Object> {
  final ImageUploadDeps _deps;
  final ImageUploadConfig _config;
  final T Function(UploadedImage image) _toImage;
  final String Function(K type) _typeName;

  //* Null = the app does not wait: saved as soon as it is uploaded.
  final VerdictSource? _verdicts;
  final Duration _verdictTimeout;

  //* The waits in progress; completed with null when the batch stops.
  final Set<Completer<ImageVerdict?>> _waits = {};

  final Signal<UploadTaskState> _uploadState = Signal<UploadTaskState>(const UploadTaskStateReady());
  final List<StreamSubscription<UploadSnapshot>> _subscriptions = [];
  final List<_UploadRecord> _records = [];
  bool _isDisposed = false;

  //* Counts cancels and the dispose. A run that sees another number after an
  //* await was stopped meanwhile, also when no record existed yet.
  int _stops = 0;

  //* Blobs handed to an eager submit's onComplete before its document is
  //* written; deleted if onComplete throws first.
  List<UploadedImage> _handedOver = const [];

  //* The awaited batch (`startUploadTask`). Settled by the terminal snapshot
  //* in the happy path — and by [cleanup] otherwise: cancelUpload() and
  //* dispose() cancel the subscriptions BEFORE the transport's `canceled`
  //* event is delivered, so without this the caller's await hung forever.
  Completer<void>? _batch;

  Completer<void> _beginBatch() {
    _saveError = null;
    return _batch = Completer<void>();
  }

  //* What the caller's own save threw after the upload landed (a rules
  //* denial, a refused write): rethrown as it is. It used to surface as
  //* "Image upload failed", which sent the search to the wrong place.
  (Object, StackTrace)? _saveError;

  void _settleBatch() {
    final batch = _batch;
    if (batch != null && !batch.isCompleted) batch.complete();
  }

  Timer? _stallTimer;
  int _lastBytesSeen = -1;

  //* Re-arm the stall watchdog on every byte delta; fire = flip the running
  //* bar to the stalled state at its current progress. Any later delta (or a
  //* terminal state) puts the normal state machine back in charge.
  void _armStallWatchdog(int bytesTransferred, double progress) {
    if (bytesTransferred != _lastBytesSeen) {
      _lastBytesSeen = bytesTransferred;
      _stallTimer?.cancel();
      _stallTimer = Timer(kUploadStallAfter, () {
        if (_isDisposed) return;
        final current = _uploadState.value;
        if (current is UploadTaskStateRunning) {
          _uploadState.value = UploadTaskStateStalled(progress: current.progress);
          _deps.onStalled();
        }
      });
    }
  }

  void _cancelStallWatchdog() {
    _stallTimer?.cancel();
    _stallTimer = null;
    _lastBytesSeen = -1;
  }

  _BaseImageUpload({
    required this._toImage,
    required this._typeName,
    ImageUploadDeps? deps,
    this._config = const ImageUploadConfig(),
    this._verdicts,
    this._verdictTimeout = kVerdictTimeout,
  }) : _deps = deps ?? ImageUploadDeps.firebase();

  Signal<UploadTaskState> get uploadTaskState => _uploadState;
  bool get isDisposed => _isDisposed;

  void throwIfDisposed(String className) {
    if (_isDisposed) {
      throw StateError('$className has been disposed');
    }
  }

  /// Null when the run was stopped while the metadata was being removed.
  Future<_UploadRecord?> _createUploadRecord(XFile file, K type) async {
    final stops = _stops;
    //* Strip EXIF/GPS before upload. Privacy-critical for camera shots: the
    //* `image_picker`/`image_cropper` chain preserves EXIF on some platforms.
    //* Returns scrubbed bytes (re-encoded without EXIF) + the matching MIME
    //* type, or null to signal "couldn't decode — upload the original."
    final scrubbed = await _deps.scrub(file);
    if (stops != _stops) return null;
    if (scrubbed == null && _config.onUndecodable == UndecodableImage.refuse) {
      throw UndecodableImageException(file.path);
    }

    //* The uid segment is the ownership proof in storage.rules: object names
    //* are client-chosen UUIDs and carry no identity.
    final uid = _deps.uid() ?? '';
    if (uid.isEmpty) {
      throw StateError('Cannot upload an image without an authenticated user');
    }

    //* Bound the silent retry budget (default ~10min) so a dead spot ends in
    //* the explicit error state with its retry affordance, not a frozen bar.
    _deps.transport.setMaxRetryTime(kUploadMaxRetryTime);

    final fileName = const Uuid().v7();
    final fullPath = _config.path(_typeName(type), uid, fileName);

    //* `putData` defaults to `application/octet-stream` when no metadata is
    //* supplied — storage.rules that ask for an image then reject the
    //* upload: `contentType.matches('image/.*')`. Always pass an explicit
    //* `image/jpeg|png` for the scrubbed bytes path. `putFile` infers the
    //* content type from the file extension, so the fallback path is fine.
    final UploadHandle task;
    UploadHandle? thumbTask;
    var thumbFullPath = '';
    if (scrubbed != null) {
      task = _deps.transport.putData(fullPath, scrubbed.bytes, contentType: scrubbed.contentType);

      //* Companion thumbnail upload — tiny (~10-20KB), rides the same
      //* connection. Grids/tiles fetch this instead of the full image.
      final thumbnailBytes = _config.thumbnail ? scrubbed.thumbnailBytes : null;
      if (thumbnailBytes != null) {
        thumbFullPath = '${fullPath}_thumb';
        thumbTask = _deps.transport.putData(thumbFullPath, thumbnailBytes, contentType: scrubbed.contentType);
      }
    } else if (kIsWeb) {
      final bytes = await file.readAsBytes();
      if (stops != _stops) return null;
      task = _deps.transport.putData(fullPath, bytes, contentType: file.mimeType ?? 'image/jpeg');
    } else {
      task = _deps.transport.putFile(fullPath, file.path);
    }

    final record = _UploadRecord(
      task: task,
      fullPath: fullPath,
      thumbTask: thumbTask,
      thumbFullPath: thumbFullPath,
      dominantColorHex: scrubbed?.dominantColorHex ?? '',
    );
    _records.add(record);
    return record;
  }

  Future<UploadedImage> _uploadedFromRecord(_UploadRecord record) async {
    final url = await _deps.transport.downloadUrl(record.fullPath);

    //* Thumbnail failure is non-fatal: the image simply has no thumbnailUrl
    //* and every consumer falls back to the full url.
    var thumbnailUrl = '';
    var thumbnailFullPath = '';
    final thumbTask = record.thumbTask;
    if (thumbTask != null) {
      try {
        await thumbTask.done;
        thumbnailUrl = await _deps.transport.downloadUrl(record.thumbFullPath);
        thumbnailFullPath = record.thumbFullPath;
      } catch (error) {
        _deps.onError('Thumbnail upload failed for ${record.thumbFullPath}', error, null);
      }
    }

    return UploadedImage(
      fullPath: record.fullPath,
      url: url,
      thumbnailFullPath: thumbnailFullPath,
      thumbnailUrl: thumbnailUrl,
      dominantColorHex: record.dominantColorHex,
    );
  }

  /// Waits for the safety check on every one of [records] (in picker order).
  /// True = go on and save. False = stopped meanwhile (cancelled, disposed):
  /// save nothing. Throws [ImageRejectedException] for the first refused one.
  Future<bool> _passCheck(List<_UploadRecord> records) async {
    final verdicts = _verdicts;
    if (verdicts == null) return true;
    if (!_isDisposed && records.every(_records.contains)) {
      _uploadState.value = const UploadTaskStateChecking();
      final answers = await Future.wait([for (final r in records) _verdictFor(verdicts, r.fullPath)]);
      if (!answers.contains(null)) {
        for (final (index, answer) in answers.indexed) {
          if (answer is ImageRejected) throw ImageRejectedException(answer.reason, index: index);
        }
        return true;
      }
    }
    //* A cancel or dispose just before the url was known deleted nothing.
    for (final record in records) {
      final uploaded = record.uploaded;
      if (uploaded != null) unawaited(_deleteBlobs(uploaded));
    }
    return false;
  }

  Future<ImageVerdict?> _verdictFor(VerdictSource verdicts, String fullPath) async {
    final wait = Completer<ImageVerdict?>();
    void answer(ImageVerdict verdict) {
      if (!wait.isCompleted) wait.complete(verdict);
    }

    _waits.add(wait);
    final timer = Timer(_verdictTimeout, () => answer(const ImageUnknown()));
    final subscription = verdicts(fullPath).listen(
      (verdict) {
        if (verdict != null) answer(verdict);
      },
      onError: (Object error, StackTrace stack) {
        _deps.onError('Reading the safety check failed for $fullPath', error, stack);
        answer(const ImageUnknown());
      },
      onDone: () => answer(const ImageUnknown()),
    );
    try {
      return await wait.future;
    } finally {
      timer.cancel();
      unawaited(subscription.cancel());
      _waits.remove(wait);
    }
  }

  double snapshotProgress(UploadSnapshot taskSnapshot) {
    if (taskSnapshot.totalBytes <= 0) {
      return 0;
    }

    return taskSnapshot.bytesTransferred / taskSnapshot.totalBytes;
  }

  double overallProgress(UploadSnapshot taskSnapshot, {required int completedUploads, required int totalUploads}) {
    if (totalUploads <= 0) {
      return 0;
    }

    return (completedUploads + snapshotProgress(taskSnapshot)) / totalUploads;
  }

  void applyProgressFromSnapshot(
    UploadSnapshot taskSnapshot, {
    required int completedUploads,
    required int totalUploads,
  }) {
    final progress = overallProgress(taskSnapshot, completedUploads: completedUploads, totalUploads: totalUploads);

    switch (taskSnapshot.phase) {
      case UploadPhase.running:
        setRunning(progress);
        _armStallWatchdog(taskSnapshot.bytesTransferred, progress);
        break;
      case UploadPhase.paused:
        setPaused(progress);
        _cancelStallWatchdog();
        break;
      case UploadPhase.success:
      case UploadPhase.canceled:
      case UploadPhase.error:
        _cancelStallWatchdog();
        break;
    }
  }

  void setReady() {
    _uploadState.value = const UploadTaskStateReady();
  }

  void setRunning(double progress) {
    _uploadState.value = UploadTaskStateRunning(progress: progress);
  }

  void setPaused(double progress) {
    _uploadState.value = UploadTaskStatePaused(progress: progress);
  }

  void setComplete() {
    _uploadState.value = const UploadTaskStateComplete();
  }

  void setCanceled() {
    _uploadState.value = const UploadTaskStateCanceled();
  }

  void setError() {
    _uploadState.value = const UploadTaskStateError();
  }

  /// Call right after the document that references the uploaded images is
  /// written: a later failure in the same callback then deletes nothing, or
  /// that document would point at deleted images.
  void keepUploaded() {
    _records.clear();
    _handedOver = const [];
  }

  //* The listeners settle the batch on failure instead of throwing, so the
  //* caller's await would return normally and a failed save look saved. Cancel
  //* stays silent: the user chose it.
  void throwIfFailed() {
    final saveError = _saveError;
    if (!_isDisposed && saveError != null) Error.throwWithStackTrace(saveError.$1, saveError.$2);
    if (!_isDisposed && _uploadState.value is UploadTaskStateError) {
      throw StateError('Image upload failed');
    }
  }

  void addSubscription(StreamSubscription<UploadSnapshot> subscription) {
    _subscriptions.add(subscription);
  }

  void completeAndCleanup() {
    if (_isDisposed) {
      return;
    }

    setReady();
    cleanup();
  }

  void failAndCleanup([Object? error]) {
    if (_isDisposed) {
      return;
    }

    //* Sweep the orphans, exactly as a user-initiated cancel does: a blob no
    //* document refers to is unreachable and billed forever.
    _cancelAndDeleteOrphans();

    if (error is ImageRejectedException) {
      _uploadState.value = UploadTaskStateRejected(error.reason);
    } else {
      setError();
    }
    cleanup();
  }

  void cancelAndCleanup() {
    if (_isDisposed) {
      return;
    }

    setCanceled();
    cleanup();
  }

  /// Cancels in-flight uploads and deletes any storage blobs whose upload
  /// already completed for this batch. Without the delete pass the cancel
  /// leaves orphaned blobs in `/images/<type>/<uuid>` with no Firestore
  /// reference.
  void cancelUpload() {
    if (_isDisposed) return;
    _stops++;

    //* Nothing in flight and nothing uploaded — avoid flashing a canceled
    //* upload state (reset() after a successful save lands here).
    if (_records.isEmpty) {
      if (_uploadState.value is UploadTaskStateRunning) setCanceled();
      return;
    }

    _cancelAndDeleteOrphans();

    cleanup();
    setCanceled();
  }

  /// Stops in-flight uploads for this batch and deletes any blob that already
  /// landed, so a batch that does not become a Firestore document leaves
  /// nothing behind in storage.
  void _cancelAndDeleteOrphans() {
    final orphanRecords = List<_UploadRecord>.from(_records);

    for (final record in orphanRecords) {
      record.task.cancel();
      record.thumbTask?.cancel();
    }

    for (final record in orphanRecords) {
      if (record.uploaded == null) continue;
      //* Fire-and-forget: the callers run from sync UI paths, so the delete
      //* just needs to dispatch. A missing blob is not an error.
      unawaited(_deleteBlobs(record.uploaded!));
    }
  }

  Future<void> _deleteBlobs(UploadedImage image) async {
    if (image.fullPath.isNotEmpty) await _deps.transport.delete(image.fullPath);
    if (image.thumbnailFullPath.isNotEmpty) await _deps.transport.delete(image.thumbnailFullPath);
  }

  void cleanup() {
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _subscriptions.clear();
    _records.clear();
    for (final wait in _waits.toList()) {
      if (!wait.isCompleted) wait.complete(null);
    }
    _settleBatch();
  }

  void disposeUploadState() {
    if (_isDisposed) return;
    _stops++;

    _cancelStallWatchdog();
    cleanup();
    setReady();
    _isDisposed = true;
    _uploadState.dispose();
  }
}

/// Tracks upload state and selected file lifecycle for a single image flow.
class SingleImageUpload<T, K extends Object> extends _BaseImageUpload<T, K> {
  final Signal<XFile?> imageFile;

  SingleImageUpload({
    required super.toImage,
    required super.typeName,
    super.deps,
    super.config,
    super.verdicts,
    super.verdictTimeout,
  }) : imageFile = Signal<XFile?>(null);

  void setImageFile(XFile value) {
    imageFile.value = value;
  }

  void replaceImageFile(XFile oldValue, CroppedFile newValue) {
    imageFile.value = XFile(newValue.path);
  }

  void clearImageFile() {
    imageFile.value = null;
  }

  /// Starts uploading the selected image and invokes [onComplete] with the stored image metadata.
  Future<void> startUploadTask(K type, {required Future<void> Function(T) onComplete}) async {
    throwIfDisposed('SingleImageUpload');

    final currentImageFile = imageFile.value;

    if (currentImageFile == null) {
      return;
    }

    cancelUpload();

    try {
      final record = await _createUploadRecord(currentImageFile, type);
      if (record == null) return;

      final completer = _beginBatch();
      void completeIfPending() => _settleBatch();

      final subscription = record.task.snapshots.listen(
        (taskSnapshot) async {
          if (isDisposed) {
            completeIfPending();
            return;
          }

          switch (taskSnapshot.phase) {
            case UploadPhase.running:
            case UploadPhase.paused:
              //* The first snapshot Firebase Storage emits often has
              //* `totalBytes == 0` before the metadata stream lands; skip
              //* the progress update on those rather than failing the upload.
              if (taskSnapshot.totalBytes == 0) {
                break;
              }
              applyProgressFromSnapshot(taskSnapshot, completedUploads: 0, totalUploads: 1);
              break;
            case UploadPhase.success:
              try {
                final uploaded = await _uploadedFromRecord(record);
                record.uploaded = uploaded;
                if (!await _passCheck([record])) break;
                setComplete();
                await onComplete(_toImage(uploaded));
                completeAndCleanup();
              } catch (error, stack) {
                _saveError = (error, stack);
                if (error is! ImageRejectedException) {
                  _deps.onError('SingleImageUpload: onComplete failed', error, stack);
                }
                failAndCleanup(error);
              } finally {
                completeIfPending();
              }
              break;
            case UploadPhase.canceled:
              cancelAndCleanup();
              completeIfPending();
              break;
            case UploadPhase.error:
              failAndCleanup();
              completeIfPending();
              break;
          }
        },
        onError: (Object error, StackTrace stack) {
          //* Log the actual error rather than swallowing it.
          _deps.onError(
            'SingleImageUpload: stream error for ${record.fullPath}',
            error,
            stack,
          );
          failAndCleanup();
          completeIfPending();
        },
      );

      addSubscription(subscription);
      await completer.future;
      throwIfFailed();
    } catch (error) {
      failAndCleanup(error);
      rethrow;
    }
  }

  /// Disposes the selected file signal and any in-flight upload state.
  void dispose() {
    disposeUploadState();
    imageFile.dispose();
  }
}

/// Tracks upload state and selected file lifecycle for multi-image flows.
class MultiImageUpload<T, K extends Object> extends _BaseImageUpload<T, K> {
  final Signal<List<XFile>> imageFiles;

  //* Eager per-file uploads (a composer): scrub + Storage put start the
  //* moment the user picks an image, so the transfer hides behind the time
  //* they spend picking metadata instead of all starting on submit. Keyed by
  //* XFile.path. The submit-time [startUploadTask]
  //* shares the same record/cancel bookkeeping.
  final Map<String, Future<UploadedImage?>> _eagerUploads = {};
  final Map<String, _UploadRecord> _eagerRecords = {};
  final Map<String, UndecodableImageException> _unreadable = {};

  MultiImageUpload({
    required super.toImage,
    required super.typeName,
    super.deps,
    super.config,
    super.verdicts,
    super.verdictTimeout,
  }) : imageFiles = Signal<List<XFile>>([]);

  void addImageFile(XFile value) {
    imageFiles.value = List<XFile>.from(imageFiles.value)..add(value);
  }

  /// [addImageFile] + immediately start uploading the image in the background.
  void addImageFileEager(XFile value, K type) {
    addImageFile(value);
    _eagerUploads[value.path] = _startEagerUpload(value, type);
  }

  /// [removeImageFile] + cancel/delete its eager upload so removed drafts
  /// don't strand orphaned blobs.
  void removeImageFileEager(XFile value) {
    removeImageFile(value);
    _discardEagerUpload(value.path);
  }

  /// [replaceImageFile] + swap the eager upload to the new (cropped) file.
  void replaceImageFileEager(XFile oldValue, CroppedFile newValue, K type) {
    replaceImageFile(oldValue, newValue);
    _discardEagerUpload(oldValue.path);
    _eagerUploads[newValue.path] = _startEagerUpload(XFile(newValue.path), type);
  }

  Future<UploadedImage?> _startEagerUpload(XFile file, K type) async {
    try {
      final record = await _createUploadRecord(file, type);
      if (record == null) return null;
      _eagerRecords[file.path] = record;

      final taskSnapshot = await record.task.done;
      if (taskSnapshot.phase != UploadPhase.success) {
        return null;
      }

      final uploaded = await _uploadedFromRecord(record);
      record.uploaded = uploaded;
      return uploaded;
    } on UndecodableImageException catch (error) {
      _unreadable[file.path] = error;
      return null;
    } catch (error, stack) {
      //* Non-fatal: submit retries the upload synchronously (see
      //* [startUploadTaskFromEager]); canceled tasks also land here.
      _deps.onError('MultiImageUpload: eager upload failed for ${file.path}', error, stack);
      return null;
    }
  }

  void _discardEagerUpload(String path) {
    final future = _eagerUploads.remove(path);
    final record = _eagerRecords.remove(path);

    if (record != null) {
      record.task.cancel();
      record.thumbTask?.cancel();
      _records.remove(record);
    }

    //* Delete the blob if the upload already finished (or still finishes
    //* despite the cancel).
    if (future != null) {
      unawaited(future.then((image) async {
        if (image != null) await _deleteBlobs(image);
      }));
    }
  }

  /// Submit path for eagerly-uploaded images: awaits the in-flight uploads
  /// (usually already finished), retries any that failed, and hands the
  /// results to [onComplete] in picker order.
  Future<void> startUploadTaskFromEager(
    K type, {
    required Future<void> Function(List<T>) onComplete,
  }) async {
    throwIfDisposed('MultiImageUpload');

    final data = imageFiles.value;
    if (data.isEmpty) {
      return;
    }

    setRunning(0);
    _handedOver = const [];
    final stops = _stops;

    try {
      final results = <UploadedImage>[];
      for (final file in data) {
        var image = await (_eagerUploads[file.path] ?? Future<UploadedImage?>.value());
        if (stops != _stops) return;
        //* Never started (added through the non-eager path) or failed: one
        //* synchronous retry before giving up.
        image ??= await _startEagerUpload(file, type);
        if (stops != _stops) return;
        if (image == null) {
          final unreadable = _unreadable[file.path];
          if (unreadable != null) throw unreadable;
          throw Exception('Image upload failed for ${file.path}');
        }
        results.add(image);
      }

      final records = [for (final file in data) ?_eagerRecords[file.path]];
      if (!await _passCheck(records)) return;

      setComplete();

      //* The blobs are now owned by the document the caller is about to
      //* write. Clear the bookkeeping BEFORE onComplete so a reset() →
      //* cancelUpload() inside the callback can't delete the saved images.
      _records.clear();
      _eagerUploads.clear();
      _eagerRecords.clear();
      _handedOver = results;

      await onComplete(results.map(_toImage).toList());
      _handedOver = const [];
      completeAndCleanup();
    } catch (error) {
      //* onComplete threw before [keepUploaded]: no document owns them.
      for (final image in _handedOver) {
        unawaited(_deleteBlobs(image));
      }
      _handedOver = const [];
      failAndCleanup(error);
      rethrow;
    }
  }

  @override
  void cleanup() {
    super.cleanup();
    _eagerUploads.clear();
    _eagerRecords.clear();
    _unreadable.clear();
  }

  void replaceImageFile(XFile oldValue, CroppedFile newValue) {
    final index = imageFiles.value.indexOf(oldValue);

    if (index != -1) {
      final newXFile = XFile(newValue.path);
      imageFiles.value = List<XFile>.from(imageFiles.value)..[index] = newXFile;
    }
  }

  void removeImageFile(XFile value) {
    imageFiles.value = List<XFile>.from(imageFiles.value)..remove(value);
  }

  void clearImageFiles() {
    imageFiles.value = [];
  }

  /// Starts uploading all selected images and invokes [onComplete] with their
  /// stored metadata. Output order matches the input picker order regardless
  /// of upload-finish order (`images[0]` drives comparison left/right and
  /// inbox thumbnails — non-determinism here is observably wrong).
  Future<void> startUploadTask(K type, {required Future<void> Function(List<T>) onComplete}) async {
    throwIfDisposed('MultiImageUpload');

    cancelUpload();

    final data = imageFiles.value;
    if (data.isEmpty) {
      return;
    }

    try {
      setRunning(0);
      final results = List<UploadedImage?>.filled(data.length, null);
      final completedIndexes = <int>{};
      final completer = _beginBatch();
      void completeIfPending() => _settleBatch();

      //* Prep (EXIF scrub) + upload start for all images CONCURRENTLY — the
      //* previous per-index await fully scrubbed image 1 before even starting
      //* image 2's prep, staggering the Storage transfers.
      final stops = _stops;
      final created = await Future.wait(data.map((file) => _createUploadRecord(file, type)));
      if (stops != _stops) return;
      final records = created.nonNulls.toList();

      for (int index = 0; index < records.length; index++) {
        final record = records[index];
        final pickIndex = index;

        final subscription = record.task.snapshots.listen(
          (taskSnapshot) async {
            if (isDisposed) {
              completeIfPending();
              return;
            }

            switch (taskSnapshot.phase) {
              case UploadPhase.running:
              case UploadPhase.paused:
                //* Firebase Storage emits early snapshots with
                //* `totalBytes == 0` before the metadata stream lands. Skip
                //* the progress update on those rather than failing the
                //* upload (a zero-byte file is handled by
                //* the terminal states below — a real empty file still
                //* resolves through success/error).
                if (taskSnapshot.totalBytes == 0) {
                  break;
                }
                applyProgressFromSnapshot(
                  taskSnapshot,
                  completedUploads: completedIndexes.length,
                  totalUploads: data.length,
                );
                break;
              case UploadPhase.success:
                //* Dedupe late `success` events: Firestore Storage can re-fire
                //* a final state once already-canceled tasks settle.
                if (completedIndexes.contains(pickIndex)) {
                  return;
                }
                try {
                  final uploaded = await _uploadedFromRecord(record);
                  results[pickIndex] = uploaded;
                  record.uploaded = uploaded;
                  completedIndexes.add(pickIndex);

                  if (completedIndexes.length == data.length) {
                    final ordered = results.whereType<UploadedImage>().map(_toImage).toList(growable: false);
                    if (!await _passCheck(records)) return;
                    setComplete();
                    await onComplete(ordered);
                    completeAndCleanup();
                    completeIfPending();
                  }
                } catch (error, stack) {
                  _saveError = (error, stack);
                  if (error is! ImageRejectedException) {
                    _deps.onError('MultiImageUpload: onComplete failed', error, stack);
                  }
                  failAndCleanup(error);
                  completeIfPending();
                }
                break;
              case UploadPhase.canceled:
                cancelAndCleanup();
                completeIfPending();
                break;
              case UploadPhase.error:
                failAndCleanup();
                completeIfPending();
                break;
            }
          },
          onError: (Object error, StackTrace stack) {
            _deps.onError(
              'MultiImageUpload: stream error for ${record.fullPath}',
              error,
              stack,
            );
            failAndCleanup();
            completeIfPending();
          },
        );

        addSubscription(subscription);
      }

      await completer.future;
      throwIfFailed();
    } catch (error) {
      failAndCleanup(error);
      rethrow;
    }
  }

  /// Disposes the selected file signal and any in-flight upload state.
  void dispose() {
    disposeUploadState();
    imageFiles.dispose();
  }
}
