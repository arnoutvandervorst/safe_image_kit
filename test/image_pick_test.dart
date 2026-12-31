import 'package:flutter_test/flutter_test.dart';
import 'package:image_cropper_platform_interface/image_cropper_platform_interface.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:safe_image_kit/safe_image_kit.dart';

class _Picker extends ImagePickerPlatform with MockPlatformInterfaceMixin {
  XFile? file = XFile('/tmp/a.jpg');
  ImagePickerOptions? options;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    this.options = options;
    return file;
  }
}

class _Cropper extends ImageCropperPlatform with MockPlatformInterfaceMixin {
  CroppedFile? result = CroppedFile('/tmp/cropped.jpg');
  int calls = 0;
  CropAspectRatio? ratio;
  ImageCompressFormat? format;
  List<PlatformUiSettings> settings = const [];

  @override
  Future<CroppedFile?> cropImage({
    required String sourcePath,
    int? maxWidth,
    int? maxHeight,
    CropAspectRatio? aspectRatio,
    ImageCompressFormat compressFormat = ImageCompressFormat.jpg,
    int compressQuality = 90,
    List<PlatformUiSettings>? uiSettings,
  }) async {
    calls++;
    ratio = aspectRatio;
    format = compressFormat;
    settings = uiSettings ?? const [];
    return result;
  }
}

void main() {
  late _Picker picker;
  late _Cropper cropper;
  const crop = CropOptions(title: 'Crop');

  setUp(() {
    ImagePickerPlatform.instance = picker = _Picker();
    ImageCropperPlatform.instance = cropper = _Cropper();
  });

  test('without crop options the picked photo comes back as it is, within 1024 px', () async {
    expect((await pickPhoto(ImageSource.gallery))!.path, '/tmp/a.jpg');
    expect(cropper.calls, 0);
    expect((picker.options!.maxWidth, picker.options!.maxHeight, picker.options!.imageQuality), (1024, 1024, 80));
  });

  test('with crop options the cropper opens and its result comes back', () async {
    expect((await pickPhoto(ImageSource.gallery, crop: crop))!.path, '/tmp/cropped.jpg');
    expect(cropper.format, ImageCompressFormat.jpg);
  });

  test('closing the cropper keeps the photo; closing the picker opens no cropper', () async {
    cropper.result = null;
    expect((await pickPhoto(ImageSource.gallery, crop: crop))!.path, '/tmp/a.jpg');
    picker.file = null;
    expect(await pickPhoto(ImageSource.gallery, crop: crop), isNull);
    expect(cropper.calls, 1);
  });

  test('free lets the user choose a ratio; square and round are fixed', () async {
    Future<(AndroidUiSettings, IOSUiSettings)> open(CropShape shape) async {
      await cropPhoto(XFile('/tmp/a.jpg'), CropOptions(title: 'Crop', shape: shape));
      return (cropper.settings.whereType<AndroidUiSettings>().single, cropper.settings.whereType<IOSUiSettings>().single);
    }

    var (android, ios) = await open(CropShape.free);
    expect((cropper.ratio, android.lockAspectRatio, ios.aspectRatioLockEnabled), (null, false, false));
    expect((android.toolbarTitle, ios.title), ('Crop', 'Crop'));

    (android, ios) = await open(CropShape.square);
    expect((cropper.ratio!.ratioX, cropper.ratio!.ratioY), (1, 1));
    expect((android.lockAspectRatio, ios.aspectRatioLockEnabled), (true, true));
    expect((android.cropStyle, ios.cropStyle), (CropStyle.rectangle, CropStyle.rectangle));

    (android, ios) = await open(CropShape.circle);
    expect(cropper.ratio, isNotNull);
    expect((android.cropStyle, ios.cropStyle), (CropStyle.circle, CropStyle.circle));
  });
}
