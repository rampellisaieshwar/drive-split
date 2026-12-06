# Drive Split

A native macOS utility for copying files to drives with a per-file size limit. Drive Split detects FAT volumes, splits oversized files and verifies the copied file data with SHA-256.

[Download Drive Split](https://rampellisaieshwar.github.io/drive-split/) · [Releases](https://github.com/rampellisaieshwar/drive-split/releases)

## Using the app

1. Unzip the release and open Drive Split on macOS 13 or later (Apple silicon or Intel). The build is locally signed and macOS may ask for approval.
2. Choose a source file and a destination folder. Automatic uses the detected limit. For an unfamiliar filesystem, choose a preset or enter a custom maximum size.
3. Files that fit copy directly. For larger files, Restore after transfer can reassemble the original on a destination that supports the full size. Choose a different restore folder to keep the parts on the transfer drive.
4. For a later restore, keep Restore.drivesplit beside the numbered parts. Select the manifest in the Restore tab to reconstruct the original file contents.

For individually playable MKV segments, turn off Restore after transfer and enable playable movie parts. This feature uses FFmpeg and ffprobe from Homebrew and needs temporary space roughly equal to the movie size. Audio and video streams are copied without re-encoding. Chapter markers are omitted. Regular splitting and restoration work without FFmpeg.

Drive Split handles individual files. Exact restoration preserves file contents. Finder tags, resource forks and extended attributes are outside the scope of restoration.

## Building

Open Drive Split.xcodeproj in Xcode, select My Mac and run the Drive Split scheme. The download page is served from docs/ on the main branch.
