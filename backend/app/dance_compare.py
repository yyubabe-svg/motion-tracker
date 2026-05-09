"""Dance comparison utilities built on top of DanceSequence and DTWMatcher."""

from dataclasses import dataclass
from pathlib import Path
from typing import Dict, Tuple

import numpy as np

from demos.dance_coach_demo import DanceSequence, DTWMatcher, DanceCoach


KEY_JOINTS = [
    "left_elbow",
    "right_elbow",
    "left_shoulder",
    "right_shoulder",
    "left_knee",
    "right_knee",
    "left_hip",
    "right_hip",
]


@dataclass
class DanceComparisonResult:
    overall_score: float
    joint_scores: Dict[str, Dict[str, float]]


def compare_sequences(
    reference: DanceSequence,
    practice: DanceSequence,
) -> DanceComparisonResult:
    """Compare two dance sequences similarly to DanceCoach.compare_sequences."""
    # 放宽最少有效帧数，从 10 改为 3，与 API 层保持一致
    if len(reference) < 3 or len(practice) < 3:
        raise ValueError("Sequences too short (need at least 3 valid frames)")

    matcher = DTWMatcher()

    ref_angles = reference.get_all_angle_sequences()
    curr_angles = practice.get_all_angle_sequences()

    joint_scores: Dict[str, Dict[str, float]] = {}

    for joint in KEY_JOINTS:
        if joint in ref_angles and joint in curr_angles:
            ref_seq = ref_angles[joint]
            curr_seq = curr_angles[joint]

            distance = matcher.dwt_distance(ref_seq, curr_seq) if hasattr(
                matcher, "dwt_distance"
            ) else matcher.dtw_distance(ref_seq, curr_seq)
            avg_len = (len(ref_seq) + len(curr_seq)) / 2
            score = matcher.normalize_score(distance, avg_len)

            joint_scores[joint] = {
                "distance": float(distance),
                "score": float(score),
            }

    if joint_scores:
        overall_score = float(np.mean([s["score"] for s in joint_scores.values()]))
    else:
        overall_score = 0.0

    return DanceComparisonResult(overall_score=overall_score, joint_scores=joint_scores)


def load_reference_sequence(ref_dir: Path, name: str) -> DanceSequence:
    """Load a previously saved reference DanceSequence by name."""
    filepath = ref_dir / f"{name}.pkl"
    if not filepath.exists():
        raise FileNotFoundError(f"Reference sequence not found: {filepath}")
    return DanceSequence.load(str(filepath))


def save_reference_sequence(ref_dir: Path, name: str, sequence: DanceSequence) -> Path:
    """Save a reference DanceSequence under a given name."""
    filepath = ref_dir / f"{name}.pkl"
    sequence.save(str(filepath))
    return filepath

