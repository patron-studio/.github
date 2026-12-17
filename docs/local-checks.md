# Local checks standard

How the git hooks and `ci:local` run in every `patron-studio` repo, so checks
stay as strict as CI but don't make people (or Claude sessions) wait. The
[CI standard](ci-standard.md) covers what GitHub runs; this covers the laptop.
Check a repo with [`scripts/audit-ci.sh`](../scripts/audit-ci.sh).

## Why

On 17 Dec 2026 most of the waiting in omkai came from repeated work and from
sessions fighting over memory, not from the tests:

- Every commit typechecked and linted the whole repo. Two sessions committing
  at once pushed a 16 GB laptop into swap and both slowed right down.
- The full suite ran on push, then again in `ci:local` on identical code:
  `ci:local` set placeholder env vars the hook didn't, and Turbo hashes those,
  so it saw different code.
- Narrow Turbo `inputs` could replay a stale pass: a change in a workspace
  package, or in a SQL or JSON file a test reads, didn't change the hash.

## The rules

| Where | What runs |
| --- | --- |
| Commit | Format and lint the **staged files only**, plus tests for changed files where the runner supports it (`vitest --changed`). No whole-repo typecheck or lint. |
| Push | The `CI` job's commands through Turbo (typecheck, lint or the lint the change can affect, tests). Unchanged packages replay from cache. |
| `ci:local` | The `CI` job's steps in full, before a release PR. Replays whatever the push hook already ran on the same code. |

1. **One queue for heavy checks.** Copy
   [`templates/local-checks/heavy-lock.sh`](../templates/local-checks/heavy-lock.sh)
   to `scripts/heavy-lock.sh`, unchanged. The push hook and `ci-local.sh` run
   under it (the commit hook too, where it runs tests). It is one lock for the
   whole machine, across repos: sessions take turns at full speed instead of
   swapping. Nothing is skipped; a waiting run says who holds the lock.
   `HEAVY_LOCK=0` skips the queue for one run.
   - Husky hook: put this at the top of the hook file.
     ```sh
     if [ -z "${HEAVY_LOCK_HELD:-}" ]; then
       exec bash scripts/heavy-lock.sh sh -e "$0" "$@"
     fi
     ```
   - Lefthook: `run: bash scripts/heavy-lock.sh pnpm turbo run lint typecheck test`
   - `ci-local.sh`: after `set -euo pipefail`,
     ```bash
     if [ -z "${HEAVY_LOCK_HELD:-}" ]; then
       exec bash "$(dirname "$0")/heavy-lock.sh" bash "$0" "$@"
     fi
     ```
2. **One env file for every check run.** If the `CI` job sets env vars
   (placeholders), they live in `scripts/ci-env.sh` as `KEY=value` lines.
   `ci.yml` loads it with `grep -E '^[A-Z_]+=' scripts/ci-env.sh >> "$GITHUB_ENV"`;
   the hooks and `ci-local.sh` with `set -a; . scripts/ci-env.sh; set +a`.
   Never a second copy of the list.
3. **Turbo hashes must be complete.** Give `typecheck` and `test` (and `lint`
   if its rules are type-aware) a transit dependency, and keep their inputs at
   `$TURBO_DEFAULT$` unless you can show what a narrower list leaves out:
   ```json
   "transit": { "dependsOn": ["^transit"] },
   "typecheck": { "dependsOn": ["transit"], "inputs": ["$TURBO_DEFAULT$", "!**/*.md"] },
   "test": { "dependsOn": ["transit"], "inputs": ["$TURBO_DEFAULT$"] }
   ```
   Worktrees share the main checkout's Turbo cache on their own; don't set
   `cacheDir`, which turns that off.
4. **Commit hooks never rewrite or stash other work.** Check, don't fix, in a
   checkout other sessions share, or use Lefthook's `stage_fixed` on staged
   files only. Never `lint-staged` with its default stash.
5. **A test suite over ~10 minutes on one runner is sharded in CI.** Run the
   tests in a matrix (`vitest --shard=n/4`) beside one checks job, and make the
   job named `CI` judge them all (`needs:` both, `if: !cancelled()`). Each
   shard pays its own install, so only where the wait matters (omkai).
6. **Apps people sign in to get a deploy check.** A short Playwright run
   against the dev site (sign in, open the main pages, one dry run of the
   riskiest upload or import) runs in `ci:local` against the deployed dev
   commit, so a release can't go out while dev is broken. Unit tests can't see
   real-sized data or the deployed app.

## Which repos

Every Full-tier repo in [repo-standard.md](repo-standard.md). Most sites
already format and lint staged files only, or run everything on push; their
step is mainly the lock (rule 1). omkai is the reference for all six rules.
