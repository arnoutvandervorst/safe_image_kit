/// Fakes for testing an upload without Firebase.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:safe_image_kit/src/upload_transport.dart';

/// A scriptable upload: the test drives progress, pause, completion,
/// failure and cancellation; the state machine sees exactly what Firebase
/// Storage would emit.
class FakeUploadHandle implements UploadHandle {
  final String fullPath;
  final int totalBytes;
  final _controller = StreamController<UploadSnapshot>.broadcast();
  final _done = Completer<UploadSnapshot>();
  bool cancelled = false;

  FakeUploadHandle(this.fullPath, {this.totalBytes = 1000}) {
    //* Like the SDK's task future: an error nobody has awaited yet must not
    //* crash the zone. Awaiters still receive it.
    _done.future.ignore();
  }

  @override
  Stream<UploadSnapshot> get snapshots => _controller.stream;

  @override
  Future<UploadSnapshot> get done => _done.future;

  void _emit(UploadPhase phase, int bytes) => _controller.add(UploadSnapshot(phase: phase, bytesTransferred: bytes, totalBytes: totalBytes));

  /// A progress tick, in bytes.
  void progress(int bytes) => _emit(UploadPhase.running, bytes);

  /// The SDK's early snapshot before metadata lands.
  void zeroByteTick() => _controller.add(const UploadSnapshot(phase: UploadPhase.running, bytesTransferred: 0, totalBytes: 0));

  void pause(int bytes) => _emit(UploadPhase.paused, bytes);

  void complete() {
    final snapshot = UploadSnapshot(phase: UploadPhase.success, bytesTransferred: totalBytes, totalBytes: totalBytes);
    _controller.add(snapshot);
    if (!_done.isCompleted) _done.complete(snapshot);
  }

  void fail([Object error = 'storage/unknown']) {
    _emit(UploadPhase.error, 0);
    if (!_done.isCompleted) _done.completeError(error);
  }

  @override
  void cancel() {
    if (cancelled) return;
    cancelled = true;
    //* Like the SDK: a canceled task settles its future with an error and
    //* emits a canceled snapshot.
    _emit(UploadPhase.canceled, 0);
    if (!_done.isCompleted) _done.completeError('storage/canceled');
  }
}

class FakeUploadTransport implements ImageUploadTransport {
  /// Every upload started, in order, keyed by path.
  final handles = <FakeUploadHandle>[];
  final contentTypes = <String, String>{};
  final fileUploads = <String, String>{}; // fullPath -> local file path
  final deleted = <String>[];
  Duration? maxRetryTime;

  /// Fails `downloadUrl` for these paths (thumbnail-failure scenarios).
  final failDownloadUrlFor = <String>{};

  FakeUploadHandle handleFor(String suffixOrPath) =>
      handles.firstWhere((h) => h.fullPath == suffixOrPath || h.fullPath.endsWith(suffixOrPath));

  /// The main-image handles (no `_thumb`), in start order.
  List<FakeUploadHandle> get mains => handles.where((h) => !h.fullPath.endsWith('_thumb')).toList();
  List<FakeUploadHandle> get thumbs => handles.where((h) => h.fullPath.endsWith('_thumb')).toList();

  @override
  UploadHandle putData(String fullPath, Uint8List bytes, {required String contentType}) {
    contentTypes[fullPath] = contentType;
    final handle = FakeUploadHandle(fullPath, totalBytes: bytes.length);
    handles.add(handle);
    return handle;
  }

  @override
  UploadHandle putFile(String fullPath, String filePath) {
    fileUploads[fullPath] = filePath;
    final handle = FakeUploadHandle(fullPath);
    handles.add(handle);
    return handle;
  }

  @override
  Future<String> downloadUrl(String fullPath) async {
    if (failDownloadUrlFor.contains(fullPath)) throw StateError('no url for $fullPath');
    return 'https://fake/$fullPath';
  }

  @override
  Future<void> delete(String fullPath) async => deleted.add(fullPath);

  @override
  void setMaxRetryTime(Duration duration) => maxRetryTime = duration;

  Future<void> closeAll() async {
    for (final h in handles) {
      await h._controller.close();
    }
  }
}
