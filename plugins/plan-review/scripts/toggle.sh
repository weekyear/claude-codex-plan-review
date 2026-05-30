#!/usr/bin/env bash
# /plan-review:toggle 의 실행 본체 — Plan Review 모드(quick ↔ full)를 전환한다.
# 사용법: toggle.sh [status|quick|full]
#   (인수 없음) → 현재값의 반대로 토글
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

ARG="${1:-}"

# 현재 모드 읽기 (파일 없으면 기본 모드)
CURRENT=""
[ -f "$MODE_FILE" ] && CURRENT=$(tr -d '[:space:]' < "$MODE_FILE" 2>/dev/null || true)
[ -z "$CURRENT" ] && CURRENT="$PLAN_REVIEW_DEFAULT_MODE"

report() {
  if [ "$1" = "full" ]; then
    echo "🔍 Plan Review: **full**"
    echo "plan 완성 시 Codex가 자동 리뷰합니다 (최대 ${PLAN_REVIEW_MAX_REVIEWS}회). 끄려면 \`/plan-review:toggle\`"
  else
    echo "⚡ Plan Review: **quick**"
    echo "plan 리뷰 없이 바로 진행합니다. 켜려면 \`/plan-review:toggle\`"
  fi
}

case "$ARG" in
  status)
    echo "현재 Plan Review 모드: **${CURRENT}**"
    echo "상태 디렉토리: ${STATE_DIR}"
    exit 0
    ;;
  quick|full)
    NEW="$ARG"
    ;;
  "")
    # 토글
    if [ "$CURRENT" = "full" ]; then NEW="quick"; else NEW="full"; fi
    ;;
  *)
    echo "❌ 알 수 없는 인수: '$ARG' (사용: status | quick | full | (없음=토글))" >&2
    exit 1
    ;;
esac

printf '%s' "$NEW" > "$MODE_FILE"
report "$NEW"
