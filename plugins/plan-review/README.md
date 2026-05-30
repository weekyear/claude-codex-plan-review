# plan-review

**Plan mode 종료 전, Codex가 설계를 자동 리뷰하는 Claude Code 플러그인.**

Claude가 plan mode에서 설계를 끝내고 `ExitPlanMode`를 호출하는 순간, plan을 사용자에게 보여주기 **전에** Codex가 시니어 아키텍트 관점으로 검토합니다.

- **APPROVE** → plan mode 정상 종료, 사용자에게 plan 표시
- **ISSUES** → plan mode 유지 + 이슈 목록을 Claude에게 피드백 → Claude가 plan을 수정하고 재시도

통과하거나 가드레일(최대 횟수 등)에 도달할 때까지 이 루프가 반복됩니다.

---

## 동작 원리

| 훅 | 시점 | 동작 |
|---|---|---|
| `PostToolUse (Write/Edit)` | `.claude/plans/*.md` 작성 시 | 세션별 상태 파일 기록 (plan 해시 추적) |
| `PreToolUse (ExitPlanMode)` | plan mode 종료 직전 | Codex `exec --sandbox read-only`로 plan 리뷰 → APPROVE/ISSUES 판정 |
| `SessionStart` / `PreCompact` | 세션 시작·압축 시 | 현재 리뷰 모드를 컨텍스트로 주입 |

plan 파일은 Claude Code 네이티브 plan mode가 `.claude/plans/`에 저장하는 산출물을 그대로 활용하므로, 별도 설정 없이 plan mode를 쓰는 누구에게나 동작합니다.

### 가드레일
- 세션당 최대 리뷰 횟수(기본 5) 도달 시 강제 통과
- 동일 plan 연속 차단(기본 2회) 시 강제 통과 (무한 루프 방지)
- Codex 연속 실패(기본 2회) 시 리뷰를 건너뛰고 종료
- Codex walltime watchdog(기본 270초, macOS `timeout` 부재 대응 pure-bash)
- **codex 미설치 시**: 리뷰를 조용히 건너뛰므로 plan mode가 평소처럼 동작

---

## 전제조건

1. **Codex CLI** — 설치 및 인증 필요.
   - 권장: `codex@openai-codex` 플러그인 설치, 또는 [Codex CLI 직접 설치](https://github.com/openai/codex).
   - `command -v codex`로 확인. 미설치 시 리뷰만 건너뛰고 나머지는 정상.
2. **jq** — 상태/JSON 처리에 사용 (`brew install jq`).
3. **bash** + `shasum`(macOS 기본 제공).

---

## 설치

```
/plugin marketplace add weekyear/claude-codex-plan-review
/plugin install plan-review@codex-plan-review
```

설치 후 기본 모드는 **quick**(리뷰 OFF)입니다. 리뷰를 켜려면:

```
/plan-review:toggle full
```

---

## 명령

| 명령 | 설명 |
|---|---|
| `/plan-review:toggle` | quick ↔ full 토글 |
| `/plan-review:toggle status` | 현재 모드 + 상태 디렉토리 경로 확인 |
| `/plan-review:toggle full` | 리뷰 ON |
| `/plan-review:toggle quick` | 리뷰 OFF (즉시 plan mode 종료) |

---

## 설정 (Option B 손잡이)

모든 값은 선택이며 기본값으로도 잘 동작합니다. 조정하려면 두 가지 방법:

**방법 1 — config.env (플러그인 데이터 디렉토리)**
```bash
# 상태 디렉토리 경로 확인
/plan-review:toggle status     # → "상태 디렉토리: ..." 출력
# 예시 파일을 복사해 편집
cp <플러그인설치경로>/config.env.example <상태디렉토리>/config.env
```

**방법 2 — `~/.claude/settings.json` 의 `env` 블록**
```json
{ "env": { "PLAN_REVIEW_MAX_REVIEWS": "3", "PLAN_REVIEW_EFFORT": "medium" } }
```

| 변수 | 기본 | 의미 |
|---|---|---|
| `PLAN_REVIEW_MAX_REVIEWS` | `5` | 세션당 최대 리뷰 횟수 |
| `PLAN_REVIEW_MAX_SAME_HASH_BLOCKS` | `2` | 동일 plan 연속 차단 한도 |
| `PLAN_REVIEW_MAX_CODEX_FAILURES` | `2` | Codex 연속 실패 시 우회 |
| `PLAN_REVIEW_EFFORT` | `auto` | `auto`/`low`/`medium`/`high` |
| `PLAN_REVIEW_CODEX_TIMEOUT` | `270` | Codex walltime(초) |
| `PLAN_REVIEW_DEFAULT_MODE` | `quick` | 모드 파일 없을 때 기본 |
| `PLAN_REVIEW_STATUS_FILE` | `/tmp/claude-plan-review-status.txt` | statusline 연동(선택) |
| `PLAN_REVIEW_HARNESS_DIR` | (자동) | 상태 디렉토리 강제 지정 |

### 리뷰 포커스 커스터마이즈
`<상태디렉토리>/review-prompt.txt` 파일을 만들면 그 내용이 리뷰 프롬프트의 focus 본문을 대체합니다. 없으면 내장 기본(빌드 실패·아키텍처 가정·API 계약·마이그레이션·보안 5개 항목)을 사용합니다.

### (선택) statusline 실시간 진행 표시
리뷰 진행 상황(`#2/5` 등)을 statusline에 띄우려면, 본인 statusline 스크립트에서 `PLAN_REVIEW_STATUS_FILE`(기본 `/tmp/claude-plan-review-status.txt`)을 읽어 출력하세요. 이 연동이 없어도 훅의 `statusMessage`와 터미널 메시지로 진행 상황은 보입니다.

---

## 트러블슈팅

- **리뷰가 안 돈다**: `/plan-review:toggle status`로 `full`인지 확인. `command -v codex` 확인.
- **로그**: `<상태디렉토리>/.plan-review-debug.log` (`/plan-review:toggle status`로 경로 확인).
- **plan mode가 안 풀린다**: 동일 plan을 수정 없이 재시도하면 `MAX_SAME_HASH_BLOCKS` 후 자동 통과. 또는 `/plan-review:toggle quick`로 끄고 진행.

---

## 라이선스
MIT
