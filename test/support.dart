import 'package:safe_image_kit/safe_image_kit.dart';

/// How an app wires the kit: its own photo kinds, its own image model.
enum ImageType { avatar, photo }

String _name(ImageType type) => type.name.toUpperCase();
UploadedImage _same(UploadedImage image) => image;
const kLenient = ImageUploadConfig(onUndecodable: UndecodableImage.uploadOriginal);

class SingleImageUploadState extends SingleImageUpload<UploadedImage, ImageType> {
  SingleImageUploadState({super.deps, super.config = kLenient, super.verdicts, super.verdictTimeout})
    : super(toImage: _same, typeName: _name);
}

class MultiImageUploadState extends MultiImageUpload<UploadedImage, ImageType> {
  MultiImageUploadState({super.deps, super.config = kLenient, super.verdicts, super.verdictTimeout})
    : super(toImage: _same, typeName: _name);
}
