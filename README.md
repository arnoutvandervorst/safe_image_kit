# safe_image_kit

Photo upload for a Flutter + Firebase app, with a safety check behind it.

- **Flutter** (this package): pick and optionally crop, remove metadata such as the GPS location, upload one or several photos with progress, and wait for the backend's verdict before saving.
- **Cloud Functions** (`functions/`, npm package `safe-image-kit`): check a photo with Cloud Vision SafeSearch, parse its path, count refusals per person.

The kit has no texts, no collections and no user model. What a refusal means is decided by the app.

## Install

```yaml
dependencies:
  safe_image_kit:
    git: { url: https://github.com/arnoutvandervorst/safe_image_kit.git, ref: v0.1.1 }
```

npm cannot install a folder of a git repository, so each release carries the packed backend:

```json
"safe-image-kit": "https://github.com/arnoutvandervorst/safe_image_kit/releases/download/v0.1.1/safe-image-kit-0.1.1.tgz"
```

Cropping on Android needs this activity in the app's `AndroidManifest.xml`; without it the crop screen crashes the app:

```xml
<activity
  android:name="com.yalantis.ucrop.UCropActivity"
  android:screenOrientation="portrait"
  android:theme="@style/Theme.AppCompat.Light.NoActionBar"/>
```

## Pick, crop, upload

```dart
final photo = await pickPhoto(
  ImageSource.gallery,
  crop: CropOptions(title: t.crop, shape: CropShape.circle), // leave out for no cropping
);

final upload = SingleImageUpload<MyImage, MyImageType>(
  toImage: (u) => MyImage(path: u.fullPath, url: u.url, thumbnail: u.thumbnailUrl),
  typeName: (type) => type.name,
  deps: ImageUploadDeps.firebase(onError: log),
  verdicts: watchVerdict, // leave out to save without waiting
);

upload.setImageFile(photo!);
try {
  await upload.startUploadTask(MyImageType.avatar, onComplete: (image) => user.save(image));
} on ImageRejectedException catch (e) {
  show(e.reason); // adult, violence or unreadable
} on UndecodableImageException {
  show('This photo cannot be read');
}
```

`CropShape` is `free` (original, square, 4:3), `square` or `circle`. Closing the crop screen keeps the whole photo. `cropPhoto` opens the crop screen on a photo picked earlier. On the web, also set `webContext` and add cropperjs as `image_cropper` describes.

`MultiImageUpload` does the same for several photos: one progress over all of them, results in picked order, and `ImageRejectedException.index` names the refused one. If one is refused none is saved. With `addImageFileEager` the upload starts while the user is still writing.

`upload.uploadTaskState` is a signal: ready, running, paused, stalled, checking, complete, canceled, rejected, error.

`cancelUpload()` and `dispose()` both stop what is running and delete what was uploaded but not saved. Once `onComplete` has started, the files belong to the app's document: a cancel or close then deletes nothing. When `onComplete` throws they are deleted, unless it called `keepUploaded()`.

Photos go to `images/{type}/{uid}/{name}` (change with `ImageUploadConfig.path`), with a small copy at `…_thumb`. A photo that cannot be decoded is refused, because its location could not be removed; `UndecodableImage.uploadOriginal` uploads it anyway.

## The verdict

`verdicts` is a stream from the app: null while there is no answer, then `ImageClean` or `ImageRejected`. No answer within `verdictTimeout` (10 seconds), or an error, counts as unknown: the photo is saved, and the backend still acts when the answer comes.

```ts
export const onPhotoUploaded = onObjectFinalized(async ({ data }) => {
  const path = parseImagePath(data.name);
  if (!path) return;
  const result = await screenImage(`gs://${data.bucket}/${data.name}`, { project });
  // store the result for the client to watch; delete the file when REJECTED
});
```

Things the app must take care of:

- **Store the object's `generation` with the verdict.** Someone can upload another file under the same name; an old "clean" must not cover it.
- **Clients may read their own verdicts, never write them.**
- **Check the url too.** When a document holds both a path and a url, use `urlMatchesPath`, or one image gets checked and another shown.
- `screenImage` throws when the check itself failed. Let the function retry, or mark the photo for review. Never treat it as clean.
- **Check the small copies too**, as the example does: lists show those, and a modified client can upload something else as `…_thumb`. That is a second Vision unit per photo; `ImageUploadConfig(thumbnail: false)` saves it. The app waits for the verdict on the main photo only.

Only `VERY_LIKELY` adult or violent images are refused. `racy` is ignored: it hits swimwear and sports photos. Cost: one Vision unit per attempt; the Functions emulator calls nothing. Vision runs in the EU unless `location: "us"`.

Storage rules for the default path. Without the delete rule the clean-up after a cancel or refusal fails silently:

```
match /images/{type}/{uid}/{name} {
  allow get: if request.auth != null;
  allow create: if request.auth.uid == uid && resource == null
    && request.resource.size < 10 * 1024 * 1024
    && request.resource.contentType.matches('image/.*');
  allow delete: if request.auth.uid == uid;
}
```

## What happens after a refusal

Three common choices, and they combine:

1. **Tell the user at once:** pass `verdicts` and catch `ImageRejectedException`.
2. **Tell a moderator at once:** in the function, write a report when the result is `REJECTED`.
3. **Act after a number of refusals:**

   ```ts
   const { kept, reached } = countStrikes(history, now, { windowDays: 30, limit: 3 }, lastReached);
   // store `kept`; when `reached`, report the uploader and store `now` as `lastReached`.
   // With `lastReached` it is true at most once per 30 days.
   ```

   Do this in a transaction, and only once per file generation: storage events can arrive twice.

## Testing

`package:safe_image_kit/testing.dart` has `FakeUploadTransport`; pass it through `ImageUploadDeps`. In functions, pass `annotate` to `screenImage`.

```bash
flutter analyze && flutter test
cd functions && npm install && npm run release-file   # build, test, pack
```
