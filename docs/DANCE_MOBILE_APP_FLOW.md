## Mobile Dance Coaching App - MVP Flow & API Usage

This document describes how a mobile client (iOS/Android) should
interact with the new FastAPI-based dance coaching backend.

### 1. Typical User Flow (MVP)

1. **Instructor / power user uploads reference dance**
   - Mobile App → `POST /dance/reference/upload`
   - Params:
     - `name` (form field): a short identifier, e.g. `hiphop_intro`
     - `video` (file): short reference dance clip (3–10 seconds)
   - Response:
     - `{ "name": "hiphop_intro", "num_frames": 85 }`

2. **Learner selects a dance routine**
   - Mobile App → `GET /dance/reference/list`
   - The app shows a list of available references with `name` and approximate length.
   - The app can map `name` to human friendly titles/thumbnails in its own database.

3. **Learner records/chooses a practice video**
   - The app provides a record screen:
     - Recommended duration: 3–10 seconds.
     - Ensure full body is inside the frame.
   - Alternatively choose a clip from local gallery and trim to the key part.

4. **Mobile App uploads practice video for analysis**
   - Mobile App → `POST /dance/analyze-video`
   - Params:
     - `reference_name` (form field): selected reference identifier, e.g. `hiphop_intro`.
     - `video` (file): practice video clip.
   - Response (JSON):
     - `overall_score`: float 0–100.
     - `joint_scores`: array of per-joint scores.
     - `suggestions`: array of textual suggestions.

5. **Display results**
   - Show:
     - Overall score as a big number (with color: red/orange/green).
     - A simple chart for `joint_scores` (bar chart or radar chart).
     - A list of suggestions (sorted: most critical first).

### 2. Minimal Screen Design (MVP)

- **Home / Routine Selection**
  - Fetch `/dance/reference/list` on open.
  - Render each `ReferenceInfo` as a card:
    - Title (mapped from `name`).
    - Approximate duration (derived from `num_frames / 30`).

- **Record / Upload Screen**
  - Let user:
    - Record new video via camera.
    - Or pick from gallery and trim.
  - After confirmation:
    - Call `POST /dance/analyze-video` with `reference_name` and `video`.
    - Show a spinner or progress bar while waiting for response.

- **Result Screen**
  - Main elements:
    - **OverallScoreView**: shows overall score and level (e.g. “优秀 / 良好 / 继续努力”).
    - **JointScoreChart**: visualize the 8 joint scores.
    - **SuggestionList**: cards with `title` + `detail` from the API.

### 3. Wire Protocol Summary

- **Upload reference**

  - Method: `POST /dance/reference/upload`
  - Content-Type: `multipart/form-data`
  - Fields:
    - `name`: `string`
    - `video`: file

- **List references**

  - Method: `GET /dance/reference/list`
  - Response:
    - `{ "items": [ { "name": string, "num_frames": int }, ... ] }`

- **Analyze practice video**

  - Method: `POST /dance/analyze-video`
  - Content-Type: `multipart/form-data`
  - Fields:
    - `reference_name`: `string`
    - `video`: file
  - Response:
    - `overall_score: float`
    - `joint_scores: JointScore[]`
    - `suggestions: Suggestion[]`

