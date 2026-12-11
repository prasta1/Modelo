<!-- Thank you for contributing! Please keep PRs small and reviewable in full — split large changes into focused, incremental PRs. -->

## Summary

<!-- What does this PR do, and why? Link related issues with "Fixes #123" if applicable. -->

## Changes

-

## Verification

<!-- How was this tested? Paste the command(s) used. -->

```bash
xcodegen generate
xcodebuild -project Modelo.xcodeproj -scheme Modelo -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO build
```
