# Mira

- Never add unit tests (`XCTest`, `Testing`, `*_test.ts`, `*.test.ts`). Use TesterArmy E2E scenarios for runtime checks.
- Do not deploy, connect accounts, post content, or mutate external services without owner approval.
- Run `python3 scripts/check-agent-rules.py` before finishing Swift/TS edits, and `deno task ci:backend` after editing `supabase/functions/`.
