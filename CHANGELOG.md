# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow semantic versioning. The Flutter package and the npm package share one version.

## [0.1.1] - 2026-12-31

### Fixed

- Flutter: a photo cancelled while its url was fetched was still saved when the app does not wait for a verdict.
- Flutter: a cancel, or a new upload, while `onComplete` was saving deleted the files the new document points at.
- Flutter: `dispose()` now stops running uploads and deletes files that were never saved, as `cancelUpload()` does.
- Flutter: files that landed before another photo failed, or whose url could not be fetched, are deleted.
- Flutter: a double tap on `startUploadTaskFromEager` saves once.
- Flutter: progress over several uploads adds them up and no longer jumps back; a cancel stops the stall watch.
- Flutter: PNG, WebP and TIFF photos with an orientation tag are saved upright.
- Flutter: removing a photo that is still uploading is no longer logged as an error.
- Functions: `verdictOf` throws on a likelihood it does not know instead of passing it.
- Functions: `countStrikes` takes the date of the last report, so expiring refusals do not report the same person twice in one window.
- README: the example checks thumbnails too, and there are Storage rules to start from.

### Removed

- Flutter: `throwIfFailed`, which was never meant for apps.

## [0.1.0] - 2026-12-31

### Added

- Flutter: `pickPhoto` and `cropPhoto` with free, square and round cropping.
- Flutter: `SingleImageUpload` and `MultiImageUpload` with metadata removal, a thumbnail, progress, stall detection, cancel and clean-up of files nobody refers to.
- Flutter: optional wait for the backend's verdict (`verdicts`), with `ImageRejectedException` naming the reason and the photo.
- Flutter: a photo that cannot be decoded is refused by default (`ImageUploadConfig.onUndecodable`).
- Functions: `screenImage` (Cloud Vision SafeSearch, EU by default), `parseImagePath`, `urlMatchesPath` and `countStrikes`.
