# claude-codex-plan-review

Claude Code 마켓플레이스 repo — **Plan Review 하니스** 플러그인을 배포합니다.

> Claude가 plan mode에서 설계를 끝내면, 사용자에게 보여주기 전에 **Codex가 시니어 아키텍트 관점으로 리뷰**합니다.
> 이슈가 있으면 plan mode를 유지한 채 Claude에게 피드백을 주어 plan을 고치게 하고, 통과할 때까지 반복합니다.

## 설치

```
/plugin marketplace add weekyear/claude-codex-plan-review
/plugin install plan-review@codex-plan-review
/plan-review:toggle full
```

전제조건: `codex` CLI(설치+인증), `jq`. 자세한 내용은 [plugins/plan-review/README.md](plugins/plan-review/README.md).

## 구성

```
.claude-plugin/marketplace.json     마켓플레이스 매니페스트 (마켓플레이스: codex-plan-review)
plugins/plan-review/                플러그인 본체 (플러그인: plan-review)
  ├── .claude-plugin/plugin.json
  ├── hooks/hooks.json              ExitPlanMode/Write·Edit/SessionStart/PreCompact 훅
  ├── commands/toggle.md            /plan-review:toggle
  ├── scripts/                      lib.sh · plan-tracker.sh · plan-review.sh · toggle.sh · context.sh
  ├── config.env.example            설정 손잡이 예시
  └── README.md                     상세 문서
```

## 라이선스
MIT
