#!/usr/bin/env bash
# PreToolUse 훅 (ExitPlanMode): Plan 설계 완료 후, 사용자에게 보여주기 전에 Codex 리뷰
# plan-tracker.sh가 .claude/plans/*.md 수정 시에만 상태 파일을 생성하므로
# 상태 파일 존재 여부가 Plan 세션의 가장 정확한 판별 기준
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

# 임계값 — lib.sh가 정의한 Option B 설정 손잡이에서 가져온다 (미설정 시 기본값).
MAX_REVIEWS="$PLAN_REVIEW_MAX_REVIEWS"
MAX_SAME_HASH_BLOCKS="$PLAN_REVIEW_MAX_SAME_HASH_BLOCKS"
MAX_CODEX_FAILURES="$PLAN_REVIEW_MAX_CODEX_FAILURES"
# statusline 이 읽어 실시간 진행 상태를 화면에 띄우는 공유 파일 (mtime 기반 stale 감지)
STATUS_FILE="$PLAN_REVIEW_STATUS_FILE"
# LOG_FILE / MODE_FILE / PROMPT_OVERRIDE_FILE / STATE_DIR 는 lib.sh가 정의.

# --- 로깅 (파일) ---
log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] [${SESSION_ID:-unknown}] $*" >> "$LOG_FILE"
}

# --- 터미널 출력 (stderr → Claude Code 터미널에 실시간 표시) ---
console() {
  echo "$*" >&2
}

# 진행 단계를 기록 → statusline-command.sh 가 읽어서 표시
# 훅 실행 중 매 턴 statusline 이 재렌더링될 때마다 이 파일을 참조해 진행 메시지를 표시.
phase() {
  printf '%s' "$1" > "$STATUS_FILE" 2>/dev/null || true
  log "phase: $1"
}
# 공용 종료 hook — cleanup + status 파일 제거
_final_cleanup() {
  rm -f "${TMPOUT:-}" "${CODEX_STDERR:-}" "$STATUS_FILE" 2>/dev/null || true
}
trap '_final_cleanup' EXIT

# 로그 로테이션 (500줄 초과 시 최근 200줄만 보존)
if [ -f "$LOG_FILE" ] && [ "$(wc -l < "$LOG_FILE" 2>/dev/null || echo 0)" -gt 500 ]; then
  tail -200 "$LOG_FILE" > "${LOG_FILE}.tmp" && mv "${LOG_FILE}.tmp" "$LOG_FILE"
fi

INPUT=$(cat)
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // "default"')

log "=== ExitPlanMode 훅 시작 ==="
phase "📋 Plan Review 준비 중..."

# 1. 세션별 상태 파일 확인 (Plan 파일을 작성한 세션만 통과)
STATE_FILE="$STATE_DIR/.plan-review-state-${SESSION_ID}.json"
if [ ! -f "$STATE_FILE" ]; then
  log "상태 파일 없음 → 스킵 (plan 작성 이력 없는 세션)"
  exit 0
fi

# 2. 모드 확인 (quick이면 리뷰 스킵)
MODE=""
[ -f "$MODE_FILE" ] && MODE=$(tr -d '[:space:]' < "$MODE_FILE" 2>/dev/null || true)
[ -z "$MODE" ] && MODE="$PLAN_REVIEW_DEFAULT_MODE"
if [ "$MODE" != "full" ]; then
  log "모드=$MODE → 리뷰 스킵"
  exit 0
fi

# 3. codex CLI 확인
if ! command -v codex &>/dev/null; then
  log "codex CLI 없음 → 스킵"
  exit 0
fi

# 4. 오래된 상태 파일 정리 (24시간 이상)
find "$STATE_DIR" -name ".plan-review-state-*.json" -mtime +1 -delete 2>/dev/null || true

# 5. 상태 읽기
PLAN_FILE=$(jq -r '.plan_file // ""' "$STATE_FILE")
PLAN_HASH=$(jq -r '.plan_hash // ""' "$STATE_FILE")
LAST_REVIEWED_HASH=$(jq -r '.last_reviewed_hash // ""' "$STATE_FILE")
LAST_STATUS=$(jq -r '.last_status // "pending"' "$STATE_FILE")
LAST_REASON=$(jq -r '.last_reason // ""' "$STATE_FILE")
REVIEW_COUNT=$(jq -r '.review_count // 0' "$STATE_FILE")
SAME_HASH_BLOCK_COUNT=$(jq -r '.same_hash_block_count // 0' "$STATE_FILE")
CODEX_FAILURES=$(jq -r '.codex_failures // 0' "$STATE_FILE")

log "상태: plan=$PLAN_FILE, status=$LAST_STATUS, review=#$REVIEW_COUNT, hash_blocks=$SAME_HASH_BLOCK_COUNT, codex_fails=$CODEX_FAILURES"

# 6. plan 파일 존재 확인 (삭제됐으면 상태 파일도 정리)
if [ ! -f "$PLAN_FILE" ]; then
  log "plan 파일 삭제됨 → 상태 파일 정리"
  rm -f "$STATE_FILE"
  exit 0
fi

# 현재 해시 계산
CURRENT_HASH=$(shasum -a 256 "$PLAN_FILE" | cut -d' ' -f1)

# 7. 비교 로직
if [ "$CURRENT_HASH" = "$LAST_REVIEWED_HASH" ]; then
  # 7a. 이미 승인됨 → PlanMode 탈출 허용
  if [ "$LAST_STATUS" = "approved" ]; then
    log "이미 승인된 hash → 허용"
    console "✅ [Plan Review] 이미 승인된 plan — PlanMode 종료"
    exit 0
  fi

  # 7b. 차단 상태 → 동일 hash 연속 차단
  if [ "$LAST_STATUS" = "blocked" ]; then
    SAME_HASH_BLOCK_COUNT=$((SAME_HASH_BLOCK_COUNT + 1))

    if [ "$SAME_HASH_BLOCK_COUNT" -gt "$MAX_SAME_HASH_BLOCKS" ]; then
      # 동일 hash 가 한도 초과로 차단 → 강제 허용
      jq '.last_status = "approved" | .same_hash_block_count = '"$SAME_HASH_BLOCK_COUNT" \
        "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"
      log "동일 hash ${SAME_HASH_BLOCK_COUNT}회 차단 → 강제 허용"
      echo '{"systemMessage":"⚠️ 동일 plan '"$SAME_HASH_BLOCK_COUNT"'회 차단 → 강제 종료 (Review #'"$REVIEW_COUNT"'/'"$MAX_REVIEWS"'). 다음 plan 수정 시 다시 리뷰합니다."}'
      exit 0
    fi

    # 이전 사유로 block → PlanMode 유지, plan 수정 유도
    jq '.same_hash_block_count = '"$SAME_HASH_BLOCK_COUNT" \
      "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"

    REASON=$(echo "$LAST_REASON" | head -c 6000)
    log "동일 hash 재차단 (#${SAME_HASH_BLOCK_COUNT}/${MAX_SAME_HASH_BLOCKS})"
    console "🔄 [Plan Review] plan 미수정 — 이전 차단 사유 재적용 (#${SAME_HASH_BLOCK_COUNT}/${MAX_SAME_HASH_BLOCKS})"
    jq -n \
      --arg reason "$REASON" \
      --arg msg "🔄 Codex Plan Review — plan 미수정 (차단 #${SAME_HASH_BLOCK_COUNT}/${MAX_SAME_HASH_BLOCKS}). plan을 수정한 후 다시 시도하세요." \
      '{decision: "block", reason: $reason, systemMessage: $msg}'
    exit 0
  fi

  # 7c. pending → 아래 Codex 호출로 진행
fi

# 8. Codex 리뷰 필요 (hash 변경 또는 pending)
if [ "$REVIEW_COUNT" -ge "$MAX_REVIEWS" ]; then
  jq '.last_status = "approved"' "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"
  log "최대 리뷰 횟수 도달 ($REVIEW_COUNT/$MAX_REVIEWS) → 허용"
  echo '{"systemMessage":"⚠️ 최대 리뷰 횟수 도달 (#'"$REVIEW_COUNT"'/'"$MAX_REVIEWS"'). PlanMode를 종료합니다."}'
  exit 0
fi

# plan 본문은 prompt 에 inline 하지 않고 Codex 가 직접 read 하도록 경로만 전달.
# inline 시 200줄 초과분 잘림 + prompt cache 무력화 문제가 있어 file-path 위임으로 변경.

# plan 길이 기반 reasoning_effort 자동 분기 (PLAN_REVIEW_EFFORT=auto 일 때만)
#   짧은 plan: medium 으로 충분 → 응답 시간 단축
#   긴 plan: 다단계/교차 의존 가능 → high 유지
#   명시값(low/medium/high)이면 그대로 사용.
if [ "$PLAN_REVIEW_EFFORT" = "auto" ]; then
  PLAN_LINE_COUNT=$(wc -l < "$PLAN_FILE" | tr -d ' ')
  if [ "$PLAN_LINE_COUNT" -lt 50 ]; then
    REASONING_EFFORT="medium"
  else
    REASONING_EFFORT="high"
  fi
else
  REASONING_EFFORT="$PLAN_REVIEW_EFFORT"
fi

# 프로젝트 디렉토리 (git root 감지)
PROJECT_DIR="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"

# 리뷰 focus 본문 — 사용자가 $STATE_DIR/review-prompt.txt 를 두면 그 내용으로 대체.
DEFAULT_FOCUS="Review for HIGH-LEVEL issues only. Do not nitpick naming or style.
Focus on:
1. Missing steps that would cause build failures
2. Wrong assumptions about codebase architecture
3. Unaddressed API contract or breaking changes
4. Data migration safety concerns
5. Critical security or infrastructure risks"
if [ -f "$PROMPT_OVERRIDE_FILE" ]; then
  FOCUS_BODY=$(cat "$PROMPT_OVERRIDE_FILE")
  log "리뷰 프롬프트 오버라이드 사용: $PROMPT_OVERRIDE_FILE"
else
  FOCUS_BODY="$DEFAULT_FOCUS"
fi

# 리뷰 프롬프트 구성
REVIEW_PROMPT="You are a senior architect reviewing an implementation plan BEFORE it is shown to the user.
Reference: CLAUDE.md and .docs/ in the project root if they exist.

Read the full plan from this absolute path before reviewing:

  ${PLAN_FILE}

${FOCUS_BODY}

If the plan is sound, respond exactly: APPROVE
If there are high-level issues, respond: ISSUES
then a numbered list. Keep under 2000 chars."

NEW_REVIEW_COUNT=$((REVIEW_COUNT + 1))
PLAN_BASENAME=$(basename "$PLAN_FILE" .md)
log "Codex 리뷰 호출 (Review #${NEW_REVIEW_COUNT}/${MAX_REVIEWS})..."
console ""
console "┌─ Codex Plan Review #${NEW_REVIEW_COUNT}/${MAX_REVIEWS} ──────────────────────────────"
console "│  plan : ${PLAN_BASENAME}"
console "│  ⏳ Codex 실행 중... (최대 5분 대기)"
console "└─────────────────────────────────────────────────────"

# Codex 호출 (에러 캡처)
TMPOUT=$(mktemp /tmp/plan-review-XXXXXX.txt)
CODEX_STDERR=$(mktemp /tmp/plan-review-err-XXXXXX.txt)

# 훅 timeout(hooks.json)보다 약간 짧게 Codex 자체 timeout 부여 → SIGTERM 이전에 Codex 가 먼저 종료되도록 유도
CODEX_TIMEOUT_SEC="$PLAN_REVIEW_CODEX_TIMEOUT"

_on_timeout() {
  CODEX_FAILURES=$((CODEX_FAILURES + 1))
  jq '.codex_failures = '"$CODEX_FAILURES" \
    "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE" 2>/dev/null || true
  log "hook SIGTERM 수신 → 타임아웃으로 종료 (연속 #${CODEX_FAILURES}/${MAX_CODEX_FAILURES})"
  console "⏰ [Plan Review] hook 타임아웃 (SIGTERM) — 다시 ExitPlanMode를 시도하세요 (실패 #${CODEX_FAILURES}/${MAX_CODEX_FAILURES})"
  jq -n \
    --arg msg "⏰ Codex Plan Review 타임아웃 (SIGTERM, #${CODEX_FAILURES}/${MAX_CODEX_FAILURES}). hooks.json hook timeout 또는 네트워크 지연 가능성." \
    '{systemMessage: $msg}' 2>/dev/null || true
  exit 0
}
trap '_on_timeout' TERM

phase "📋 Plan 설계 리뷰 중 (Codex) #${NEW_REVIEW_COUNT}/${MAX_REVIEWS}..."

CODEX_EXIT=0
CODEX_TIMED_OUT=0
CODEX_START=$(date +%s)
# plan 리뷰는 짧고 구조적인 작업. effort 는 plan 길이에 따라 자동 분기 (위 REASONING_EFFORT).
# 사용자 config가 xhigh여도 리뷰 훅은 medium/high 로 격리.
# --skip-git-repo-check: codex 가 cwd 의 git repo 유효성을 검증하느라 수 초 지연 → 우회.
# macOS 기본 환경에는 coreutils `timeout` 가 없으므로 pure bash 로 walltime 감시:
#   - Codex 를 백그라운드로 실행하고, watchdog 프로세스가 ${CODEX_TIMEOUT_SEC}s 뒤에 SIGTERM 송신.
#   - 훅 SIGTERM 보다 먼저 우리가 Codex 를 끊어야 실패 원인(타임아웃 vs 실패)을 구분 가능.
codex exec \
  --sandbox read-only \
  --skip-git-repo-check \
  -c model_reasoning_effort="$REASONING_EFFORT" \
  -C "$PROJECT_DIR" \
  -o "$TMPOUT" \
  "$REVIEW_PROMPT" 2>"$CODEX_STDERR" &
CODEX_PID=$!

(
  sleep "$CODEX_TIMEOUT_SEC"
  if kill -0 "$CODEX_PID" 2>/dev/null; then
    # TIMEOUT 마커 파일 생성 → 부모가 원인 구분에 사용
    : > "${TMPOUT}.timeout"
    kill -TERM "$CODEX_PID" 2>/dev/null || true
    sleep 10
    kill -KILL "$CODEX_PID" 2>/dev/null || true
  fi
) &
WATCHDOG_PID=$!

wait "$CODEX_PID" 2>/dev/null || CODEX_EXIT=$?
# watchdog 정리 (Codex 가 먼저 끝났으면 watchdog 도 죽여 sleep 누수 방지)
kill "$WATCHDOG_PID" 2>/dev/null || true
wait "$WATCHDOG_PID" 2>/dev/null || true

if [ -f "${TMPOUT}.timeout" ]; then
  CODEX_TIMED_OUT=1
  rm -f "${TMPOUT}.timeout"
fi
CODEX_END=$(date +%s)
CODEX_DURATION=$((CODEX_END - CODEX_START))

# Codex 실행 실패 처리
if [ "$CODEX_EXIT" -ne 0 ] || [ ! -s "$TMPOUT" ]; then
  CODEX_ERR=$(cat "$CODEX_STDERR" 2>/dev/null | head -c 800)
  CODEX_FAILURES=$((CODEX_FAILURES + 1))

  # 실패 원인 분류 (watchdog timeout 우선)
  if [ "$CODEX_TIMED_OUT" -eq 1 ]; then
    FAIL_KIND="codex-walltime-${CODEX_TIMEOUT_SEC}s"
    FAIL_HINT="Codex walltime 초과 (watchdog 가 SIGTERM/SIGKILL 송신). reasoning_effort 완화 또는 plan 본문 축약 필요."
  else
    case "$CODEX_EXIT" in
      0)   FAIL_KIND="empty-output";         FAIL_HINT="Codex 가 정상 종료했지만 출력이 비어있음 (stdout 파일 0 byte). 프롬프트/sandbox/인증 문제 가능. stderr 확인." ;;
      126) FAIL_KIND="codex-not-executable"; FAIL_HINT="codex 바이너리 실행 권한 없음." ;;
      127) FAIL_KIND="codex-not-found";      FAIL_HINT="codex CLI 미설치 / PATH 문제." ;;
      130) FAIL_KIND="codex-sigint";         FAIL_HINT="Codex 프로세스 SIGINT (사용자 Ctrl-C 또는 상위 취소)." ;;
      137) FAIL_KIND="codex-sigkill";        FAIL_HINT="Codex 프로세스 SIGKILL (watchdog kill-after 또는 OOM)." ;;
      143) FAIL_KIND="codex-sigterm";        FAIL_HINT="Codex 프로세스 SIGTERM — 상위 훅 timeout 수신 가능성." ;;
      *)   FAIL_KIND="codex-exit-${CODEX_EXIT}"; FAIL_HINT="Codex 비정상 종료 — 인증/네트워크/프롬프트 검증 필요. stderr 확인." ;;
    esac
  fi

  jq '.codex_failures = '"$CODEX_FAILURES" \
    "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"

  log "codex 실패 [$FAIL_KIND] exit=$CODEX_EXIT duration=${CODEX_DURATION}s (연속 #${CODEX_FAILURES}/${MAX_CODEX_FAILURES})"
  log "  hint: $FAIL_HINT"
  log "  stderr: $CODEX_ERR"
  console "⚠️ [Plan Review] Codex 실패 [${FAIL_KIND}] exit=${CODEX_EXIT} duration=${CODEX_DURATION}s (#${CODEX_FAILURES}/${MAX_CODEX_FAILURES})"
  console "   사유: ${FAIL_HINT}"
  if [ -n "$CODEX_ERR" ]; then
    console "   stderr: ${CODEX_ERR}"
  fi

  if [ "$CODEX_FAILURES" -ge "$MAX_CODEX_FAILURES" ]; then
    log "codex 연속 ${CODEX_FAILURES}회 실패 → 강제 허용"
    console "⚠️ [Plan Review] 연속 ${CODEX_FAILURES}회 실패 → 리뷰 건너뛰고 PlanMode 종료"
    jq -n \
      --arg msg "⚠️ Codex 연속 ${CODEX_FAILURES}회 실행 실패 [${FAIL_KIND}]. 리뷰를 건너뛰고 PlanMode를 종료합니다.\n힌트: ${FAIL_HINT}\n로그: ${LOG_FILE}" \
      '{systemMessage: $msg}'
    exit 0
  fi

  jq -n \
    --arg kind "$FAIL_KIND" \
    --arg hint "$FAIL_HINT" \
    --arg err "$CODEX_ERR" \
    --arg dur "$CODEX_DURATION" \
    --arg msg "⚠️ Codex 실행 실패 [${FAIL_KIND}] duration=${CODEX_DURATION}s (#${CODEX_FAILURES}/${MAX_CODEX_FAILURES}).\n힌트: ${FAIL_HINT}\n로그: ${LOG_FILE}" \
    '{decision: "block", reason: ("Codex 실행 실패 [" + $kind + "] exit='"$CODEX_EXIT"' duration=" + $dur + "s\n힌트: " + $hint + "\nstderr: " + $err + "\n\n다시 ExitPlanMode를 시도하세요. 연속 '"$MAX_CODEX_FAILURES"'회 실패 시 자동으로 건너뜁니다."), systemMessage: $msg}'
  exit 0
fi

log "Codex 정상 응답 (duration=${CODEX_DURATION}s)"

CODEX_OUTPUT=$(cat "$TMPOUT")
log "Codex 응답 수신 (${#CODEX_OUTPUT}자)"
console "│  응답 수신 (${#CODEX_OUTPUT}자)"

# 결과 파싱 (앞 5줄 내 APPROVE 검색)
if echo "$CODEX_OUTPUT" | head -5 | grep -qi "APPROVE"; then
  # 승인 → PlanMode 탈출 허용
  jq --arg rh "$CURRENT_HASH" \
    '.last_status = "approved" | .last_reviewed_hash = $rh | .same_hash_block_count = 0 | .codex_failures = 0 | .review_count = '"$NEW_REVIEW_COUNT" \
    "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"
  log "Codex 승인 (Review #${NEW_REVIEW_COUNT}/${MAX_REVIEWS})"
  console "✅ [Plan Review] 승인 — PlanMode 종료"
  jq -n \
    --arg msg "✅ Codex Plan Review #${NEW_REVIEW_COUNT}/${MAX_REVIEWS} — 승인. PlanMode를 종료합니다." \
    '{systemMessage: $msg}'
  exit 0
else
  # 이슈 발견 → block → PlanMode 유지, plan 수정 유도
  FEEDBACK=$(echo "$CODEX_OUTPUT" | head -c 6000)
  ISSUE_COUNT=$(echo "$CODEX_OUTPUT" | grep -cE '^\s*[0-9]+\.' || echo "?")

  jq --arg rh "$CURRENT_HASH" \
     --arg reason "$FEEDBACK" \
    '.last_status = "blocked" | .last_reviewed_hash = $rh | .same_hash_block_count = 1 | .codex_failures = 0 | .last_reason = $reason | .review_count = '"$NEW_REVIEW_COUNT" \
    "$STATE_FILE" > "${STATE_FILE}.tmp" && mv "${STATE_FILE}.tmp" "$STATE_FILE"

  log "Codex 이슈 발견 (Review #${NEW_REVIEW_COUNT}/${MAX_REVIEWS}, ~${ISSUE_COUNT}개)"
  console "❌ [Plan Review] 이슈 ${ISSUE_COUNT}개 발견 — plan 수정 후 재시도"
  console ""
  echo "$CODEX_OUTPUT" | head -50 >&2

  jq -n \
    --arg reason "Codex Plan Review #${NEW_REVIEW_COUNT}/${MAX_REVIEWS}:\n${FEEDBACK}\n\nplan을 수정한 후 다시 ExitPlanMode를 호출하세요." \
    --arg msg "🔄 Codex Plan Review #${NEW_REVIEW_COUNT}/${MAX_REVIEWS} — ${ISSUE_COUNT}개 이슈 발견. plan을 수정해주세요." \
    '{decision: "block", reason: $reason, systemMessage: $msg}'
  exit 0
fi
