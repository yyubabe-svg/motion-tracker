"""Rule-based suggestion engine for dance optimization feedback."""

from typing import Dict, List


JOINT_DISPLAY_NAMES = {
    "left_elbow": "左肘关节",
    "right_elbow": "右肘关节",
    "left_shoulder": "左肩关节",
    "right_shoulder": "右肩关节",
    "left_knee": "左膝关节",
    "right_knee": "右膝关节",
    "left_hip": "左髋关节",
    "right_hip": "右髋关节",
}


JOINT_HINTS = {
    "left_elbow": "注意左臂的弯曲幅度和节奏，可多做慢速分解练习。",
    "right_elbow": "注意右臂的伸展与收回，保持与肩部动作协调。",
    "left_shoulder": "上身略微放松，保证左肩开合自然，避免夹紧耸肩。",
    "right_shoulder": "保持肩膀放松下沉，配合身体转向做出更大的空间感。",
    "left_knee": "左腿弯曲和伸直要干净利落，重心转换时保持稳定。",
    "right_knee": "注意膝盖弯曲角度与音乐重拍同步，避免忽快忽慢。",
    "left_hip": "加强髋部带动躯干的感觉，让左侧胯的律动更明显。",
    "right_hip": "右侧胯的前后/左右摆动可以再夸张一点，增强舞蹈风格。",
}


def build_suggestions(joint_scores: Dict[str, Dict[str, float]]) -> List[Dict[str, str]]:
    """Generate textual suggestions from per-joint scores.

    The rules are intentionally simple for MVP:
    - score >= 85: 基本不建议
    - 70 <= score < 85: 轻微建议
    - score < 70: 重点建议
    """
    suggestions: List[Dict[str, str]] = []

    for joint, scores in joint_scores.items():
        score = scores.get("score", 0.0)
        display_name = JOINT_DISPLAY_NAMES.get(joint, joint)
        base_hint = JOINT_HINTS.get(joint, "该关节的动作可以更贴近示范，多对照视频反复练习。")

        if score >= 85:
            # Very good, skip or only add minimal note
            continue

        if score >= 70:
            severity = "mild"
            title = f"{display_name} 基本到位，可以进一步细化"
            detail = f"该关节得分约为 {score:.1f} 分，整体动作已经比较接近示范。{base_hint}"
        else:
            severity = "critical"
            title = f"{display_name} 与示范差异较大，建议重点练习"
            detail = (
                f"该关节得分约为 {score:.1f} 分，说明与参考动作存在明显差异。"
                f"{base_hint}"
            )

        suggestions.append(
            {
                "joint": joint,
                "joint_display_name": display_name,
                "severity": severity,
                "title": title,
                "detail": detail,
            }
        )

    # Sort: critical first, then mild, by score ascending
    severity_order = {"critical": 0, "mild": 1}
    suggestions.sort(
        key=lambda s: (
            severity_order.get(s["severity"], 99),
            s["joint_display_name"],
        )
    )
    return suggestions

