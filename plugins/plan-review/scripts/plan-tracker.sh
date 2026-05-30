#!/usr/bin/env bash
# PostToolUse 훅: plan 파일 write 감지 → 세션별 상태 기록
# 상태 파일은 STATE_DIR(쓰기 가능 디렉토리)에 저장한다 (플러그인 캐시가 아님).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

# 3일 이상 된 상태 파일 정리 (plan-tracker가 Write마다 실행되므로 여기서도 정리)
find "$STATE_DIR" -name ".plan-review-state-*.json" -mtime +3 -delete 2>/dev/null || true

INPUT=$(cat)

# stdin JSON에서 필드 추출
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // "default"')
FILE_PATH=$(echo "$INPUT" | jq -r '.tool_input.file_path // .tool_input.path // ""')

# plan 파일이 아니면 무시
case "$FILE_PATH" in
  */.claude/plans/*.md) ;;
  *) exit 0 ;;
esac

# plan 파일 존재 확인
[ -f "$FILE_PATH" ] || exit 0

# SHA-256 해시 계산 (macOS)
CURRENT_HASH=$(shasum -a 256 "$FILE_PATH" | cut -d' ' -f1)

STATE_FILE="$STATE_DIR/.plan-review-state-${SESSION_ID}.json"

# 기존 상태 읽기
if [ -f "$STATE_FILE" ]; then
  OLD_HASH=$(jq -r '.plan_hash // ""' "$STATE_FILE")

  if [ "$CURRENT_HASH" = "$OLD_HASH" ]; then
    # hash 동일 → 상태 유지 (Write 호출됐지만 내용 변경 없음)
    exit 0
  fi

  # hash 변경 → last_status를 pending으로 리셋, same_hash_block_count 리셋
  jq --arg pf "$FILE_PATH" \
     --arg ph "$CURRENT_HASH" \
     --arg sid "$SESSION_ID" \
     '.plan_file = $pf | .plan_hash = $ph | .session_id = $sid | .last_status = "pending" | .same_hash_block_count = 0' \
     "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"
else
  # 새 상태 파일 생성
  jq -n \
    --arg sid "$SESSION_ID" \
    --arg pf "$FILE_PATH" \
    --arg ph "$CURRENT_HASH" \
    '{
      session_id: $sid,
      plan_file: $pf,
      plan_hash: $ph,
      last_reviewed_hash: "",
      last_status: "pending",
      last_reason: "",
      review_count: 0,
      same_hash_block_count: 0,
      codex_failures: 0
    }' > "$STATE_FILE"
fi

exit 0
