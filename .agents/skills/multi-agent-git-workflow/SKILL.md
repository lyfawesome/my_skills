---
name: multi-agent-git-workflow
description: Establish, inventory, audit, seed, and safely retire Git worktrees for parallel coding agents. Use when coordinating agents, creating or registering worktrees and branches, reporting worktree/task/baseline/PR status, checking dirty/unpushed/unmerged risks, measuring build-output disk usage, deciding whether cleanup is safe, accelerating a new worktree from a stable canonical checkout, or preparing changes for PR review and merge.
---

# Multi-agent Git worktree management

Keep the canonical checkout clean and stable. Give every task an isolated worktree and branch. Treat the manager's registry as operational metadata, while Git remains authoritative for repository state.

## Required procedure

1. Read [references/operations.md](references/operations.md) before creating, seeding, or retiring a worktree.
2. Use [scripts/WorktreeManager.ps1](scripts/WorktreeManager.ps1) for registration, creation, status, audit, cleanup decisions, and build seeding. Do not reconstruct its logic with ad-hoc shell commands.
3. Register every canonical checkout once and every task worktree immediately after creation. Record the task, branch, baseline commit, and PR URL or number when known.
4. Run `audit` before integration or cleanup. Add `-Fetch` when an authoritative comparison with the remote is required and network access is authorized.
5. Treat `cleanupDecision = safe` as Git-level eligibility only. Close editors, terminals, build processes, and file viewers before removal. Remove a worktree only after the user authorizes cleanup.

## Quick commands

Set `$skillDir` to the folder containing this skill's loaded `SKILL.md`. The example uses a user installation. For a project installation use the actual skill directory under that project. Replace the sample project and paths with the checkout you are managing.

```powershell
$codexDir = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$skillDir = Join-Path $codexDir 'skills/multi-agent-git-workflow'
$manager = Join-Path $skillDir 'scripts/WorktreeManager.ps1'
$repo = Join-Path $HOME 'work/example'
$task = Join-Path $HOME 'work/example-agent-task'

& $manager register-project -Project example -CanonicalPath $repo `
  -MainBranch main -Remote origin `
  -BuildArtifactPath build,dist `
  -BuildSeedPath build/windows-debug/vcpkg_installed,build/windows-release/vcpkg_installed,dist

& $manager create -Project example -WorktreePath $task `
  -Task task -Branch agent/task -BaseRef origin/main -SeedBuild

& $manager status -Project example -IncludeDiskUsage
& $manager update-worktree -WorktreePath $task -PullRequest 123
& $manager update-worktree -WorktreePath $task -Lifecycle completed
& $manager audit -Fetch
& $manager can-clean -WorktreePath $task
```

The registry defaults to `$HOME/.codex/worktree-manager/registry.json`. Reports default to `$HOME/.codex/worktree-manager/reports/`. Pass `-RegistryPath` in tests or when isolation is required.

## Build seeding policy

- Copy only explicitly registered relative paths.
- Require source and target worktrees to be clean and at the exact same commit.
- Reject paths that escape either repository root, reparse points, symlinks, or junctions.
- Reject a seed containing `CMakeCache.txt`; CMake build trees are not safely relocatable because generated metadata embeds absolute paths and dependency state.
- Prefer portable dependency caches and installed artifacts such as `vcpkg_installed`, package caches, and `dist`.
- Use a shared compiler cache such as `sccache` for reusable object-code acceleration. Do not hardlink mutable build outputs between worktrees.
- Reconfigure and build in the target worktree after seeding. A copied artifact is an optimization, never evidence that target validation passed.

## Guardrails

- Treat default branches and canonical checkouts as integration surfaces, not task workspaces.
- Never share one worktree between agents or attach one branch to multiple worktrees.
- Never silently absorb, discard, reset, clean, rebase, amend, or force-push user changes.
- Register new tasks as `active`. Require an explicit `completed` lifecycle before cleanup can be safe.
- Never report a worktree as cleanup-safe if its task is not completed, or if it is dirty, detached, prunable, missing, unregistered, ahead of its upstream, or not merged into the configured remote main ref.
- A stale local `origin/main` can make ahead/behind results stale; state whether `-Fetch` ran.
- Keep secrets out of registry fields, reports, branches, logs, build seeds, and PR metadata.

## Deliverable

Report the project/worktree map, task ownership, baseline, PR, dirty/unpushed/unmerged risks, remote-main drift, disk usage, cleanup decisions, build-seed provenance, commands run, and unresolved limitations.
