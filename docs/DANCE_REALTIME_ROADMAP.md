## Real-time Dance Coaching Roadmap

This document outlines how to evolve from offline video analysis
to real-time camera-based dance coaching.

### Phase 1 – Offline (Current MVP)

- Algorithm runs on the server:
  - Pose estimation using `MediaPipeBackend` (single person, 33 keypoints).
  - Angle computation using `AngleCalculator`.
  - Sequence comparison using `DanceSequence` + `DTWMatcher`.
- Client workflow:
  - Record short clip → upload → wait for JSON report.

### Phase 2 – Low-FPS Cloud “Real-time”

Goal: approximate real-time feedback using the existing Python backend.

- **Client side**
  - Instead of recording a full clip, the app can:
    - Capture a short segment every N frames (e.g. 1 frame per 5–10 frames).
    - Chunk frames into small video segments (e.g. 1–2 seconds).
    - Upload segments continuously to a streaming-like endpoint.
  - The UI shows:
    - Last known per-joint status (good/ok/bad) with some latency.

- **Server side**
  - New endpoint (conceptual): `/dance/stream-analyze`
    - Accepts short segments or even raw frames.
    - Reuses:
      - `MediaPipeBackend` for pose detection.
      - `AngleCalculator` for angles.
      - A live `DanceCoach`-like state machine to accumulate sequences.
    - Returns:
      - Per-joint angle difference compared to the same reference sequence.
      - Simplified statuses for joints (`good/ok/bad`).

### Phase 3 – On-device Real-time (iOS / Android)

Goal: move pose estimation and comparison fully onto the device.

- **Pose estimation on device**
  - iOS:
    - Use Apple Vision / ARKit / CoreML Pose models.
  - Android:
    - Use MediaPipe Tasks / ML Kit / TensorFlow Lite pose models.

- **Reuse Motion Tracker algorithms**
  - Port the following Python logic to the mobile language:
    - Angle calculation (`AngleCalculator.calculate_angle_3points`, joint definitions).
    - Sequence storage (`DanceSequence` equivalent: store angle histories and timestamps).
    - DTW (`DTWMatcher.dtw_distance` and `normalize_score`).
    - Simple scoring and feedback rules (e.g. threshold-based `good/ok/bad`).

- **Architecture**

```mermaid
flowchart LR
  camera[MobileCamera] --> mobilePose[MobilePoseEstimator]
  mobilePose --> mobileAngles[MobileAngleCalculator]
  mobileAngles --> mobileSequence[MobileDanceSequence]
  mobileSequence --> mobileDTW[MobileDTWMatcher]
  mobileDTW --> mobileUI[RealtimeFeedbackUI]
```

### Phase 4 – Hybrid & Advanced Features

- **Hybrid mode**
  - Critical real-time feedback is computed on-device.
  - Detailed analysis (timeline heatmaps, progress history) can be offloaded to the server using uploaded sequences or summarized angle data.

- **Advanced features**
  - Multi-person comparison.
  - Beat/rhythm detection and synchronization feedback.
  - Progress tracking over weeks or months.
  - Export annotated videos (overlay skeleton & key feedback).

