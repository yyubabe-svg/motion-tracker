#!/usr/bin/env python3
"""Multi-person dance scoring: detect, track, and score each person in a video.

Usage:
    python demos/dance_multi_person.py --video standard.mp4 --reference target.mp4
    python demos/dance_multi_person.py --video standard.mp4 --reference target.mp4 --num-people 3
"""

import sys
import argparse
from pathlib import Path
import cv2
import numpy as np
from typing import List, Optional, Dict, Tuple
from collections import defaultdict

sys.path.insert(0, str(Path(__file__).parent.parent))

from src.backends.mediapipe_backend import MediaPipeBackend
from src.core.angle_calculator import AngleCalculator
from src.core.pose_estimator import PoseResult
from demos.dance_coach_demo import (
    DanceSequence, DTWMatcher, DanceCoach, process_video_to_sequence,
    print_dance_report,
)


# ═══════════════════════════════════════════════════════════════
#  Person Tracker — match poses across frames to maintain identity
# ═══════════════════════════════════════════════════════════════

class PersonTracker:
    """Track multiple people across video frames by torso midpoint proximity."""

    def __init__(self, max_distance: float = 0.15):
        self.tracks: Dict[int, dict] = {}
        self.next_id = 0
        self.max_distance = max_distance
        self.frame_idx = 0

    def _torso_position_label(self, avg_x: float) -> str:
        """Classify position in frame."""
        if avg_x < 0.33:
            return '左侧'
        elif avg_x < 0.62:
            return '中间'
        else:
            return '右侧'

    @staticmethod
    def _torso_height_label(torso_y: float) -> str:
        """Rough height/row position. In image coords, larger y = lower = closer to camera."""
        if torso_y > 0.62:
            return '前排'
        elif torso_y > 0.40:
            return '中排'
        else:
            return '后排'

    def get_torso_center(self, pose: PoseResult) -> Optional[np.ndarray]:
        """Get torso midpoint from pose (average of shoulder and hip midpoints)."""
        ls = pose.get_keypoint('left_shoulder')
        rs = pose.get_keypoint('right_shoulder')
        lh = pose.get_keypoint('left_hip')
        rh = pose.get_keypoint('right_hip')
        points = [kp for kp in [ls, rs, lh, rh] if kp is not None and kp.visibility > 0.3]
        if len(points) < 2:
            return None
        return np.array([np.mean([p.x for p in points]), np.mean([p.y for p in points])])

    def update(self, poses: List[PoseResult]) -> Dict[int, PoseResult]:
        """Assign track IDs to detected poses. Returns {track_id: pose}."""
        if not poses:
            return {}

        # Get torso centers for all detections
        det_centers = []
        for p in poses:
            c = self.get_torso_center(p)
            det_centers.append(c if c is not None else np.array([0.5, 0.5]))

        # First frame: assign all as new tracks
        if not self.tracks:
            for i, pose in enumerate(poses):
                tid = self.next_id
                self.next_id += 1
                self.tracks[tid] = {
                    'last_pose': pose,
                    'last_center': det_centers[i],
                    'frames_seen': 1,
                    'pos_x_sum': float(det_centers[i][0]),
                    'pos_y_sum': float(det_centers[i][1]),
                    'pos_count': 1,
                    'first_frame': self.frame_idx,
                    'last_frame': self.frame_idx,
                }
            self.frame_idx += 1
            return {tid: self.tracks[tid]['last_pose'] for tid in self.tracks}

        # Greedy matching: each detection matched to nearest available track
        track_ids = list(self.tracks.keys())
        pairs = []
        for di in range(len(poses)):
            for tid in track_ids:
                last_c = self.tracks[tid]['last_center']
                dist = np.linalg.norm(det_centers[di] - last_c)
                pairs.append((dist, tid, di))

        pairs.sort()
        used_tracks = set()
        used_dets = set()
        assignments = {}

        for dist, tid, di in pairs:
            if tid in used_tracks or di in used_dets:
                continue
            if dist > self.max_distance:
                continue
            used_tracks.add(tid)
            used_dets.add(di)
            assignments[tid] = poses[di]

        # Update matched tracks
        for tid, pose in assignments.items():
            c = self.get_torso_center(pose)
            self.tracks[tid]['last_pose'] = pose
            if c is not None:
                self.tracks[tid]['last_center'] = c
                self.tracks[tid]['pos_x_sum'] = self.tracks[tid].get('pos_x_sum', 0) + c[0]
                self.tracks[tid]['pos_y_sum'] = self.tracks[tid].get('pos_y_sum', 0) + c[1]
                self.tracks[tid]['pos_count'] = self.tracks[tid].get('pos_count', 0) + 1
            self.tracks[tid]['frames_seen'] += 1
            self.tracks[tid]['last_frame'] = self.frame_idx

        # Create new tracks for unmatched detections
        for di, pose in enumerate(poses):
            if di not in used_dets:
                tid = self.next_id
                self.next_id += 1
                self.tracks[tid] = {
                    'last_pose': pose,
                    'last_center': det_centers[di],
                    'frames_seen': 1,
                    'pos_x_sum': float(det_centers[di][0]),
                    'pos_y_sum': float(det_centers[di][1]),
                    'pos_count': 1,
                    'first_frame': self.frame_idx,
                    'last_frame': self.frame_idx,
                }
                assignments[tid] = pose

        self.frame_idx += 1
        return assignments

    def get_reliable_tracks(self, min_frames: int = 30) -> List[int]:
        """Return track IDs that have been seen for at least min_frames."""
        return [tid for tid, t in self.tracks.items() if t['frames_seen'] >= min_frames]

    def get_track_info(self, track_id: int, fps: float = 30.0) -> dict:
        """Return descriptive info for a track."""
        t = self.tracks.get(track_id)
        if not t:
            return {}
        avg_x = t.get('pos_x_sum', 0.5) / max(t.get('pos_count', 1), 1)
        avg_y = t.get('pos_y_sum', 0.5) / max(t.get('pos_count', 1), 1)
        first = t.get('first_frame', 0)
        last = t.get('last_frame', 0)
        return {
            'position': self._torso_position_label(avg_x),
            'row': self._torso_height_label(avg_y),
            'avg_x': avg_x,
            'avg_y': avg_y,
            'appear': f"{first / fps:.1f}s",
            'disappear': f"{last / fps:.1f}s",
            'first_frame': first,
            'last_frame': last,
        }

    def name_track(self, track_id: int, track_index: int, fps: float = 30.0) -> str:
        """Generate a human-readable name for a track."""
        info = self.get_track_info(track_id, fps)
        if not info:
            return f"Person_{track_id}"
        base = f"{info['position']}{info['row']}"
        return f"{base}舞者"


# ═══════════════════════════════════════════════════════════════

def parse_args():
    parser = argparse.ArgumentParser(description='Multi-person dance scoring')
    parser.add_argument('--video', required=True, help='Multi-person dance video')
    parser.add_argument('--reference', required=True, help='Reference dance video (single person)')
    parser.add_argument('--num-people', type=int, default=0, help='Expected number of people (0=auto-detect)')
    parser.add_argument('--min-frames', type=int, default=60, help='Minimum frames for a valid track')
    parser.add_argument('--detail-all', action='store_true', help='Print detailed report for every person')
    return parser.parse_args()


def process_video_multi_person(
    video_path: str,
    estimator: MediaPipeBackend,
    calculator: AngleCalculator,
    min_frames: int = 60,
) -> Tuple[List[DanceSequence], Dict[int, dict]]:
    """Process video and extract a DanceSequence for each tracked person.

    Returns:
        (sequences, track_infos): sorted list of sequences + metadata dict keyed by original track_id
    """
    cap = cv2.VideoCapture(video_path)
    if not cap.isOpened():
        raise RuntimeError(f"Cannot open video: {video_path}")

    total_frames = int(cap.get(cv2.CAP_PROP_FRAME_COUNT))
    fps = cap.get(cv2.CAP_PROP_FPS)
    tracker = PersonTracker(max_distance=0.12)

    # Per-track sequence buffers
    track_sequences: Dict[int, DanceSequence] = {}
    track_frame_counts: Dict[int, int] = {}

    frame_idx = 0
    print(f"Processing: {video_path}")
    print(f"  Total frames: {total_frames}, FPS: {fps:.1f}")

    while True:
        ret, frame = cap.read()
        if not ret:
            break

        poses = estimator.process_frame_multi(frame)

        if poses:
            assignments = tracker.update(poses)
            for tid, pose in assignments.items():
                if tid not in track_sequences:
                    track_sequences[tid] = DanceSequence(f"Person_{tid}")
                    track_frame_counts[tid] = 0

                angles = calculator.calculate_all_angles(pose)
                timestamp = frame_idx / fps if fps > 0 else frame_idx / 30.0
                track_sequences[tid].add_frame(pose, angles, timestamp)
                track_frame_counts[tid] += 1

        frame_idx += 1
        if frame_idx % 60 == 0:
            print(f"  Frame {frame_idx}/{total_frames} | Tracks active: {len(track_sequences)}")

    cap.release()

    # Filter reliable tracks, build human-readable names with dedup
    reliable = []
    track_infos = {}
    name_counter = {}
    for tid, seq in track_sequences.items():
        n = track_frame_counts.get(tid, 0)
        if n >= min_frames:
            info = tracker.get_track_info(tid, fps)
            base_name = tracker.name_track(tid, tid, fps)
            # Deduplicate: if same base name exists, add number
            if base_name not in name_counter:
                name_counter[base_name] = 0
            name_counter[base_name] += 1
            if name_counter[base_name] > 1:
                seq.name = f"{base_name}{name_counter[base_name]}"
            else:
                seq.name = base_name
            seq._track_id = tid
            reliable.append((tid, seq, n, info))
            track_infos[tid] = info

    reliable.sort(key=lambda x: -x[2])
    print(f"\n  Detected {len(track_sequences)} tracks, {len(reliable)} reliable (>= {min_frames} frames)")

    return [seq for _, seq, _, _ in reliable], track_infos


def main():
    args = parse_args()

    print("=" * 60)
    print("  Multi-Person Dance Scoring")
    print("=" * 60)
    print(f"  Video:     {args.video}")
    print(f"  Reference: {args.reference}")
    print("=" * 60)

    # Initialize with multi-person support
    estimator = MediaPipeBackend(model_complexity=1, num_poses=args.num_people or 6)
    if not estimator.initialize():
        print("[ERROR] Failed to initialize pose estimator")
        return 1

    calculator = AngleCalculator(use_3d=True)

    # Process reference (single person)
    print("\n[1/3] Processing reference video...")
    try:
        ref_seq = process_video_to_sequence(args.reference, estimator, calculator)
        if len(ref_seq) < 2:
            print("[ERROR] Reference video too short")
            estimator.release()
            return 1
        print(f"  Reference: {len(ref_seq)} valid frames")
    except Exception as e:
        print(f"[ERROR] Reference processing failed: {e}")
        estimator.release()
        return 1

    # Process multi-person video
    print(f"\n[2/3] Processing multi-person video...")
    try:
        person_sequences, track_infos = process_video_multi_person(
            args.video, estimator, calculator, min_frames=args.min_frames,
        )
    except Exception as e:
        print(f"[ERROR] Multi-person processing failed: {e}")
        estimator.release()
        return 1

    if not person_sequences:
        print("[ERROR] No reliable person tracks found")
        estimator.release()
        return 1

    print(f"\n  Found {len(person_sequences)} dancers:")
    for seq in person_sequences:
        tid = getattr(seq, '_track_id', '?')
        info = track_infos.get(tid, {})
        print(f"    {seq.name}  |  位置: {info.get('position', '?')} {info.get('row', '?')}"
              f"  |  出现: {info.get('appear', '?')} → {info.get('disappear', '?')}"
              f"  |  {len(seq)} 帧")

    # Compare each person against reference
    print(f"\n[3/3] Comparing each dancer against reference...")
    coach = DanceCoach()
    coach.reference = ref_seq

    results = []
    for seq in person_sequences:
        coach.current = seq
        detailed = coach.detailed_compare()
        if 'error' not in detailed:
            tid = getattr(seq, '_track_id', '?')
            info = track_infos.get(tid, {})
            results.append((seq.name, len(seq), detailed, info))
        else:
            print(f"  {seq.name}: {detailed['error']}")

    # Sort by overall score (highest first)
    results.sort(key=lambda x: -x[2]['overall_score'])

    # ── Print ranked summary ──
    print()
    print("╔" + "═" * 70 + "╗")
    print("║" + "            🏆 多人舞蹈评分排名".center(62) + "║")
    print("╠" + "═" * 70 + "╣")
    print(f"║  视频 : {Path(args.video).name:<56s}║")
    print(f"║  参考 : {Path(args.reference).name:<56s}║")
    print("╚" + "═" * 70 + "╝")
    print()

    medals = ['🥇', '🥈', '🥉', '  ']
    print(f"  {'排名':<6s} {'人物（帧内位置）':<28s} {'帧数':<8s} {'分数':<8s} {'评级':<6s} {'干净率':<8s}")
    print(f"  {'─' * 6} {'─' * 28} {'─' * 8} {'─' * 8} {'─' * 6} {'─' * 8}")

    grades = [(95, 'S'), (85, 'A'), (70, 'B'), (55, 'C')]
    for rank, (name, n_frames, detailed, info) in enumerate(results):
        score = detailed['overall_score']
        grade = 'D'
        for th, g in grades:
            if score >= th:
                grade = g
                break

        # Compute clean %
        tl = detailed.get('joint_timeline', {})
        all_devs = []
        for joint_tl in tl.values():
            trim = max(1, len(joint_tl) // 20) if len(joint_tl) >= 20 else 0
            inner = joint_tl[trim:len(joint_tl)-trim] if trim > 0 else joint_tl
            all_devs.extend([d for _, d, _, _ in inner])
        clean_pct = sum(1 for d in all_devs if d < 10) / len(all_devs) * 100 if all_devs else 0

        medal = medals[min(rank, 3)]
        desc = f"{name}（{info.get('position', '')}{info.get('row', '')}）"
        time_range = f"{info.get('appear','?')}→{info.get('disappear','?')}"
        print(f"  {medal} #{rank+1:<3d}  {desc:<28s} {n_frames:<8d} {score:5.1f}/100  {grade:<6s} {clean_pct:4.0f}%  ({time_range})")

    print()

    # ── Detailed report for #1 only (use --detail-all for everyone) ──
    if not args.detail_all:
        print(f"\n  ── 🥇 冠军详细报告 ──\n")
        name, n_frames, detailed, info = results[0]
        header = f"{name}（{info.get('position', '')}{info.get('row', '')}，{info.get('appear','?')}→{info.get('disappear','?')}）"
        print_dance_report(detailed, reference_name=Path(args.reference).stem, practice_name=header)
        print(f"\n  💡 使用 --detail-all 查看全部 {len(results)} 人详细报告")
    else:
        for rank, (name, n_frames, detailed, info) in enumerate(results):
            header = f"{name}（{info.get('position', '')}{info.get('row', '')}，{info.get('appear','?')}→{info.get('disappear','?')}）"
            print_dance_report(detailed, reference_name=Path(args.reference).stem, practice_name=header)

    estimator.release()
    return 0


if __name__ == '__main__':
    sys.exit(main())
