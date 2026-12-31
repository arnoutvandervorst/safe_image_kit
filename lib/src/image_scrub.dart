import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

const int _kThumbnailWidth = 384;

class ScrubbedImage {
  final Uint8List bytes;
  final String contentType;

  /// Tile-sized JPEG generated from the same decode. Null when thumbnailing
  /// failed — callers upload the full image only and fall back to it.
  final Uint8List? thumbnailBytes;

  /// Average image color as `RRGGBB` hex (empty when unavailable). Rides the
  /// same decode; drives instant colored placeholders + ambient backdrops.
  final String dominantColorHex;

  const ScrubbedImage({
    required this.bytes,
    required this.contentType,
    this.thumbnailBytes,
    this.dominantColorHex = '',
  });
}

//* Average color over a sampled pixel grid of the (already thumb-sized)
//* image. ~1k samples is plenty for an ambient color.
String averageColorHex(img.Image image) {
  final stepX = (image.width / 32).ceil().clamp(1, image.width);
  final stepY = (image.height / 32).ceil().clamp(1, image.height);

  var r = 0, g = 0, b = 0, count = 0;
  for (var y = 0; y < image.height; y += stepY) {
    for (var x = 0; x < image.width; x += stepX) {
      final pixel = image.getPixel(x, y);
      r += pixel.r.toInt();
      g += pixel.g.toInt();
      b += pixel.b.toInt();
      count++;
    }
  }

  if (count == 0) return '';
  String hex(int v) => (v ~/ count).clamp(0, 255).toRadixString(16).padLeft(2, '0');
  return '${hex(r)}${hex(g)}${hex(b)}';
}

//* Top-level so `compute()` can ship it to a background isolate.
//*
//* The re-encode does NOT drop EXIF by itself: `package:image`'s JPEG decoder
//* copies the source EXIF onto the `Image` (everything but orientation, which
//* it bakes into the pixels) and `encodeJpg` writes `image.exif` back out
//* whenever it is non-empty. The scrub is the explicit reset below
//* (test/image_scrub_test.dart feeds a GPS-tagged JPEG through).
//*
//* Returns `[fullBytes, thumbnailBytes, dominantColorHexUtf8]` — the
//* thumbnail (~384px wide JPEG, ~10-20KB) and the average color ride on the
//* decode we already pay for. There is no backend thumbnail generator; this
//* is the thumbnail + color pipeline.
List<Uint8List>? _scrubToJpegBytes(Uint8List bytes) => scrubToJpegBytes(bytes);

List<Uint8List>? scrubToJpegBytes(Uint8List bytes) {
  img.Image? decoded;
  try {
    decoded = img.decodeImage(bytes);
  } catch (_) {
    //* Some format probes throw on garbage rather than returning null.
    return null;
  }
  if (decoded == null) {
    return null;
  }

  //* The JPEG decoder turns the pixels upright itself, the others do not.
  decoded = img.bakeOrientation(decoded);

  //* THE scrub: with the pixels upright nothing in the EXIF block is needed.
  decoded.exif = img.ExifData();

  final full = img.encodeJpg(decoded, quality: 85);
  final thumbSource = decoded.width > _kThumbnailWidth ? img.copyResize(decoded, width: _kThumbnailWidth) : decoded;
  thumbSource.exif = img.ExifData();
  final thumbnail = img.encodeJpg(thumbSource, quality: 75);
  final colorHex = Uint8List.fromList(averageColorHex(thumbSource).codeUnits);

  return [full, thumbnail, colorHex];
}

/// Strips EXIF (including GPS) from a picked image, off the UI isolate.
///
/// Returns the re-encoded JPEG with its thumbnail and colour, or null when the
/// image cannot be decoded (a corrupt file, HEIC): what happens then is
/// `ImageUploadConfig.onUndecodable`. [onError] hears of anything unexpected.
//*
//* Always JPEG: every upload here is a photo, which needs no alpha; PNG would
//* be 10-20x the bytes.
Future<ScrubbedImage?> scrubImage(
  XFile source, {
  void Function(String message, Object error, StackTrace? stack)? onError,
}) async {
  try {
    final scrubbed = await compute(_scrubToJpegBytes, await source.readAsBytes());
    if (scrubbed == null) return null;
    return ScrubbedImage(
      bytes: scrubbed[0],
      contentType: 'image/jpeg',
      thumbnailBytes: scrubbed[1],
      dominantColorHex: String.fromCharCodes(scrubbed[2]),
    );
  } catch (error, stack) {
    onError?.call('scrubImage failed', error, stack);
    return null;
  }
}
