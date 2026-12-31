import 'package:safe_image_kit/src/image_verdict.dart';

/// Where an upload stands.
sealed class UploadTaskState {
  const UploadTaskState();
}

class UploadTaskStateReady extends UploadTaskState {
  const UploadTaskStateReady();
}

class UploadTaskStatePaused extends UploadTaskState {
  final double progress;

  const UploadTaskStatePaused({this.progress = 0.0});
}

class UploadTaskStateRunning extends UploadTaskState {
  final double progress;

  const UploadTaskStateRunning({this.progress = 0.0});
}

/// Running, but no bytes have moved for a while: the network is degraded and
/// Firebase Storage is silently retrying. Not paused (the user's choice) and
/// not an error (final): the bar must stop pretending progress.
class UploadTaskStateStalled extends UploadTaskState {
  final double progress;

  const UploadTaskStateStalled({this.progress = 0.0});
}

/// Uploaded; waiting for the backend's safety check.
class UploadTaskStateChecking extends UploadTaskState {
  const UploadTaskStateChecking();
}

class UploadTaskStateComplete extends UploadTaskState {
  const UploadTaskStateComplete();
}

class UploadTaskStateCanceled extends UploadTaskState {
  const UploadTaskStateCanceled();
}

/// The safety check refused the photo; nothing was saved.
class UploadTaskStateRejected extends UploadTaskState {
  final ImageRejection reason;

  const UploadTaskStateRejected(this.reason);
}

class UploadTaskStateError extends UploadTaskState {
  const UploadTaskStateError();
}
