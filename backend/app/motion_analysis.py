"""Motion analysis services built on top of Motion Tracker core."""

from pathlib import Path
from typing import Iterable, List, Tuple

import numpy as np

from src.backends.mediapipe_backend import MediaPipeBackend
from src.core.pose_estimator import PoseResult
from src.core.angle_calculator import AngleCalculator
from demos.dance_coach_demo import DanceSequence


def frames_to_dance_sequence(
    frames: Iterable[np.ndarray],
    max_frames: int = 300,
    model_complexity: int = 1,
) -> Tuple[DanceSequence, List[PoseResult]]:
    """Convert a sequence of frames into a DanceSequence using MediaPipe backend.

    Args:
        frames: Iterable of BGR frames.
        max_frames: Hard cap on processed frames to bound compute time.
        model_complexity: MediaPipe model complexity (0=lite, 1=full, 2=heavy).

    Returns:
        (dance_sequence, pose_results_list)
    """
    estimator = MediaPipeBackend(model_complexity=model_complexity)
    if not estimator.initialize():
        raise RuntimeError("Failed to initialize MediaPipeBackend")

    angle_calculator = AngleCalculator(use_3d=True)
    sequence = DanceSequence("FromVideo")
    poses: List[PoseResult] = []

    try:
        timestamp = 0.0
        frame_interval = 1.0 / 30.0  # assume ~30 FPS logical timeline

        for idx, frame in enumerate(frames):
            if idx >= max_frames:
                break

            pose_result = estimator.process_frame(frame)
            if pose_result is None or not pose_result.is_valid():
                # Skip frames without a valid pose
                timestamp += frame_interval
                continue

            angles = angle_calculator.calculate_all_angles(pose_result)
            sequence.add_frame(pose_result, angles, timestamp)
            poses.append(pose_result)

            timestamp += frame_interval

    finally:
        estimator.release()

    return sequence, poses


def ensure_reference_storage(base_dir: Path) -> Path:
    """Return directory for storing reference dance sequences."""
    ref_dir = base_dir / "references"
    ref_dir.mkdir(parents=True, exist_ok=True)
    return ref_dir

