---
inclusion: always
---
# Workflow

- Work from the spec in `.kiro/specs/001-iphone-photo-offload/`. Do one task at a time, in plan order.
- TDD: commit a failing `test`, then the `feat` that makes it pass.
- Commit message format: `[specship] M<milestone>.<task> <type>: <summary>` with type `test`, `feat`, `fix`, `refactor`, `docs` or `chore`. The `commit-msg` hook adds the `#NNN` number. Install it with `scripts/install-hooks.sh`. Never bypass it.
- No amend, rebase, squash or force-push, so commit numbers stay sequential.
- Keep README.md in step with behavior changes.
