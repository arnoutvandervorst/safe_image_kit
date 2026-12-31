import 'package:flutter/widgets.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';

enum CropShape {
  /// The user chooses: original, square or 4:3.
  free,
  square,

  /// A round window for an avatar. The saved photo is still square; the app
  /// draws the circle.
  circle,
}

/// The crop screen, in the app's words and colours.
class CropOptions {
  final String title;
  final CropShape shape;
  final String? doneLabel;
  final String? cancelLabel;

  /// Android's toolbar.
  final Color? toolbarColor;
  final Color? toolbarForeground;

  /// Needed on the web only, where the cropper is a dialog.
  final BuildContext? webContext;

  const CropOptions({
    required this.title,
    this.shape = CropShape.free,
    this.doneLabel,
    this.cancelLabel,
    this.toolbarColor,
    this.toolbarForeground,
    this.webContext,
  });
}

/// Lets the user pick a photo and, with [crop], crop it straight away. Null
/// when nothing was picked. Closing the crop screen keeps the whole photo:
/// cropping is optional.
Future<XFile?> pickPhoto(
  ImageSource source, {
  CropOptions? crop,
  double maxWidth = 1024,
  double maxHeight = 1024,
  int quality = 80,
}) async {
  final picked = await ImagePicker().pickImage(
    source: source,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
    imageQuality: quality,
  );
  if (picked == null || crop == null) return picked;
  final cropped = await cropPhoto(picked, crop);
  return cropped == null ? picked : XFile(cropped.path);
}

/// Opens the crop screen on a picked photo; null when the user closed it.
//* JPEG, not PNG: a photo needs no alpha, and PNG makes it many times larger.
Future<CroppedFile?> cropPhoto(XFile photo, CropOptions options, {int quality = 85}) {
  final fixed = options.shape != CropShape.free;
  final style = options.shape == CropShape.circle ? CropStyle.circle : CropStyle.rectangle;
  final presets = fixed
      ? const [CropAspectRatioPreset.square]
      : const [CropAspectRatioPreset.original, CropAspectRatioPreset.square, CropAspectRatioPreset.ratio4x3];
  final webContext = options.webContext;
  return ImageCropper().cropImage(
    sourcePath: photo.path,
    aspectRatio: fixed ? const CropAspectRatio(ratioX: 1, ratioY: 1) : null,
    compressQuality: quality,
    uiSettings: [
      AndroidUiSettings(
        toolbarTitle: options.title,
        toolbarColor: options.toolbarColor,
        toolbarWidgetColor: options.toolbarForeground,
        initAspectRatio: CropAspectRatioPreset.square,
        lockAspectRatio: fixed,
        cropStyle: style,
        aspectRatioPresets: presets,
      ),
      IOSUiSettings(
        title: options.title,
        doneButtonTitle: options.doneLabel,
        cancelButtonTitle: options.cancelLabel,
        aspectRatioLockEnabled: fixed,
        resetAspectRatioEnabled: !fixed,
        aspectRatioPickerButtonHidden: fixed,
        cropStyle: style,
        aspectRatioPresets: presets,
      ),
      if (webContext != null) WebUiSettings(context: webContext),
    ],
  );
}
