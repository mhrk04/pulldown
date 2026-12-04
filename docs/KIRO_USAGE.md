# How Kiro was used to build Pulldown

Built in Kiro IDE during the Kiroween 2026 submission period (first commit Nov 30, 2026). The full history is in `git log`, with sequential commit numbers.

## Spec-driven development (main workflow)
- The **sample-specship power** drove the build: recon, plan, build, validate, ship. It produced a sprint contract with 33 numbered acceptance criteria and 14 failure modes (`.kiro/specs/001-iphone-photo-offload/requirements.md`), a design (`design.md`), and a task plan (`tasks.md`). Research, test cases, edge cases and manual checks are in `artifacts/`.
- The plan is split into milestones M1 to M9. Each task was handed to a fresh subagent and reviewed before the next one started (superpowers subagent-driven development).
- Compared with vibe coding: the contract fixed the dangerous behavior first (never delete from the iPhone unless the library copy is re-hashed; Live Photo parts move together). Later changes were checked against numbered criteria instead of memory.

## Test-driven development
- Each task commits a failing `test` first, then the `feat` that passes it (superpowers TDD). The history has 22 `test:` and 20 `feat:` commits, plus `fix:` commits from review rounds.
- The suite has about 190 tests (Swift Testing). Nearly all logic runs against `FakePhotoSource`, so real iPhone behavior (disconnects, iCloud-only items, Live Photo sidecars) is tested without hardware.

## Review and validation skills
- Later milestones (M8.x) are fix rounds from fresh-context code review (gstack review style): twin-safe deletion, validated stored paths and hashes, atomic index rebuild, iCloud-only tracking.
- M7.1 is a read-only probe run against a real iPhone, whose findings changed the Live Photo design (M9).

## Steering and hooks
- `.kiro/steering/` holds three always-on files: product rules that must never break, the tech constraints (no third-party dependencies, Swift Testing only, semantic colors only), and the commit workflow.
- `.kiro/hooks/` has two hooks: run `swift test` when core code is saved, and check README against UI changes. These were added near the end of the project, so they shaped the final polish, not the first build.
- A git `commit-msg` hook (`scripts/git-hooks/commit-msg`) numbers every commit, which gives a readable, sequential trail of progress.

## Not used
Custom agents, MCP servers and property-based testing were not used.
