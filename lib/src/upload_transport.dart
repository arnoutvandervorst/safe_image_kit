import 'dart:io';
import 'dart:typed_data';

import 'package:firebase_storage/firebase_storage.dart';

/// The upload byte-mover behind the upload states, in terms of its own.
///
//* The one seam to Firebase Storage: the state machine only knows
//* [UploadHandle]s emitting [UploadSnapshot]s, so tests can script a stalled,
//* cancelled or half-landed upload.

enum UploadPhase { running, paused, success, canceled, error }

class UploadSnapshot {
  final UploadPhase phase;
  final int bytesTransferred;
  final int totalBytes;

  const UploadSnapshot({required this.phase, required this.bytesTransferred, required this.totalBytes});

  bool get isTerminal => phase != UploadPhase.running && phase != UploadPhase.paused;
}

abstract class UploadHandle {
  /// Progress + terminal phase, as the transport reports them.
  Stream<UploadSnapshot> get snapshots;

  /// Resolves with the terminal snapshot; errors on failure or cancel (as
  /// Firebase's `UploadTask` future does).
  Future<UploadSnapshot> get done;

  void cancel();
}

abstract class ImageUploadTransport {
  UploadHandle putData(String fullPath, Uint8List bytes, {required String contentType});
  UploadHandle putFile(String fullPath, String filePath);
  Future<String> downloadUrl(String fullPath);

  /// Deletes a blob; a missing blob is not an error.
  Future<void> delete(String fullPath);
  void setMaxRetryTime(Duration duration);
}

/// Production transport: Firebase Storage.
class FirebaseImageUploadTransport implements ImageUploadTransport {
  const FirebaseImageUploadTransport();

  Reference _ref(String fullPath) => FirebaseStorage.instance.ref().child(fullPath);

  @override
  UploadHandle putData(String fullPath, Uint8List bytes, {required String contentType}) => _FirebaseUploadHandle(
    //* Every path is a fresh uuid and never rewritten, so a device may keep it
    //* for good. Private: a shared cache would still serve a deleted photo.
    _ref(fullPath).putData(
      bytes,
      SettableMetadata(contentType: contentType, cacheControl: 'private, max-age=31536000, immutable'),
    ),
  );

  @override
  UploadHandle putFile(String fullPath, String filePath) => _FirebaseUploadHandle(_ref(fullPath).putFile(File(filePath)));

  @override
  Future<String> downloadUrl(String fullPath) => _ref(fullPath).getDownloadURL();

  @override
  Future<void> delete(String fullPath) async {
    try {
      await FirebaseStorage.instance.ref(fullPath).delete();
    } catch (_) {
      // Blob may already be gone.
    }
  }

  @override
  void setMaxRetryTime(Duration duration) => FirebaseStorage.instance.setMaxUploadRetryTime(duration);
}

class _FirebaseUploadHandle implements UploadHandle {
  final UploadTask _task;

  _FirebaseUploadHandle(this._task);

  static UploadSnapshot _map(TaskSnapshot snapshot) => UploadSnapshot(
    phase: switch (snapshot.state) {
      TaskState.running => UploadPhase.running,
      TaskState.paused => UploadPhase.paused,
      TaskState.success => UploadPhase.success,
      TaskState.canceled => UploadPhase.canceled,
      TaskState.error => UploadPhase.error,
    },
    bytesTransferred: snapshot.bytesTransferred,
    totalBytes: snapshot.totalBytes,
  );

  @override
  Stream<UploadSnapshot> get snapshots => _task.snapshotEvents.map(_map);

  @override
  Future<UploadSnapshot> get done => _task.then(_map);

  @override
  void cancel() {
    try {
      _task.cancel();
    } catch (_) {
      // Task may already be completed or canceled.
    }
  }
}
