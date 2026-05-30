---
description: "Plan Review 모드 전환 (quick ↔ full)"
argument-hint: "[status|quick|full]"
allowed-tools: ["Bash(${CLAUDE_PLUGIN_ROOT}/scripts/toggle.sh:*)"]
---

# Plan Review 모드 전환

아래 스크립트를 실행해 모드를 전환하고, 그 출력을 사용자에게 **그대로** 보고하세요.

```!
"${CLAUDE_PLUGIN_ROOT}/scripts/toggle.sh" $ARGUMENTS
```

- 인수 없음: 현재값의 반대로 토글 (quick ↔ full)
- `status`: 현재 모드 확인
- `quick` / `full`: 해당 모드로 설정

`full` 모드일 때만 plan mode 종료 시 Codex 리뷰가 동작합니다.
