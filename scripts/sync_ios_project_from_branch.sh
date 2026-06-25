#!/usr/bin/env bash
set -euo pipefail

BRANCH="${BRANCH:-cursor/growth-paywall-coach-copy-01c3}"
REPO_ARCHIVE_URL="https://github.com/yyubabe-svg/motion-tracker/archive/refs/heads/${BRANCH}.zip"
PROJECT_RELATIVE_PATH="MotionTracker-iOS/MotionTrackerDance"

if [[ ! -d ".git" ]]; then
  echo "Run this script from the repository root, for example:"
  echo "cd /Users/yuma/Documents/pythonprac/motion-tracker-yyubabe"
  exit 1
fi

if [[ ! -d "MotionTracker-iOS" ]]; then
  echo "MotionTracker-iOS directory was not found. Are you in the repository root?"
  exit 1
fi

timestamp="$(date +%Y%m%d-%H%M%S)"
backup_path="${PROJECT_RELATIVE_PATH}.backup-${timestamp}"
tmp_dir="$(mktemp -d)"
zip_path="${tmp_dir}/branch.zip"

cleanup() {
  rm -rf "${tmp_dir}"
}
trap cleanup EXIT

echo "Backing up current iOS project to: ${backup_path}"
cp -R "${PROJECT_RELATIVE_PATH}" "${backup_path}"

echo "Downloading ${BRANCH} archive..."
curl -L -o "${zip_path}" "${REPO_ARCHIVE_URL}"

echo "Extracting archive..."
unzip -q "${zip_path}" -d "${tmp_dir}"

archive_root="$(find "${tmp_dir}" -maxdepth 1 -type d -name 'motion-tracker-*' | head -n 1)"
if [[ -z "${archive_root}" || ! -d "${archive_root}/${PROJECT_RELATIVE_PATH}" ]]; then
  echo "Downloaded archive did not contain ${PROJECT_RELATIVE_PATH}"
  exit 1
fi

echo "Replacing local iOS project from ${BRANCH}..."
rm -rf "${PROJECT_RELATIVE_PATH}"
mkdir -p "$(dirname "${PROJECT_RELATIVE_PATH}")"
cp -R "${archive_root}/${PROJECT_RELATIVE_PATH}" "${PROJECT_RELATIVE_PATH}"

echo "Clearing Xcode DerivedData for MotionTrackerDance..."
rm -rf "${HOME}/Library/Developer/Xcode/DerivedData/MotionTrackerDance-"*

echo ""
echo "Done."
echo "Backup kept at: ${backup_path}"
echo "Open the project with:"
echo "open ${PROJECT_RELATIVE_PATH}/MotionTrackerDance.xcodeproj"
echo ""
echo "Then run Product -> Clean Build Folder in Xcode before testing on device."
