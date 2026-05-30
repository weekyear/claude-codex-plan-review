#!/usr/bin/env bash
# plan-review 공유 라이브러리 — 모든 스크립트가 맨 앞에서 source.
# 책임: (1) 쓰기 가능한 상태 디렉토리(STATE_DIR) 해석, (2) 선택적 config.env 로드,
#       (3) Option B 설정 손잡이의 기본값 정의.
#
# 코드(스크립트)는 ${CLAUDE_PLUGIN_ROOT} 아래 읽기전용 캐시에 설치되므로,
# 상태/모드/로그 파일은 반드시 별도의 쓰기 가능 디렉토리에 둔다.

# --- 1. 상태 디렉토리 해석 ---
# 우선순위: 사용자 명시 override > 플러그인 데이터 디렉토리 > 안전한 fallback
#   PLAN_REVIEW_HARNESS_DIR : 사용자가 직접 지정
#   CLAUDE_PLUGIN_DATA      : Claude Code가 주입 (~/.claude/plugins/data/<plugin-id>/, 업데이트 보존)
#   $HOME/.claude/plan-review-harness : 위 둘 다 없을 때
STATE_DIR="${PLAN_REVIEW_HARNESS_DIR:-${CLAUDE_PLUGIN_DATA:-$HOME/.claude/plan-review-harness}}"
mkdir -p "$STATE_DIR" 2>/dev/null || true

# --- 2. 선택적 사용자 설정 파일 로드 ---
# $STATE_DIR/config.env 가 있으면 source (아래 기본값보다 먼저 읽혀 우선 적용됨).
# config.env 예시는 플러그인의 config.env.example 참고.
if [ -f "$STATE_DIR/config.env" ]; then
  # shellcheck disable=SC1091
  . "$STATE_DIR/config.env"
fi

# --- 3. Option B 설정 손잡이 (미설정 시 현재 동작과 동일한 기본값) ---
: "${PLAN_REVIEW_MAX_REVIEWS:=5}"            # 세션당 최대 리뷰 횟수
: "${PLAN_REVIEW_MAX_SAME_HASH_BLOCKS:=2}"   # 동일 plan 연속 차단 한도
: "${PLAN_REVIEW_MAX_CODEX_FAILURES:=2}"     # Codex 연속 실패 시 우회
: "${PLAN_REVIEW_EFFORT:=auto}"              # auto(길이 분기) | low | medium | high
: "${PLAN_REVIEW_CODEX_TIMEOUT:=270}"        # Codex walltime(초); 훅 timeout(300)보다 짧게
: "${PLAN_REVIEW_DEFAULT_MODE:=quick}"       # 모드 파일 없을 때 기본 모드
: "${PLAN_REVIEW_STATUS_FILE:=/tmp/claude-plan-review-status.txt}"  # statusline 연동(선택)

# --- 파생 경로 ---
MODE_FILE="$STATE_DIR/.plan-review-mode"
LOG_FILE="$STATE_DIR/.plan-review-debug.log"
PROMPT_OVERRIDE_FILE="$STATE_DIR/review-prompt.txt"
