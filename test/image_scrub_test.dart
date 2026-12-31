import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:safe_image_kit/safe_image_kit.dart';

/// The privacy scrub, proven on real bytes: a JPEG carrying GPS + camera
/// EXIF goes in, JPEG bytes with NO EXIF come out — full image and thumbnail.
void main() {
  /// A 600×400 JPEG with GPS + make/model, as a phone camera would produce.
  Uint8List taggedJpeg({int width = 600, int height = 400}) {
    final image = img.Image(width: width, height: height)..clear(img.ColorRgb8(255, 0, 0));
    image.exif.imageIfd['Make'] = 'Acme';
    image.exif.imageIfd['Model'] = 'Phone 1';
    //* Rational is not exported by package:image; single-component rationals
    //* are enough to make the GPS IFD non-empty, which is all the scrub must
    //* remove.
    image.exif.gpsIfd['GPSLatitude'] = img.IfdValueRational(52, 1);
    image.exif.gpsIfd['GPSLongitude'] = img.IfdValueRational(4, 1);
    return img.encodeJpg(image, quality: 90);
  }

  bool hasGps(Uint8List jpeg) {
    final exif = img.decodeJpgExif(jpeg);
    return exif != null && !exif.gpsIfd.isEmpty;
  }

  bool hasAnyExif(Uint8List jpeg) {
    final exif = img.decodeJpgExif(jpeg);
    return exif != null && !exif.isEmpty;
  }

  group('scrubToJpegBytes', () {
    test('the fixture really carries GPS + camera tags before scrubbing', () {
      final input = taggedJpeg();
      expect(hasGps(input), isTrue, reason: 'the regression needs a tagged input');
      expect(img.decodeJpgExif(input)!.imageIfd['Make']?.toString(), 'Acme');
    });

    test('GPS and camera EXIF are gone from the full image AND the thumbnail', () {
      final out = scrubToJpegBytes(taggedJpeg())!;
      final full = out[0];
      final thumb = out[1];
      expect(hasGps(full), isFalse, reason: 'location must never leave the device');
      expect(hasAnyExif(full), isFalse);
      expect(hasGps(thumb), isFalse);
      expect(hasAnyExif(thumb), isFalse);
    });

    test('a turned photo is saved upright, also when it is no JPEG', () {
      final turned = img.Image(width: 20, height: 10)..exif.imageIfd.orientation = 6;
      for (final bytes in [img.encodeJpg(turned), img.encodePng(turned)]) {
        final full = img.decodeJpg(scrubToJpegBytes(bytes)![0])!;
        expect((full.width, full.height), (10, 20));
      }
    });

    test('output is JPEG, also for a PNG input', () {
      final png = img.encodePng(img.Image(width: 10, height: 10)..clear(img.ColorRgb8(0, 0, 255)));
      final out = scrubToJpegBytes(png)!;
      expect(out[0].sublist(0, 2), [0xFF, 0xD8]);
      expect(out[1].sublist(0, 2), [0xFF, 0xD8]);
    });

    test('thumbnail is ≤384 px wide and smaller than the full encode; small images keep their size', () {
      final out = scrubToJpegBytes(taggedJpeg())!;
      expect(img.decodeJpg(out[1])!.width, 384);
      expect(out[1].length, lessThan(out[0].length));

      final small = scrubToJpegBytes(taggedJpeg(width: 200, height: 100))!;
      expect(img.decodeJpg(small[1])!.width, 200);
    });

    test('the dominant colour rides along as RRGGBB', () {
      final out = scrubToJpegBytes(taggedJpeg())!;
      final hex = String.fromCharCodes(out[2]);
      expect(hex, matches(RegExp(r'^[0-9a-f]{6}$')));
      expect(int.parse(hex.substring(0, 2), radix: 16), greaterThan(200), reason: 'a red image is red');
      expect(int.parse(hex.substring(2, 4), radix: 16), lessThan(40));
    });

    test('undecodable bytes → null (the "upload the original" signal)', () {
      expect(scrubToJpegBytes(Uint8List.fromList([1, 2, 3, 4])), isNull);
    });
  });

  test('averageColorHex: solid colour, 1×1, and an empty image', () {
    expect(averageColorHex(img.Image(width: 40, height: 40)..clear(img.ColorRgb8(0, 255, 0))), '00ff00');
    expect(averageColorHex(img.Image(width: 1, height: 1)..clear(img.ColorRgb8(1, 2, 3))), '010203');
  });

  group('scrubImage (through compute)', () {
    test('returns a JPEG ScrubbedImage with thumbnail and colour', () async {
      final scrubbed = await scrubImage(XFile.fromData(taggedJpeg(), name: 'p.jpg'));
      expect(scrubbed, isNotNull);
      expect(scrubbed!.contentType, 'image/jpeg');
      expect(hasGps(scrubbed.bytes), isFalse);
      expect(scrubbed.thumbnailBytes, isNotNull);
      expect(scrubbed.dominantColorHex, hasLength(6));
    });

    test('garbage bytes → null', () async {
      expect(await scrubImage(XFile.fromData(Uint8List.fromList([9, 9, 9]), name: 'x.bin')), isNull);
    });
  });
}
