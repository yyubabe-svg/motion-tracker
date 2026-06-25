# iOS Local Device Testing Troubleshooting

## Symptom

Xcode shows:

```text
Build input files cannot be found
```

for files under:

```text
MotionTracker-iOS/MotionTrackerDance/MotionTrackerDance/...
```

## Most likely cause

The local Mac checkout is not on the latest feature branch commit, or Xcode is still using stale DerivedData after files were restored.

The Xcode project references these model files:

```text
MotionTrackerDance/Models/Keypoint.swift
MotionTrackerDance/Models/PoseResult.swift
MotionTrackerDance/Models/DanceSequence.swift
MotionTrackerDance/Models/ComparisonResult.swift
MotionTrackerDance/Models/ProcessedVideo.swift
```

They must exist locally before building.

## Fix local checkout

From the repository root on your Mac:

```bash
cd /Users/yuma/Documents/pythonprac/motion-tracker-yyubabe
git fetch origin cursor/growth-paywall-coach-copy-01c3
git checkout cursor/growth-paywall-coach-copy-01c3
git pull origin cursor/growth-paywall-coach-copy-01c3
```

Verify the restored model files exist:

```bash
ls MotionTracker-iOS/MotionTrackerDance/MotionTrackerDance/Models
```

Expected files:

```text
ComparisonResult.swift
DanceSequence.swift
Keypoint.swift
PoseResult.swift
ProcessedVideo.swift
```

## Clear stale Xcode build state

1. Quit Xcode.
2. Remove DerivedData for the app:

```bash
rm -rf ~/Library/Developer/Xcode/DerivedData/MotionTrackerDance-*
```

3. Reopen:

```bash
open MotionTracker-iOS/MotionTrackerDance/MotionTrackerDance.xcodeproj
```

4. In Xcode, run:
   - Product -> Clean Build Folder
   - Then build/run on the device again.

## If the error remains

In Xcode's Issue Navigator, copy the full missing file path. If it is one of the five `Models/*.swift` files above, the local checkout is still not on the latest branch commit. If it is a different file, check whether that file exists under `MotionTracker-iOS/MotionTrackerDance/MotionTrackerDance`.
