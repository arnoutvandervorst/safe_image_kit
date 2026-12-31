/// Why the safety check refused a photo.
enum ImageRejection { adult, violence, unreadable }

/// The backend's answer on one uploaded photo.
sealed class ImageVerdict {
  const ImageVerdict();
}

class ImageClean extends ImageVerdict {
  const ImageClean();
}

class ImageRejected extends ImageVerdict {
  final ImageRejection reason;

  const ImageRejected(this.reason);
}

/// No answer in time, or the answer could not be read. The upload goes on: a
/// slow check must not block people, and the backend still removes the photo.
class ImageUnknown extends ImageVerdict {
  const ImageUnknown();
}

/// The app's stream of answers for the upload at [fullPath]; null = not yet.
typedef VerdictSource = Stream<ImageVerdict?> Function(String fullPath);

/// Thrown by a submit whose photo was refused. [index] is its place in the
/// picked order (0 for a single upload).
class ImageRejectedException implements Exception {
  final ImageRejection reason;
  final int index;

  const ImageRejectedException(this.reason, {this.index = 0});

  @override
  String toString() => 'ImageRejectedException(${reason.name}, index: $index)';
}
