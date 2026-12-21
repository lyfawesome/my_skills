# Operations reference

## Registry and authority

The registry records intent and ownership:

```text
project
  canonicalPath, remote, mainBranch, buildArtifactPaths, buildSeedPaths
  worktree
    path, task, lifecycle, branch, baselineCommit, pullRequest, createdAtUtc
```

Git is authoritative for current paths, HEADs, branches, dirty state, upstream state, and merge ancestry. An audit joins live Git data with the registry and flags either side when they disagree.

On Windows, Codex and the desktop user may create worktrees under different SIDs. The manager uses command-scoped `safe.directory=<exact-worktree-path>` for each Git subprocess. It never changes global Git configuration and never trusts a wildcard path.

Use a single canonical checkout and sibling task worktrees:

```text
parent/
  repo/
  repo-agent-api/
  repo-agent-ui/
```

Name task branches `agent/<task-slug>` and worktrees `<repo>-agent-<task-slug>`.

## Status semantics

- `behindBase`: commits present in the configured remote main ref but absent from the worktree HEAD.
- `aheadBase`: commits present in the worktree HEAD but absent from remote main.
- `unpushed`: commits present at HEAD but absent from the configured branch upstream.
- `mergedIntoBase`: true only when HEAD is an ancestor of the configured remote main ref. This intentionally stays conservative for squash merges.
- `lifecycle`: `active`, `paused`, `review`, or `completed`. New and migrated tasks default to `active`.
- `cleanupDecision = safe`: explicitly completed, registered non-canonical worktree, clean, attached branch, valid base ref, no unpushed commits, and HEAD merged into remote main.
- `cleanupDecision = blocked`: one or more Git-level blockers exist. Read `cleanupReasons`.

The manager does not claim that files are unlocked. Close processes before calling `git worktree remove`.

## Authoritative remote comparison

Without `-Fetch`, audits use the local remote-tracking ref and label it as cached. With authorization, use:

```powershell
& $manager audit -Project RepoName -Fetch
```

Fetch failure aborts that project's authoritative audit instead of silently presenting stale data as current.

## Build seed profiles

Register only paths that are portable between source directories. Good candidates include:

- `build/<preset>/vcpkg_installed`
- project-local dependency download caches
- `dist` or install/package staging outputs when useful
- explicitly relocatable generated SDKs

Do not register an entire CMake build directory. `CMakeCache.txt`, Ninja dependency databases, Visual Studio tracking logs, generated project files, and debug information can contain absolute paths. Copying them can cause configure failures, stale-source debugging, or missed recompilation.

Seeding requires:

1. Canonical and target worktrees are clean.
2. Both resolve to the same commit.
3. Every seed path is relative and remains inside each repository root.
4. No seed contains a CMake cache or reparse point.
5. The destination seed path does not already contain data.

The manager stores seed manifests beside the global registry under `seeds/<project>/`. It also records the latest seed provenance on the registered worktree. It does not add files to the target source tree.

For reusable compilation across paths, configure a compiler cache. Build-directory copying and hardlinks are not substitutes for a content-addressed compiler cache.

## Cleanup sequence

Generate an audit and inspect the exact path:

```powershell
& $manager can-clean -WorktreePath D:\work\repo-agent-api
git -C D:\work\repo worktree list --porcelain
```

After the user authorizes removal and all processes are closed:

```powershell
git -C D:\work\repo worktree remove D:\work\repo-agent-api
git -C D:\work\repo branch -d agent/api
git -C D:\work\repo worktree prune
```

Do not use `--force`, recursively delete the directory, or delete an unmerged branch as routine cleanup.

## PR and handoff contract

Record the PR when it exists. A task handoff must report branch, worktree path, baseline commit, changed paths, test commands/results, data or migration impact, PR, merge state, and known risks. A registered PR is descriptive; the manager does not treat a URL alone as proof of merge.
