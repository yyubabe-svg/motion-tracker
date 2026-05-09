"""FastAPI application exposing dance analysis endpoints.

Endpoints:
    POST /dance/reference/upload  - 上传参考舞蹈视频并生成参考序列
    POST /dance/analyze-video     - 上传练习视频并与指定参考序列对比
"""

import shutil
from pathlib import Path
from typing import List, Optional

from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel

from .video_ingest import iter_video_frames, save_upload_to_disk
from .motion_analysis import frames_to_dance_sequence, ensure_reference_storage
from .dance_compare import (
    DanceComparisonResult,
    compare_sequences,
    load_reference_sequence,
    save_reference_sequence,
)
from .suggestion_engine import build_suggestions


PROJECT_ROOT = Path(__file__).resolve().parents[2]
DATA_DIR = PROJECT_ROOT / "backend_data"
REFERENCES_DIR = ensure_reference_storage(DATA_DIR)
UPLOADS_DIR = DATA_DIR / "uploads"


class JointScore(BaseModel):
    joint: str
    score: float
    distance: float


class Suggestion(BaseModel):
    joint: str
    joint_display_name: str
    severity: str
    title: str
    detail: str


class DanceAnalysisResponse(BaseModel):
    overall_score: float
    joint_scores: List[JointScore]
    suggestions: List[Suggestion]


class ReferenceInfo(BaseModel):
    name: str
    num_frames: int


class ReferenceListResponse(BaseModel):
    items: List[ReferenceInfo]


app = FastAPI(title="Motion Tracker Dance Coach API", version="0.1.0")

# Basic CORS config for development / mobile apps
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


def _clear_directory(path: Path) -> None:
    """Remove all files and subdirectories inside a directory (if it exists)."""
    if not path.exists():
        return
    for item in path.iterdir():
        if item.is_file() or item.is_symlink():
            item.unlink(missing_ok=True)
        elif item.is_dir():
            shutil.rmtree(item, ignore_errors=True)


@app.post("/dance/reference/upload", response_model=ReferenceInfo)
async def upload_reference_video(
    name: str = Form(..., description="Reference dance name (identifier)"),
    video: UploadFile = File(..., description="Reference dance video file"),
):
    """Upload a reference dance video and create a reference sequence."""
    if not name:
        raise HTTPException(status_code=400, detail="Reference name must not be empty")

    video_path = save_upload_to_disk(video, UPLOADS_DIR / "reference")

    sequence, _ = frames_to_dance_sequence(iter_video_frames(video_path))
    # 放宽参考序列的最少有效帧数，从 10 改为 3，方便在真实环境下先跑通 demo
    if len(sequence) < 3:
        raise HTTPException(
            status_code=400,
            detail="Reference sequence too short after processing (need at least 3 valid frames)",
        )

    save_reference_sequence(REFERENCES_DIR, name, sequence)

    return ReferenceInfo(name=name, num_frames=len(sequence))


@app.get("/dance/reference/list", response_model=ReferenceListResponse)
async def list_references():
    """List available reference dance sequences."""
    items: List[ReferenceInfo] = []
    if not REFERENCES_DIR.exists():
        return ReferenceListResponse(items=[])

    for path in sorted(REFERENCES_DIR.glob("*.pkl")):
        try:
            seq = load_reference_sequence(REFERENCES_DIR, path.stem)
            items.append(ReferenceInfo(name=path.stem, num_frames=len(seq)))
        except Exception:
            # Skip corrupted/invalid files
            continue

    return ReferenceListResponse(items=items)


@app.post("/dance/analyze-video", response_model=DanceAnalysisResponse)
async def analyze_dance_video(
    reference_name: str = Form(..., description="Previously uploaded reference name"),
    video: UploadFile = File(..., description="Practice dance video to analyze"),
):
    """Analyze a practice dance video against a stored reference sequence."""
    if not reference_name:
        raise HTTPException(
            status_code=400,
            detail="reference_name is required and must match an uploaded reference",
        )

    try:
        reference_seq = load_reference_sequence(REFERENCES_DIR, reference_name)
    except FileNotFoundError:
        raise HTTPException(
            status_code=404,
            detail=f"Reference '{reference_name}' not found. Upload it first.",
        )

    # Save and process practice video
    video_path = save_upload_to_disk(video, UPLOADS_DIR / "practice")
    practice_seq, _ = frames_to_dance_sequence(iter_video_frames(video_path))

    # 放宽练习序列的最少有效帧数，从 10 改为 3
    if len(practice_seq) < 3:
        raise HTTPException(
            status_code=400,
            detail="Practice sequence too short after processing (need at least 3 valid frames)",
        )

    try:
        comparison: DanceComparisonResult = compare_sequences(reference_seq, practice_seq)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))

    suggestions_raw = build_suggestions(comparison.joint_scores)

    joint_scores_models = [
        JointScore(joint=joint, score=vals["score"], distance=vals["distance"])
        for joint, vals in comparison.joint_scores.items()
    ]
    suggestion_models = [Suggestion(**s) for s in suggestions_raw]

    return DanceAnalysisResponse(
        overall_score=comparison.overall_score,
        joint_scores=joint_scores_models,
        suggestions=suggestion_models,
    )


@app.get("/health")
async def health() -> dict:
    """Simple health check endpoint."""
    return {"status": "ok"}


@app.post("/dance/reset")
async def reset_dance_data() -> dict:
    """Clear all stored references and uploaded videos on the server."""
    _clear_directory(REFERENCES_DIR)
    _clear_directory(UPLOADS_DIR)

    # Recreate base directories so subsequent uploads succeed
    ensure_reference_storage(DATA_DIR)
    UPLOADS_DIR.mkdir(parents=True, exist_ok=True)

    return {"status": "ok", "message": "All uploaded videos and references have been cleared."}