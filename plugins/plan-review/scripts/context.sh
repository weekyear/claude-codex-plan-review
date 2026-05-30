#!/usr/bin/env bash
# SessionStart / PreCompact 훅: 현재 Plan Review 모드를 컨텍스트로 주입한다.
# 사용법: context.sh <EventName>   (예: SessionStart, PreCompact)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

EVENT="${1:-SessionStart}"

MODE=""
[ -f "$MODE_FILE" ] && MODE=$(tr -d '[:space:]' < "$MODE_FILE" 2>/dev/null || true)
[ -z "$MODE" ] && MODE="$PLAN_REVIEW_DEFAULT_MODE"

CTX="Plan Review: ${MODE} (전환: /plan-review:toggle). full 모드면 plan 완성 시 Codex가 자동 리뷰합니다."

# jq로 안전하게 JSON 생성 (수동 이스케이프 회피)
jq -n --arg ev "$EVENT" --arg ctx "$CTX" \
  '{hookSpecificOutput: {hookEventName: $ev, additionalContext: $ctx}}'
