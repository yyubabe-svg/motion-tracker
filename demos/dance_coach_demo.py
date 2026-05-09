#!/usr/bin/env python3
"""Dance Coach Demo - Record and compare dance movements.

This demo allows you to:
1. Record a reference dance sequence
2. Perform the dance and get real-time comparison and scoring
3. Uses DTW (Dynamic Time Warping) for temporal alignment

Usage:
    python demos/dance_coach_demo.py [--camera CAMERA_ID]

Controls:
    - Press 'r' to start/stop recording reference
    - Press 'p' to start/stop practice (comparison mode)
    - Press 'c' to clear reference
    - Press 's' to save/load reference
    - Press 'q' to quit
"""

import sys
import argparse
from pathlib import Path
import time
import pickle
import cv2
import numpy as np
from collections import deque
from typing import List, Optional, Tuple

# Add parent directory to path
sys.path.insert(0, str(Path(__file__).parent.parent))

from src.backends.mediapipe_backend import MediaPipeBackend
from src.core.angle_calculator import AngleCalculator
from src.core.pose_estimator import PoseResult
from src.visualization.skeleton_renderer import SkeletonRenderer


class DanceSequence:
    """Store a sequence of poses for comparison."""

    def __init__(self, name: str = "Dance"):
        """Initialize dance sequence.

        Args:
            name: Name of the dance sequence
        """
        self.name = name
        self.poses: List[PoseResult] = []
        self.angles_history: List[dict] = []
        self.timestamps: List[float] = []

    def add_frame(self, pose: PoseResult, angles: dict, timestamp: float):
        """Add a frame to the sequence.

        Args:
            pose: Pose result
            angles: Calculated angles
            timestamp: Timestamp in seconds
        """
        self.poses.append(pose)
        self.angles_history.append(angles)
        self.timestamps.append(timestamp)

    def get_angle_sequence(self, joint_name: str) -> List[float]:
        """Get angle sequence for a specific joint.

        Args:
            joint_name: Joint name

        Returns:
            List of angles over time
        """
        return [
            angles.get(joint_name, 0) or 0
            for angles in self.angles_history
        ]

    def get_all_angle_sequences(self) -> dict:
        """Get all angle sequences.

        Returns:
            Dictionary mapping joint names to angle sequences
        """
        if not self.angles_history:
            return {}

        all_joints = set()
        for angles in self.angles_history:
            all_joints.update(angles.keys())

        return {
            joint: self.get_angle_sequence(joint)
            for joint in all_joints
        }

    def save(self, filepath: str):
        """Save sequence to file.

        Args:
            filepath: Path to save file
        """
        data = {
            'name': self.name,
            'angles_history': self.angles_history,
            'timestamps': self.timestamps,
        }
        with open(filepath, 'wb') as f:
            pickle.dump(data, f)

    @classmethod
    def load(cls, filepath: str):
        """Load sequence from file.

        Args:
            filepath: Path to load file

        Returns:
            DanceSequence instance
        """
        with open(filepath, 'rb') as f:
            data = pickle.load(f)

        sequence = cls(data['name'])
        sequence.angles_history = data['angles_history']
        sequence.timestamps = data['timestamps']
        return sequence

    def __len__(self):
        """Get sequence length."""
        return len(self.poses)


class DTWMatcher:
    """Dynamic Time Warping for sequence matching."""

    @staticmethod
    def dtw_distance(seq1: List[float], seq2: List[float]) -> float:
        """Calculate DTW distance between two sequences."""
        n, m = len(seq1), len(seq2)
        if n == 0 or m == 0:
            return float('inf')

        dtw_matrix = np.full((n + 1, m + 1), float('inf'))
        dtw_matrix[0, 0] = 0

        for i in range(1, n + 1):
            for j in range(1, m + 1):
                cost = abs(seq1[i - 1] - seq2[j - 1])
                dtw_matrix[i, j] = cost + min(
                    dtw_matrix[i - 1, j],
                    dtw_matrix[i, j - 1],
                    dtw_matrix[i - 1, j - 1],
                )
        return dtw_matrix[n, m]

    @staticmethod
    def dtw_path(seq1: List[float], seq2: List[float]):
        """Calculate DTW distance and return the warping path with per-frame deviations.

        Returns:
            (distance, aligned_pairs, per_frame_deviation)
            aligned_pairs: list of (ref_idx, practice_idx) tuples
            per_frame_deviation: dict mapping practice_idx -> deviation_°rees
        """
        n, m = len(seq1), len(seq2)
        if n == 0 or m == 0:
            return float('inf'), [], {}

        dtw_matrix = np.full((n + 1, m + 1), float('inf'))
        dtw_matrix[0, 0] = 0

        for i in range(1, n + 1):
            for j in range(1, m + 1):
                cost = abs(seq1[i - 1] - seq2[j - 1])
                dtw_matrix[i, j] = cost + min(
                    dtw_matrix[i - 1, j],
                    dtw_matrix[i, j - 1],
                    dtw_matrix[i - 1, j - 1],
                )

        # Backtrack to find warping path
        path = []
        i, j = n, m
        while i > 0 and j > 0:
            path.append((i - 1, j - 1))
            cur = dtw_matrix[i, j]
            left = dtw_matrix[i, j - 1]
            up = dtw_matrix[i - 1, j]
            diag = dtw_matrix[i - 1, j - 1]
            if diag <= left and diag <= up:
                i, j = i - 1, j - 1
            elif left <= up:
                j = j - 1
            else:
                i = i - 1
        while i > 0:
            path.append((i - 1, j))
            i -= 1
        while j > 0:
            path.append((i, j - 1))
            j -= 1
        path.reverse()

        # Per-frame deviation for practice video
        per_frame_dev = {}
        practice_dev_sum = {}
        practice_dev_count = {}

        for ref_idx, prac_idx in path:
            dev = abs(seq1[ref_idx] - seq2[prac_idx])
            if prac_idx not in practice_dev_sum:
                practice_dev_sum[prac_idx] = 0.0
                practice_dev_count[prac_idx] = 0
            practice_dev_sum[prac_idx] += dev
            practice_dev_count[prac_idx] += 1

        for idx in practice_dev_sum:
            per_frame_dev[idx] = practice_dev_sum[idx] / practice_dev_count[idx]

        return dtw_matrix[n, m], path, per_frame_dev

    @staticmethod
    def normalize_score(distance: float, seq_length: int) -> float:
        """Normalize DTW distance to 0-100 score."""
        if seq_length == 0:
            return 0
        normalized = distance / seq_length
        score = max(0, 100 - (normalized / 180 * 100))
        return score


class DanceCoach:
    """Dance coach for recording and comparing movements."""

    def __init__(self):
        """Initialize dance coach."""
        self.reference: Optional[DanceSequence] = None
        self.current: Optional[DanceSequence] = None
        self.angle_calculator = AngleCalculator(use_3d=True)
        self.matcher = DTWMatcher()

        # Key joints for comparison
        self.key_joints = [
            'left_elbow', 'right_elbow',
            'left_shoulder', 'right_shoulder',
            'left_knee', 'right_knee',
            'left_hip', 'right_hip',
        ]

    def start_recording_reference(self):
        """Start recording reference sequence."""
        self.reference = DanceSequence("Reference")

    def add_reference_frame(self, pose: PoseResult, timestamp: float):
        """Add frame to reference sequence.

        Args:
            pose: Pose result
            timestamp: Timestamp
        """
        if self.reference is not None:
            angles = self.angle_calculator.calculate_all_angles(pose)
            self.reference.add_frame(pose, angles, timestamp)

    def stop_recording_reference(self):
        """Stop recording reference sequence."""
        if self.reference and len(self.reference) > 0:
            print(f"[OK] Reference recorded: {len(self.reference)} frames")
        else:
            self.reference = None
            print("[!] Reference recording cancelled (no frames)")

    def start_practice(self):
        """Start practice sequence."""
        self.current = DanceSequence("Practice")

    def add_practice_frame(self, pose: PoseResult, timestamp: float):
        """Add frame to practice sequence.

        Args:
            pose: Pose result
            timestamp: Timestamp
        """
        if self.current is not None:
            angles = self.angle_calculator.calculate_all_angles(pose)
            self.current.add_frame(pose, angles, timestamp)

    def stop_practice(self):
        """Stop practice sequence."""
        self.current = None

    def compare_sequences(self) -> dict:
        """Compare current practice with reference.

        Returns:
            Dictionary with comparison results
        """
        if not self.reference or not self.current:
            return {'error': 'Missing reference or current sequence'}

        if len(self.reference) < 3 or len(self.current) < 3:
            return {'error': 'Sequences too short (need at least 3 frames)'}

        results = {}
        ref_angles = self.reference.get_all_angle_sequences()
        curr_angles = self.current.get_all_angle_sequences()

        # Compare each joint
        joint_scores = {}
        for joint in self.key_joints:
            if joint in ref_angles and joint in curr_angles:
                ref_seq = ref_angles[joint]
                curr_seq = curr_angles[joint]

                distance = self.matcher.dtw_distance(ref_seq, curr_seq)
                avg_len = (len(ref_seq) + len(curr_seq)) / 2
                score = self.matcher.normalize_score(distance, avg_len)

                joint_scores[joint] = {
                    'distance': distance,
                    'score': score,
                }

        # Calculate overall score
        if joint_scores:
            overall_score = np.mean([s['score'] for s in joint_scores.values()])
        else:
            overall_score = 0

        results['joint_scores'] = joint_scores
        results['overall_score'] = overall_score

        return results

    # ── Motion feature computation ──

    @staticmethod
    def _compute_velocity(seq: List[float], ts: List[float]) -> List[float]:
        """Angular velocity (°/s) from angle sequence."""
        if len(seq) < 2:
            return []
        vel = []
        for i in range(1, len(seq)):
            dt = ts[i] - ts[i - 1] if i < len(ts) else 1.0 / 30.0
            dt = max(dt, 0.001)
            vel.append((seq[i] - seq[i - 1]) / dt)
        return vel

    @staticmethod
    def _compute_accel(vel: List[float], ts: List[float]) -> List[float]:
        """Angular acceleration from velocity."""
        if len(vel) < 2:
            return []
        acc = []
        for i in range(1, len(vel)):
            dt = ts[i] - ts[i - 1] if i < len(ts) else 1.0 / 30.0
            dt = max(dt, 0.001)
            acc.append((vel[i] - vel[i - 1]) / dt)
        return acc

    @staticmethod
    def _peak_velocity(vel: List[float]) -> float:
        """Mean of top 10% velocity magnitudes (indicates power/snap)."""
        if not vel:
            return 0.0
        abs_vel = sorted([abs(v) for v in vel], reverse=True)
        top_n = max(1, len(abs_vel) // 10)
        return float(np.mean(abs_vel[:top_n]))

    @staticmethod
    def _range_of_motion(seq: List[float]) -> dict:
        """Range of motion stats."""
        if len(seq) < 2:
            return {'min': 0, 'max': 0, 'rom': 0}
        return {
            'min': float(np.min(seq)),
            'max': float(np.max(seq)),
            'rom': float(np.max(seq) - np.min(seq)),
        }

    @staticmethod
    def _smoothness(accel: List[float]) -> float:
        """Smoothness score: lower jerk variation = smoother.
        Returns 0-100 where higher = smoother."""
        if len(accel) < 2:
            return 100.0
        jerk = [(accel[i] - accel[i - 1]) for i in range(1, len(accel))]
        rms_jerk = np.sqrt(np.mean([j * j for j in jerk])) if jerk else 0
        # Normalize: 0 jerk → 100, high jerk → lower score
        score = 100.0 / (1.0 + rms_jerk / 500.0)
        return min(100.0, score)

    @staticmethod
    def _cross_correlation_lag(ref: List[float], other: List[float], max_lag: int = 15) -> dict:
        """Cross-correlation to detect timing lead/lag.
        Positive lag = other is behind ref (late)."""
        if len(ref) < max_lag * 2 or len(other) < max_lag * 2:
            return {'lag_frames': 0, 'lag_seconds': 0.0, 'correlation': 0.0, 'note': '节奏同步'}
        best_lag, best_corr = 0, -999
        half = min(max_lag, len(ref) // 3, len(other) // 3)
        for lag in range(-half, half + 1):
            if lag < 0:
                a = ref[-lag:]
                b = other[:lag]
            elif lag > 0:
                a = ref[:-lag]
                b = other[lag:]
            else:
                a, b = ref, other
            if len(a) < 2 or len(b) < 2:
                continue
            corr = np.corrcoef(a[:len(b)], b)[0, 1] if len(a) >= len(b) else np.corrcoef(a, b[:len(a)])[0, 1]
            if not np.isnan(corr) and corr > best_corr:
                best_corr, best_lag = corr, lag
        lag_sec = best_lag / 30.0
        if abs(best_lag) <= 2:
            note = '节奏精准同步'
        elif best_lag < 0:
            note = f'整体偏快约 {abs(lag_sec):.1f}s（抢拍）'
        else:
            note = f'整体偏慢约 {abs(lag_sec):.1f}s（拖拍）'
        return {'lag_frames': best_lag, 'lag_seconds': lag_sec, 'correlation': round(best_corr, 3), 'note': note}

    # ── Detailed comparison ──

    def detailed_compare(self) -> dict:
        """Full multi-dimensional dance analysis.

        Returns:
            overall_score, joint_scores, joint_timeline, worst_segments,
            power_analysis, rhythm_analysis, rom_analysis, smoothness_analysis,
            posture_stability
        """
        if not self.reference or not self.current:
            return {'error': 'Missing reference or current sequence'}
        if len(self.reference) < 3 or len(self.current) < 3:
            return {'error': 'Sequences too short'}

        ref_angles = self.reference.get_all_angle_sequences()
        curr_angles = self.current.get_all_angle_sequences()
        prac_ts = self.current.timestamps
        ref_ts = self.reference.timestamps

        joint_scores = {}
        joint_timeline = {}
        worst_segments = {}
        power_analysis = {}
        rom_analysis = {}
        smoothness_analysis = {}
        rhythm_analysis = {}

        for joint in self.key_joints:
            if joint not in ref_angles or joint not in curr_angles:
                continue

            ref_seq = ref_angles[joint]
            curr_seq = curr_angles[joint]
            distance, path, per_frame_dev = self.matcher.dtw_path(ref_seq, curr_seq)
            avg_len = (len(ref_seq) + len(curr_seq)) / 2
            score = self.matcher.normalize_score(distance, avg_len)
            joint_scores[joint] = {'distance': distance, 'score': score}

            # Timeline
            timeline = []
            for ref_idx, prac_idx in path:
                if prac_idx < len(curr_seq) and ref_idx < len(ref_seq):
                    dev = abs(curr_seq[prac_idx] - ref_seq[ref_idx])
                    ts = prac_ts[prac_idx] if prac_idx < len(prac_ts) else prac_idx / 30.0
                    timeline.append((ts, dev, ref_seq[ref_idx], curr_seq[prac_idx]))
            timeline.sort(key=lambda x: x[0])
            joint_timeline[joint] = timeline
            worst_segments[joint] = self._find_worst_segments(timeline)

            # ── Power: velocity comparison ──
            ref_vel = self._compute_velocity(ref_seq, ref_ts)
            curr_vel = self._compute_velocity(curr_seq, prac_ts)
            ref_peak = self._peak_velocity(ref_vel)
            curr_peak = self._peak_velocity(curr_vel)
            power_ratio = (curr_peak / ref_peak * 100) if ref_peak > 0 else 100
            power_analysis[joint] = {
                'ref_peak_vel': ref_peak,
                'prac_peak_vel': curr_peak,
                'power_ratio': power_ratio,
            }

            # ── Range of motion ──
            ref_rom = self._range_of_motion(ref_seq)
            curr_rom = self._range_of_motion(curr_seq)
            rom_ratio = (curr_rom['rom'] / ref_rom['rom'] * 100) if ref_rom['rom'] > 0 else 100
            rom_analysis[joint] = {
                'ref_rom': ref_rom['rom'],
                'prac_rom': curr_rom['rom'],
                'rom_ratio': rom_ratio,
                'ref_min': ref_rom['min'],
                'prac_min': curr_rom['min'],
                'ref_max': ref_rom['max'],
                'prac_max': curr_rom['max'],
            }

            # ── Smoothness ──
            ref_acc = self._compute_accel(ref_vel, ref_ts)
            curr_acc = self._compute_accel(curr_vel, prac_ts)
            ref_smooth = self._smoothness(ref_acc)
            prac_smooth = self._smoothness(curr_acc)
            smoothness_analysis[joint] = {
                'ref_smoothness': ref_smooth,
                'prac_smoothness': prac_smooth,
            }

            # ── Rhythm: cross-correlation of velocity ──
            rhythm_analysis[joint] = self._cross_correlation_lag(ref_vel, curr_vel)

        # ── Posture stability ──
        posture_stability = self._analyze_posture_stability()

        overall_score = float(np.mean([s['score'] for s in joint_scores.values()])) if joint_scores else 0

        return {
            'overall_score': overall_score,
            'joint_scores': joint_scores,
            'joint_timeline': joint_timeline,
            'worst_segments': worst_segments,
            'power_analysis': power_analysis,
            'rhythm_analysis': rhythm_analysis,
            'rom_analysis': rom_analysis,
            'smoothness_analysis': smoothness_analysis,
            'posture_stability': posture_stability,
        }

    def _analyze_posture_stability(self) -> dict:
        """Analyze posture stability: compare practice wobble vs reference."""
        if not self.current or not self.reference:
            return {}

        def posture_arrays(seq):
            h, b, s, hi = [], [], [], []
            for pose in seq.poses:
                p = self.angle_calculator.calculate_posture_metrics(pose)
                h.append(p.get('head_tilt') or 0)
                b.append(p.get('body_lean') or 0)
                s.append(p.get('shoulder_tilt') or 0)
                hi.append(p.get('hip_tilt') or 0)
            return np.array(h), np.array(b), np.array(s), np.array(hi)

        ref_h, ref_b, ref_s, ref_hi = posture_arrays(self.reference)
        prac_h, prac_b, prac_s, prac_hi = posture_arrays(self.current)

        def relative_stability(ref_arr, prac_arr):
            """Score: ratio of ref std to prac std, capped at 100."""
            if len(ref_arr) < 5 or len(prac_arr) < 5:
                return 100.0, 0.0, 0.0
            ref_std = float(np.std(ref_arr))
            prac_std = float(np.std(prac_arr))
            prac_mean = float(np.mean(prac_arr))
            if ref_std < 0.01:
                ref_std = 0.01
            # Score = how close prac variation is to ref variation
            ratio = min(ref_std, prac_std) / max(ref_std, prac_std)
            return ratio * 100.0, prac_mean, prac_std

        result = {}
        for key, ref_arr, prac_arr in [
            ('head_tilt', ref_h, prac_h),
            ('body_lean', ref_b, prac_b),
            ('shoulder_tilt', ref_s, prac_s),
            ('hip_tilt', ref_hi, prac_hi),
        ]:
            score, mean, std = relative_stability(ref_arr, prac_arr)
            result[key] = (score, mean, std)
        return result

    @staticmethod
    def _find_worst_segments(timeline, window_sec: float = 0.5, top_n: int = 3):
        """Find worst continuous segments from timeline data.

        Args:
            timeline: list of (timestamp, deviation, ref_angle, prac_angle)
            window_sec: sliding window size in seconds
            top_n: number of worst segments to return

        Returns:
            list of (start_sec, end_sec, avg_deviation, max_deviation)
        """
        if not timeline:
            return []

        # Find the approximate frame rate from timestamps
        if len(timeline) >= 2:
            avg_frame_gap = (timeline[-1][0] - timeline[0][0]) / len(timeline)
        else:
            avg_frame_gap = 1.0 / 30.0

        window_frames = max(3, int(window_sec / avg_frame_gap))

        segments = []
        for i in range(0, len(timeline) - window_frames + 1, max(1, window_frames // 3)):
            window = timeline[i:i + window_frames]
            deviations = [w[1] for w in window]
            avg_dev = float(np.mean(deviations))
            max_dev = float(np.max(deviations))
            start_sec = window[0][0]
            end_sec = window[-1][0]
            segments.append((start_sec, end_sec, avg_dev, max_dev))

        # Deduplicate: sort by avg deviation, pick non-overlapping top N
        segments.sort(key=lambda x: -x[2])
        picked = []
        used_ranges = []
        for seg in segments:
            s, e = seg[0], seg[1]
            overlaps = False
            for (us, ue) in used_ranges:
                if not (e < us or s > ue):
                    overlaps = True
                    break
            if not overlaps:
                picked.append(seg)
                used_ranges.append((s, e))
            if len(picked) >= top_n:
                break

        return picked

    def get_real_time_feedback(self, pose: PoseResult) -> dict:
        """Get real-time feedback by comparing with reference.

        Args:
            pose: Current pose

        Returns:
            Feedback dictionary
        """
        if not self.reference or len(self.reference) == 0:
            return {'error': 'No reference available'}

        # Get current angles
        current_angles = self.angle_calculator.calculate_all_angles(pose)

        # Find closest reference frame (simplified - use latest)
        ref_idx = min(len(self.reference) - 1, len(self.current or []))
        ref_angles = self.reference.angles_history[ref_idx]

        # Compare key joints
        feedback = {}
        for joint in self.key_joints:
            curr_angle = current_angles.get(joint)
            ref_angle = ref_angles.get(joint)

            if curr_angle is not None and ref_angle is not None:
                diff = abs(curr_angle - ref_angle)
                status = 'good' if diff < 15 else ('ok' if diff < 30 else 'bad')
                feedback[joint] = {
                    'current': curr_angle,
                    'reference': ref_angle,
                    'difference': diff,
                    'status': status,
                }

        return feedback


# ═══════════════════════════════════════════════════════════════
#  Professional dance coaching report
# ═══════════════════════════════════════════════════════════════

JOINT_DISPLAY = {
    'left_elbow': '左肘关节', 'right_elbow': '右肘关节',
    'left_shoulder': '左肩关节', 'right_shoulder': '右肩关节',
    'left_knee': '左膝关节', 'right_knee': '右膝关节',
    'left_hip': '左髋关节', 'right_hip': '右髋关节',
}

JOINT_DANCE_ADVICE = {
    'left_elbow': (
        '左臂弯曲幅度与参考有偏差。建议对着镜子做 8 拍的慢速分解练习，\n'
        '  重点关注肘关节在每个节拍中的角度控制；逐步加速到原速后再连贯练习。'
    ),
    'right_elbow': (
        '右臂动作的伸展/收回节奏不一致。建议单手扶墙练习右臂轨迹，\n'
        '  感受肩→肘→腕的链条传导，每次做 4 个八拍，再配合身体其他部位。'
    ),
    'left_shoulder': (
        '左肩开合幅度或发力时机偏差。注意检查是否耸肩、夹肩，\n'
        '  练习时先放松肩胛骨，用「提→开→沉」的呼吸节奏带动上肢。'
    ),
    'right_shoulder': (
        '右肩动作的空间感不足或与身体转向不协调。建议重点练习\n'
        '  locking/popping 中的肩部 isolations，每段 30 秒快慢交替。'
    ),
    'left_knee': (
        '左腿弯曲/伸直不够干净利落，或重心转换时膝盖晃动。\n'
        '  练习半蹲控腿：保持半蹲位 8 拍，感受膝盖稳定后逐步过渡到完整动作。'
    ),
    'right_knee': (
        '右膝盖角度变化与音乐重拍的同步性不足。建议跟节拍器单独\n'
        '  做下蹲-站起循环，确保膝盖角度在每个重拍上精准到位。'
    ),
    'left_hip': (
        '左髋带动躯干的幅度偏小，律动不明显。练习「8 字胯」\n'
        '  和「前顶/后翘」分解动作，放大髋部发力感，注意核心收紧。'
    ),
    'right_hip': (
        '右髋前后/左右摆动的幅度可以再夸张一些，增强舞蹈风格。\n'
        '  建议对着全身镜练习 body wave，将右髋作为发力起点带动全身。'
    ),
}


def _sec(t: float) -> str:
    return f"{int(t // 60):02d}:{t % 60:04.1f}"


def _grade_emoji(score: float) -> str:
    if score >= 95:
        return '🌟'
    elif score >= 85:
        return '✅'
    elif score >= 70:
        return '⚠️'
    return '❌'


def _power_label(ratio: float) -> str:
    if ratio >= 90:
        return '发力充足 👍'
    elif ratio >= 75:
        return '发力适中'
    elif ratio >= 60:
        return '发力偏弱 💪'
    return '发力不足 🔥'


def _rom_label(ratio: float) -> str:
    if ratio >= 90:
        return '幅度到位'
    elif ratio >= 75:
        return '幅度偏小 📐'
    return '幅度过小 ⚡'


def _smooth_label(prac: float, ref: float) -> str:
    diff = prac - ref
    if diff >= -5:
        return '流畅自然 🌊'
    elif diff >= -15:
        return '稍显僵硬'
    return '动作卡顿 🔗'


def print_dance_report(results: dict, reference_name: str, practice_name: str):
    """Print a comprehensive, multi-dimensional professional dance coaching report."""

    joint_scores = results['joint_scores']
    timeline = results.get('joint_timeline', {})
    power = results.get('power_analysis', {})
    rhythm = results.get('rhythm_analysis', {})
    rom = results.get('rom_analysis', {})
    smooth = results.get('smoothness_analysis', {})
    posture_stab = results.get('posture_stability', {})

    # ── Edge-trimmed stats ──
    def trimmed_devs(tl):
        if len(tl) < 20:
            return []
        trim = max(1, len(tl) // 20)
        return [d for _, d, _, _ in tl[trim:-trim]]

    all_trimmed = []
    for joint in joint_scores.keys():
        all_trimmed.extend(trimmed_devs(timeline.get(joint, [])))

    if all_trimmed:
        global_clean = sum(1 for d in all_trimmed if d < 10) / len(all_trimmed) * 100
        global_mean = float(np.mean(all_trimmed))
        global_p90 = float(np.percentile(all_trimmed, 90))
    else:
        global_clean = global_mean = global_p90 = 0

    overall = results['overall_score']

    # ── Header ──
    print()
    print("╔" + "═" * 66 + "╗")
    print("║" + "        🎯 舞蹈多维度综合分析报告".center(58) + "║")
    print("╠" + "═" * 66 + "╣")
    print(f"║  参考 : {reference_name:<54s}║")
    print(f"║  练习 : {practice_name:<54s}║")
    print("╚" + "═" * 66 + "╝")

    grades = [(95, 'S'), (85, 'A'), (70, 'B'), (55, 'C')]
    grade_letter = 'D'
    for th, gl in grades:
        if overall >= th:
            grade_letter = gl
            break

    # ── Multi-dimension score card ──
    # Compute dimension scores
    avg_power = float(np.mean([p.get('power_ratio', 100) for p in power.values()])) if power else 100
    avg_rom = float(np.mean([r.get('rom_ratio', 100) for r in rom.values()])) if rom else 100
    avg_smooth_prac = float(np.mean([s.get('prac_smoothness', 100) for s in smooth.values()])) if smooth else 100
    avg_smooth_ref = float(np.mean([s.get('ref_smoothness', 100) for s in smooth.values()])) if smooth else 100
    smooth_diff = avg_smooth_prac - avg_smooth_ref
    rhythm_lags = [r.get('lag_frames', 0) for r in rhythm.values()]
    avg_lag = float(np.mean([abs(l) for l in rhythm_lags])) if rhythm_lags else 0

    posture_vals = list(posture_stab.values()) if posture_stab else []
    avg_posture = float(np.mean([v[0] for v in posture_vals])) if posture_vals else 100

    print(f"\n  ┌{'─' * 62}┐")
    print(f"  │  综合评分: {overall:5.1f}/100  ({grade_letter}级)             "
          f"动作精准度: {global_clean:4.0f}% 干净帧  │")
    print(f"  ├{'─' * 62}┤")
    print(f"  │  维度            │  得分  │  评价                              │")
    print(f"  ├{'─' * 62}┤")

    dims = [
        ('动作准确性', overall, f'{grade_letter}级', '关节角度与参考的匹配程度'),
        ('发力质量', avg_power, _power_label(avg_power).split(' ')[0], '动作速度和爆发力'),
        ('动作幅度', avg_rom, _rom_label(avg_rom).split(' ')[0], '关节活动范围是否到位'),
        ('流畅度', max(0, 100 + smooth_diff), _smooth_label(avg_smooth_prac, avg_smooth_ref).split(' ')[0], '动作过渡是否自然'),
        ('节奏同步', max(0, 100 - abs(avg_lag) * 3), '同步' if abs(avg_lag) <= 2 else ('偏快' if avg_lag < 0 else '偏慢'), '与参考的时序一致性'),
        ('体态稳定', avg_posture, '稳定' if avg_posture >= 85 else '一般', '身体中轴是否平稳'),
    ]
    for name, val, status, desc in dims:
        bar_len = 16
        filled = int(val / 100 * bar_len)
        bar = '█' * filled + '░' * (bar_len - filled)
        print(f"  │  {name:10s}  {val:5.1f}  {bar}  {status:6s} │ {desc}")

    print(f"  └{'─' * 62}┘")

    # ── Per-joint detail table ──
    W = 66
    print()
    print("─" * W)
    print("  【一、各关节多维度分析】")
    print()
    header = f"  {'关节':<12s} {'准确度':<8s} {'发力':<10s} {'幅度':<10s} {'流畅度':<8s} {'节奏':<12s}"
    print(header)
    print(f"  {'─'*12} {'─'*8} {'─'*10} {'─'*10} {'─'*8} {'─'*12}")

    for joint in sorted(joint_scores.keys(), key=lambda j: joint_scores[j]['score']):
        name = JOINT_DISPLAY.get(joint, joint)
        js = joint_scores[joint]['score']
        pw = power.get(joint, {})
        rm = rom.get(joint, {})
        sm = smooth.get(joint, {})
        rh = rhythm.get(joint, {})

        pw_str = f"{pw.get('power_ratio', 100):.0f}% {_power_label(pw.get('power_ratio', 100)).split(' ')[-1]}"
        rm_str = f"{rm.get('rom_ratio', 100):.0f}% {_rom_label(rm.get('rom_ratio', 100)).split(' ')[-1]}"
        sm_str = f"{sm.get('prac_smoothness', 100):.0f}分 {_smooth_label(sm.get('prac_smoothness',100), sm.get('ref_smoothness',100)).split(' ')[-1]}"
        rh_str = rh.get('note', '同步')

        print(f"  {name:<12s} {js:4.1f}/100  {pw_str:<10s} {rm_str:<10s} {sm_str:<8s} {rh_str:<12s}")

    # ── Rhythm analysis ──
    print()
    print("─" * W)
    print("  【二、节奏与发力分析】")
    print()

    bad_rhythm = [(j, r) for j, r in rhythm.items() if abs(r.get('lag_frames', 0)) > 3]
    weak_power = [(j, p) for j, p in power.items() if p.get('power_ratio', 100) < 80]
    weak_rom = [(j, r) for j, r in rom.items() if r.get('rom_ratio', 100) < 80]

    if bad_rhythm:
        print(f"  ⏱ 节奏偏差关节（抢拍/拖拍）：")
        for j, r in bad_rhythm:
            name = JOINT_DISPLAY.get(j, j)
            print(f"    - {name}: {r.get('note', '')}")
        print()
    else:
        print(f"  ⏱ 整体节奏同步良好，未见明显抢拍或拖拍。")

    if weak_power:
        print(f"  💪 发力不足的关节：")
        for j, p in weak_power:
            name = JOINT_DISPLAY.get(j, j)
            ratio = p.get('power_ratio', 100)
            print(f"    - {name}: 发力仅为参考的 {ratio:.0f}%，建议加大该关节的动作速度")
        print()

    if weak_rom:
        print(f"  📐 动作幅度偏小的关节：")
        for j, r in weak_rom:
            name = JOINT_DISPLAY.get(j, j)
            ratio = r.get('rom_ratio', 100)
            prac_rom = r.get('prac_rom', 0)
            ref_rom = r.get('ref_rom', 0)
            print(f"    - {name}: 幅度 {prac_rom:.0f}° vs 参考 {ref_rom:.0f}°（{ratio:.0f}%），注意拉伸极限位")
        print()

    if not bad_rhythm and not weak_power and not weak_rom:
        print(f"  ✅ 节奏、发力、幅度三项均在正常范围，基本功扎实。")

    # ── Posture stability ──
    print()
    print("─" * W)
    print("  【三、体态与身体控制】")
    print()
    if posture_stab:
        for key, label in [('head_tilt', '头部稳定性'), ('body_lean', '躯干控制'), ('shoulder_tilt', '肩部水平'), ('hip_tilt', '髋部水平')]:
            if key in posture_stab:
                score, mean, std = posture_stab[key]
                if score >= 90:
                    s = '✓ 与参考一致'
                elif score >= 75:
                    s = '○ 略有偏差'
                else:
                    s = '△ 需加强控制'
                print(f"  {label:10s}  得分 {score:5.1f}  |  均值 {mean:+5.1f}°  |  波动 {std:4.0f}°  {s}")
    print()

    # ── Key problem moments ──
    print("─" * W)
    print("  【四、需要重点改进的片段】")
    print()

    all_spots = []
    for joint in joint_scores.keys():
        tl = timeline.get(joint, [])
        if len(tl) < 20:
            continue
        trim = len(tl) // 20
        inner = tl[trim:len(tl)-trim]
        worst = DanceCoach._find_worst_segments(inner)
        for seg in worst:
            start_sec, end_sec, avg_dev, max_dev = seg
            duration = end_sec - start_sec
            all_spots.append((joint, start_sec, end_sec, duration, avg_dev, max_dev))

    all_spots.sort(key=lambda x: -x[4])

    # Group spots by time proximity (within 1s = same "move")
    move_groups = []
    used = set()
    for i, spot in enumerate(all_spots):
        if i in used:
            continue
        j, s, e, d, a, m = spot
        group = [spot]
        for i2, spot2 in enumerate(all_spots):
            if i2 <= i or i2 in used:
                continue
            j2, s2, e2, d2, a2, m2 = spot2
            if abs(s - s2) < 1.0 or abs(e - e2) < 1.0:
                group.append(spot2)
                used.add(i2)
        used.add(i)
        move_groups.append(group)

    print(f"  {'#':<3s} {'时段':<14s} {'涉及关节':<24s} {'平均偏差':<10s} {'问题类型':<14s}")
    print(f"  {'─'*3} {'─'*14} {'─'*24} {'─'*10} {'─'*14}")

    for mi, group in enumerate(move_groups[:8]):
        joints_in = list(dict.fromkeys([JOINT_DISPLAY.get(g[0], g[0]) for g in group]))
        avg_devs = [g[4] for g in group]
        overall_avg = float(np.mean(avg_devs))
        s_min = min(g[1] for g in group)
        e_max = max(g[2] for g in group)

        # Classify problem type
        has_upper = any('肩' in j or '肘' in j for j in joints_in)
        has_lower = any('膝' in j or '髋' in j for j in joints_in)
        if has_upper and has_lower:
            ptype = '全身协调'
        elif has_upper:
            ptype = '上肢动作'
        elif has_lower:
            ptype = '下肢/重心'
        else:
            ptype = '局部细节'

        if overall_avg > 40:
            sev = '🔴 严重'
        elif overall_avg > 20:
            sev = '🟡 注意'
        else:
            sev = '🟢 微调'

        print(f"  {sev} {mi+1:<2d} {_sec(s_min)}-{_sec(e_max):<6s} {', '.join(joints_in[:3]):<24s} {overall_avg:4.1f}°     {ptype}")

    # ── Per-move coaching ──
    print()
    print("─" * W)
    print("  【五、针对性改正建议】")
    print()

    advice_count = 0
    for mi, group in enumerate(move_groups[:5]):
        if advice_count >= 5:
            break
        joints_in = list(dict.fromkeys([JOINT_DISPLAY.get(g[0], g[0]) for g in group]))
        avg_devs = [g[4] for g in group]
        overall_avg = float(np.mean(avg_devs))
        if overall_avg < 15:
            continue

        s_min = min(g[1] for g in group)
        e_max = max(g[2] for g in group)

        # Generate specific advice based on joint combination
        has_elbow = any('肘' in j for j in joints_in)
        has_shoulder = any('肩' in j for j in joints_in)
        has_knee = any('膝' in j for j in joints_in)
        has_hip = any('髋' in j for j in joints_in)

        advice_parts = []
        if has_shoulder and has_elbow:
            advice_parts.append('手臂整体框架偏差，注意从肩胛骨发力→肘关节延展的链条，先做大臂轨迹再精细到小臂角度')
        elif has_shoulder:
            advice_parts.append('肩部开合不到位，放松斜方肌，用背阔肌带动肩关节外展，避免耸肩代偿')
        elif has_elbow:
            advice_parts.append('肘关节弯曲角度不准，定位好大臂后用小臂做精确角度控制')

        if has_knee and has_hip:
            advice_parts.append('下肢重心转换不稳，先单练髋部发力带动膝盖的链条，半蹲位控住 8 拍再衔接完整下蹲')
        elif has_knee:
            advice_parts.append('膝盖角度偏离，注意重心放在前脚掌，膝盖对准脚尖方向，避免内扣或外翻')
        elif has_hip:
            advice_parts.append('髋部幅度不足，练习isolations时先放大到极限再收回到准确位置')

        if has_upper and has_lower:
            advice_parts.append('上下半身协调性不足，建议先分段练习：上肢轨迹 → 下肢重心 → 合起来慢速连贯')

        if not advice_parts:
            advice_parts.append('对照参考视频慢速练习该片段，重点关注关节角度精准到位')

        advice_count += 1
        print(f"  📍 动作 #{advice_count}：{_sec(s_min)} — {_sec(e_max)}（{', '.join(joints_in[:4])}）")
        print(f"     偏差 {overall_avg:.0f}° | 练习方法：")
        for ap in advice_parts:
            print(f"     → {ap}")
        print()

    # ── Training plan ──
    print("─" * W)
    print("  【六、训练计划】")
    print()

    # Pick top 3 weakest joints (or all if < 3)
    sorted_by_score = sorted(joint_scores.items(), key=lambda x: x[1]['score'])
    priority_joints = [j for j, s in sorted_by_score if s['score'] < 92] or [sorted_by_score[0][0], sorted_by_score[1][0]]
    priority_times = []
    for group in move_groups[:3]:
        s_min = min(g[1] for g in group)
        e_max = max(g[2] for g in group)
        priority_times.append((s_min, e_max))

    print(f"  每日练习清单（15-20 分钟）：")
    print()
    print(f"  1. 热身 + 基础框架（3min）")
    print(f"     - 对着镜子检查{', '.join(JOINT_DISPLAY.get(j, j) for j in priority_joints[:3])}的基本位/发力感")
    print()
    if priority_times:
        print(f"  2. 问题片段反复练习（10min）")
        for i, (s, e) in enumerate(priority_times[:2]):
            print(f"     - 片段{i+1} [{_sec(s)}-{_sec(e)}]：先用 0.5x 慢速做 10 遍，确保每帧到位")
            print(f"       再用 0.75x 做 10 遍，最后原速 5 遍")
    print()
    print(f"  3. 全舞连贯（5min）")
    print(f"     - 录视频 → 用本工具对比 → 追踪进步曲线")
    print()

    dim_scores = [overall, avg_power, avg_rom, max(0, 100+smooth_diff), max(0, 100-abs(avg_lag)*3), avg_posture]
    avg_dim = float(np.mean(dim_scores))

    print("─" * W)
    print(f"  多维度综合: {avg_dim:.1f}/100  |  动作精准: {global_clean:.0f}%  |  P90: {global_p90:.0f}°")
    print("─" * W)


def parse_args():
    """Parse command line arguments."""
    parser = argparse.ArgumentParser(description='Dance Coach demo')
    parser.add_argument('--camera', type=int, default=0, help='Camera device ID')
    parser.add_argument('--video', type=str, default=None, help='Use video file instead of webcam')
    parser.add_argument('--reference-video', type=str, default=None, help='Auto-load reference from video file')
    parser.add_argument('--fps', type=float, default=0, help='Playback FPS (0 = original speed)')
    return parser.parse_args()


def process_video_to_sequence(video_path: str, estimator: MediaPipeBackend, calculator: AngleCalculator) -> DanceSequence:
    """Process an entire video file into a DanceSequence (auto mode, no display)."""
    cap = cv2.VideoCapture(video_path)
    if not cap.isOpened():
        raise RuntimeError(f"Cannot open video: {video_path}")

    sequence = DanceSequence(Path(video_path).stem)
    total_frames = int(cap.get(cv2.CAP_PROP_FRAME_COUNT))
    fps = cap.get(cv2.CAP_PROP_FPS)
    frame_idx = 0

    print(f"Processing video: {video_path}")
    print(f"  Total frames: {total_frames}, FPS: {fps:.1f}")

    while True:
        ret, frame = cap.read()
        if not ret:
            break

        pose_result = estimator.process_frame(frame)
        if pose_result and pose_result.is_valid():
            angles = calculator.calculate_all_angles(pose_result)
            timestamp = frame_idx / fps if fps > 0 else frame_idx / 30.0
            sequence.add_frame(pose_result, angles, timestamp)

        frame_idx += 1
        if frame_idx % 30 == 0:
            print(f"  Processed: {frame_idx}/{total_frames} frames ({len(sequence)} valid poses)")

    cap.release()
    print(f"  Done: {len(sequence)} valid pose frames extracted")
    return sequence


def main():
    """Main demo function."""
    args = parse_args()

    print("=" * 60)
    print("Motion Tracker - Dance Coach Demo")
    print("=" * 60)

    use_video = args.video is not None
    use_ref_video = args.reference_video is not None

    if use_video:
        print(f"\nVideo mode: {args.video}")
    else:
        print("\nControls:")
        print("  'r' - Start/Stop recording reference")
        print("  'p' - Start/Stop practice (comparison)")
        print("  'c' - Clear reference")
        print("  's' - Save reference to file")
        print("  'l' - Load reference from file")
        print("  'q' - Quit")
    print("=" * 60)

    estimator = MediaPipeBackend(model_complexity=1)
    if not estimator.initialize():
        print("[ERROR] Failed to initialize pose estimator")
        return 1

    renderer = SkeletonRenderer()
    coach = DanceCoach()

    # --- Auto-load reference from video ---
    if use_ref_video:
        print(f"\n[Auto] Loading reference from video: {args.reference_video}")
        try:
            ref_seq = process_video_to_sequence(args.reference_video, estimator, coach.angle_calculator)
            if len(ref_seq) < 2:
                print("[ERROR] Reference video produced too few valid poses")
                estimator.release()
                return 1
            coach.reference = ref_seq
            print(f"[OK] Reference ready: {len(coach.reference)} frames\n")
        except Exception as e:
            print(f"[ERROR] Failed to process reference video: {e}")
            estimator.release()
            return 1

    # --- Auto mode: if both reference and video provided, compare directly ---
    if use_video and coach.reference is not None:
        print(f"[Auto] Processing practice video: {args.video}")
        try:
            practice_seq = process_video_to_sequence(args.video, estimator, coach.angle_calculator)
        except Exception as e:
            print(f"[ERROR] Failed to process video: {e}")
            estimator.release()
            return 1

        if len(practice_seq) < 2:
            print("[ERROR] Practice video produced too few valid poses")
            estimator.release()
            return 1

        coach.current = practice_seq

        # Run detailed comparison with DTW path analysis
        results = coach.detailed_compare()
        if 'error' in results:
            print(f"[!] {results['error']}")
        else:
            print_dance_report(
                results,
                reference_name=coach.reference.name,
                practice_name=coach.current.name,
            )

        estimator.release()
        return 0

    # --- Interactive mode (webcam or single video) ---
    if use_video:
        cap = cv2.VideoCapture(args.video)
        video_fps = cap.get(cv2.CAP_PROP_FPS)
        spf = 1.0 / video_fps if args.fps == 0 else 1.0 / args.fps
        total_frames = int(cap.get(cv2.CAP_PROP_FRAME_COUNT))
        print(f"Video: {total_frames} frames, playback ~{1/spf:.1f} FPS")
    else:
        cap = cv2.VideoCapture(args.camera)
        cap.set(cv2.CAP_PROP_FRAME_WIDTH, 1280)
        cap.set(cv2.CAP_PROP_FRAME_HEIGHT, 720)
        spf = 0.03  # ~33ms for webcam

    # State
    recording_reference = False
    practicing = False
    start_time = None

    try:
        while True:
            loop_start = time.time()

            ret, frame = cap.read()
            if not ret:
                if use_video:
                    print("\n[OK] Video ended")
                    # If practicing, auto-compare
                    if practicing and coach.reference and coach.current:
                        coach.stop_practice()
                        practicing = False
                        results = coach.compare_sequences()
                        if 'error' not in results:
                            print("\n" + "=" * 50)
                            print("         DANCE COMPARISON RESULTS")
                            print("=" * 50)
                            print(f"  Overall Score: {results['overall_score']:.1f} / 100")
                            for joint, scores in results['joint_scores'].items():
                                joint_name = joint.replace('_', ' ').title()
                                print(f"  {joint_name:20s}: {scores['score']:5.1f}/100")
                            print("=" * 50)
                    break
                else:
                    break

            if not use_video:
                frame = cv2.flip(frame, 1)

            # Process pose
            pose_result = estimator.process_frame(frame)

            if pose_result and pose_result.is_valid():
                # Render skeleton
                frame = renderer.render(frame, pose_result)

                # Handle recording/practicing
                current_time = time.time()

                if recording_reference:
                    if start_time is None:
                        start_time = current_time
                    timestamp = current_time - start_time
                    coach.add_reference_frame(pose_result, timestamp)

                    cv2.putText(frame,
                        f"RECORDING REFERENCE: {len(coach.reference)} frames",
                        (10, 40), cv2.FONT_HERSHEY_SIMPLEX, 0.8, (0, 0, 255), 2)

                elif practicing:
                    if start_time is None:
                        start_time = current_time
                    timestamp = current_time - start_time
                    coach.add_practice_frame(pose_result, timestamp)

                    feedback = coach.get_real_time_feedback(pose_result)

                    cv2.putText(frame,
                        f"PRACTICE MODE: {len(coach.current)} frames",
                        (10, 40), cv2.FONT_HERSHEY_SIMPLEX, 0.8, (0, 255, 0), 2)

                    if 'error' not in feedback:
                        y_offset = 80
                        for joint, info in feedback.items():
                            if info['status'] == 'good':
                                color = (0, 255, 0)
                                marker = "[OK]"
                            elif info['status'] == 'ok':
                                color = (0, 165, 255)
                                marker = "[~]"
                            else:
                                color = (0, 0, 255)
                                marker = "[!]"

                            joint_name = joint.replace('_', ' ').title()
                            text = f"{marker} {joint_name}: {info['difference']:.0f}° off"
                            cv2.putText(frame, text, (10, y_offset),
                                cv2.FONT_HERSHEY_SIMPLEX, 0.5, color, 1)
                            y_offset += 25

                else:
                    if coach.reference:
                        status = f"Reference ready: {len(coach.reference)} frames"
                        color = (0, 255, 0)
                    else:
                        status = "Press 'r' to record reference"
                        color = (0, 165, 255)

                    cv2.putText(frame, status, (10, 40),
                        cv2.FONT_HERSHEY_SIMPLEX, 0.8, color, 2)

            # Display
            cv2.imshow('Dance Coach', frame)

            # Keyboard input
            if use_video:
                # In video mode, use longer wait to respect frame rate
                elapsed = time.time() - loop_start
                wait_ms = max(1, int((spf - elapsed) * 1000))
                key = cv2.waitKey(wait_ms) & 0xFF
            else:
                key = cv2.waitKey(1) & 0xFF

            if key == ord('q'):
                break

            elif key == ord('r'):
                if recording_reference:
                    coach.stop_recording_reference()
                    recording_reference = False
                    start_time = None
                else:
                    coach.start_recording_reference()
                    recording_reference = True
                    start_time = None
                    print("[OK] Recording reference...")

            elif key == ord('p'):
                if not coach.reference:
                    print("[!] Please record reference first (press 'r')")
                elif practicing:
                    coach.stop_practice()
                    practicing = False
                    start_time = None
                    results = coach.compare_sequences()
                    if 'error' in results:
                        print(f"[!] {results['error']}")
                    else:
                        print("\n" + "=" * 50)
                        print("         DANCE COMPARISON RESULTS")
                        print("=" * 50)
                        print(f"  Overall Score: {results['overall_score']:.1f} / 100")
                        print("\n  Joint Scores:")
                        for joint, scores in results['joint_scores'].items():
                            joint_name = joint.replace('_', ' ').title()
                            print(f"    {joint_name:20s}: {scores['score']:5.1f}/100")
                        print("=" * 50)
                else:
                    coach.start_practice()
                    practicing = True
                    start_time = None
                    print("[OK] Practice mode started...")

            elif key == ord('c'):
                coach.reference = None
                print("[OK] Reference cleared")

            elif key == ord('s'):
                if coach.reference:
                    filepath = "dance_reference.pkl"
                    coach.reference.save(filepath)
                    print(f"[OK] Reference saved to {filepath}")
                else:
                    print("[!] No reference to save")

            elif key == ord('l'):
                try:
                    filepath = "dance_reference.pkl"
                    coach.reference = DanceSequence.load(filepath)
                    print(f"[OK] Reference loaded ({len(coach.reference)} frames)")
                except Exception as e:
                    print(f"[!] Failed to load reference: {e}")

    finally:
        cap.release()
        cv2.destroyAllWindows()
        estimator.release()

    return 0


if __name__ == '__main__':
    sys.exit(main())
