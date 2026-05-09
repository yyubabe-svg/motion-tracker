"""Utilities for handling uploaded dance videos and extracting frames."""

from pathlib import Path
from typing import Iterator

import cv2
from fastapi import UploadFile


def save_upload_to_disk(upload_file: UploadFile, target_dir: Path) -> Path:
    """Save an uploaded video file to the target directory."""
    target_dir.mkdir(parents=True, exist_ok=True)
    # Keep original filename extension for better codec detection
    safe_name = Path(upload_file.filename or "upload.mp4").name
    dst_path = target_dir / safe_name

    with dst_path.open("wb") as f:
        # Iterating in chunks to support large files
        for chunk in iter(lambda: upload_file.file.read(1024 * 1024), b""):
            f.write(chunk)

    # Reset file pointer for potential reuse by FastAPI
    upload_file.file.seek(0)
    return dst_path


def iter_video_frames(path: Path) -> Iterator:
    """Yield frames from a video file as BGR numpy arrays.

    The caller is responsible for limiting total frames processed
    (e.g. for max duration) by breaking out of the iterator.
    """
    cap = cv2.VideoCapture(str(path))
    try:
        if not cap.isOpened():
            raise RuntimeError(f"Failed to open video file: {path}")

        while True:
            ret, frame = cap.read()
            if not ret:
                break
            yield frame
    finally:
        cap.release()

