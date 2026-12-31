# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow semantic versioning. The Flutter package and the npm package share one version.

## [0.1.0] - 2026-12-31

### Added

- Flutter: `pickPhoto` and `cropPhoto` with free, square and round cropping.
- Flutter: `SingleImageUpload` and `MultiImageUpload` with metadata removal, a thumbnail, progress, stall detection, cancel and clean-up of files nobody refers to.
- Flutter: optional wait for the backend's verdict (`verdicts`), with `ImageRejectedException` naming the reason and the photo.
- Flutter: a photo that cannot be decoded is refused by default (`ImageUploadConfig.onUndecodable`).
- Functions: `screenImage` (Cloud Vision SafeSearch, EU by default), `parseImagePath`, `urlMatchesPath` and `countStrikes`.
