[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet(
        "register-project", "update-project", "register-worktree", "update-worktree",
        "create", "status", "audit", "can-clean", "seed-build"
    )]
    [string]$Action = "status",
    [string]$Project,
    [string]$CanonicalPath,
    [string]$WorktreePath,
    [string]$Task,
    [ValidateSet("active", "paused", "review", "completed")]
    [string]$Lifecycle = "active",
    [string]$Branch,
    [string]$BaseRef,
    [string]$BaselineCommit,
    [string]$PullRequest,
    [string]$MainBranch = "main",
    [string]$Remote = "origin",
    [string[]]$BuildArtifactPath = @(),
    [string[]]$BuildSeedPath = @(),
    [string]$ReportPath,
    [string]$RegistryPath = (Join-Path $HOME ".codex/worktree-manager/registry.json"),
    [switch]$IncludeDiskUsage,
    [switch]$Fetch,
    [switch]$SeedBuild,
    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$ScriptParameters = @{} + $PSBoundParameters

function ConvertTo-NormalPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    return [System.IO.Path]::GetFullPath($Path).TrimEnd(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar)
}

function Test-SamePath {
    param([string]$Left, [string]$Right)
    return [string]::Equals(
        (ConvertTo-NormalPath $Left),
        (ConvertTo-NormalPath $Right),
        [System.StringComparison]::OrdinalIgnoreCase)
}

function Invoke-Git {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [switch]$AllowFailure
    )
    $normalPath = ConvertTo-NormalPath $Path
    $gitSafePath = $normalPath.Replace('\', '/')
    # Codex and the desktop user can create sibling worktrees under different
    # Windows SIDs. Trust only this explicit path for this one Git process;
    # never mutate global safe.directory configuration.
    $output = @(& git -c "safe.directory=$gitSafePath" -C $normalPath @Arguments 2>&1)
    $exitCode = $LASTEXITCODE
    $text = (@($output | ForEach-Object { [string]$_ }) -join "`n").Trim()
    if ($exitCode -ne 0 -and -not $AllowFailure) {
        throw "git -C '$normalPath' $($Arguments -join ' ') failed ($exitCode): $text"
    }
    return [pscustomobject]@{
        ExitCode = $exitCode
        Output = @($output | ForEach-Object { [string]$_ })
        Text = $text
    }
}

function Assert-GitRepository {
    param([string]$Path)
    $result = Invoke-Git -Path $Path -Arguments @("rev-parse", "--show-toplevel")
    return ConvertTo-NormalPath $result.Text
}

function New-Registry {
    return [pscustomobject]@{ schemaVersion = 1; projects = @() }
}

function Read-Registry {
    if (-not (Test-Path -LiteralPath $RegistryPath)) { return New-Registry }
    $content = Get-Content -LiteralPath $RegistryPath -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($content)) { return New-Registry }
    $registry = $content | ConvertFrom-Json
    if ($registry.schemaVersion -ne 1) {
        throw "Unsupported registry schema version: $($registry.schemaVersion)"
    }
    if ($null -eq $registry.projects) {
        $registry | Add-Member -NotePropertyName projects -NotePropertyValue @() -Force
    }
    foreach ($projectRecord in @($registry.projects)) {
        if ($null -eq $projectRecord.PSObject.Properties['buildArtifactPaths']) {
            $projectRecord | Add-Member -NotePropertyName buildArtifactPaths -NotePropertyValue @()
        }
        if ($null -eq $projectRecord.PSObject.Properties['buildSeedPaths']) {
            $projectRecord | Add-Member -NotePropertyName buildSeedPaths -NotePropertyValue @()
        }
        if ($null -eq $projectRecord.PSObject.Properties['worktrees']) {
            $projectRecord | Add-Member -NotePropertyName worktrees -NotePropertyValue @()
        }
        foreach ($registered in @($projectRecord.worktrees)) {
            if ($null -eq $registered.PSObject.Properties['lifecycle']) {
                $registered | Add-Member -NotePropertyName lifecycle -NotePropertyValue "active"
            }
        }
    }
    return $registry
}

function Get-OptionalProperty {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $Default }
    return $property.Value
}

function Write-Registry {
    param([Parameter(Mandatory = $true)]$Registry)
    $directory = Split-Path -Parent $RegistryPath
    if (-not [string]::IsNullOrWhiteSpace($directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    $temporaryPath = "$RegistryPath.$PID.tmp"
    $jsonText = $Registry | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText(
        $temporaryPath, $jsonText + [Environment]::NewLine,
        [System.Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temporaryPath -Destination $RegistryPath -Force
}

function Get-ProjectRecord {
    param($Registry, [string]$Name)
    $matches = @($Registry.projects | Where-Object {
        [string]::Equals($_.name, $Name, [System.StringComparison]::OrdinalIgnoreCase)
    })
    if ($matches.Count -ne 1) {
        throw "Expected one registered project named '$Name'; found $($matches.Count)."
    }
    return $matches[0]
}

function Get-ProjectForWorktree {
    param($Registry, [string]$Path)
    $normalized = ConvertTo-NormalPath $Path
    foreach ($projectRecord in @($Registry.projects)) {
        if (Test-SamePath $projectRecord.canonicalPath $normalized) { return $projectRecord }
        foreach ($registered in @($projectRecord.worktrees)) {
            if (Test-SamePath $registered.path $normalized) { return $projectRecord }
        }
    }
    throw "No project registration owns worktree '$normalized'."
}

function Get-PorcelainWorktrees {
    param([string]$Canonical)
    $result = Invoke-Git -Path $Canonical -Arguments @("worktree", "list", "--porcelain")
    $items = @()
    $current = $null
    foreach ($line in ($result.Text -split "`r?`n")) {
        if ($line.StartsWith("worktree ")) {
            if ($null -ne $current) { $items += [pscustomobject]$current }
            $current = [ordered]@{
                path = ConvertTo-NormalPath $line.Substring(9)
                head = ""
                branch = ""
                detached = $false
                prunable = $false
            }
        } elseif ($null -ne $current -and $line.StartsWith("HEAD ")) {
            $current.head = $line.Substring(5)
        } elseif ($null -ne $current -and $line.StartsWith("branch ")) {
            $current.branch = $line.Substring(7) -replace '^refs/heads/', ''
        } elseif ($null -ne $current -and $line -eq "detached") {
            $current.detached = $true
        } elseif ($null -ne $current -and $line.StartsWith("prunable")) {
            $current.prunable = $true
        }
    }
    if ($null -ne $current) { $items += [pscustomobject]$current }
    return @($items)
}

function Get-DirectoryBytes {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return [int64]0 }
    [int64]$total = 0
    $pending = [System.Collections.Generic.Stack[string]]::new()
    $pending.Push((ConvertTo-NormalPath $Path))
    while ($pending.Count -gt 0) {
        $directory = $pending.Pop()
        try {
            foreach ($file in [System.IO.Directory]::EnumerateFiles($directory)) {
                try { $total += [System.IO.FileInfo]::new($file).Length } catch { }
            }
            foreach ($child in [System.IO.Directory]::EnumerateDirectories($directory)) {
                try {
                    $attributes = [System.IO.File]::GetAttributes($child)
                    if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
                        $pending.Push($child)
                    }
                } catch { }
            }
        } catch { }
    }
    return $total
}

function Format-Bytes {
    param([int64]$Value)
    $units = @("B", "KiB", "MiB", "GiB", "TiB")
    [double]$display = $Value
    $index = 0
    while ($display -ge 1024 -and $index -lt $units.Count - 1) {
        $display /= 1024
        ++$index
    }
    return "{0:N2} {1}" -f $display, $units[$index]
}

function Get-RegisteredWorktree {
    param($ProjectRecord, [string]$Path)
    $matches = @($ProjectRecord.worktrees | Where-Object { Test-SamePath $_.path $Path })
    if ($matches.Count -gt 1) { throw "Duplicate worktree registrations for '$Path'." }
    if ($matches.Count -eq 1) { return $matches[0] }
    return $null
}

function Get-GitCount {
    param([string]$Path, [string]$Range)
    $result = Invoke-Git -Path $Path -Arguments @("rev-list", "--count", $Range) -AllowFailure
    if ($result.ExitCode -ne 0) { return $null }
    return [int]$result.Text
}

function Get-WorktreeStatus {
    param($ProjectRecord, $LiveWorktree, [switch]$MeasureDisk)
    $path = $LiveWorktree.path
    $registration = Get-RegisteredWorktree -ProjectRecord $ProjectRecord -Path $path
    $baseRef = "$($ProjectRecord.remote)/$($ProjectRecord.mainBranch)"
    $risks = [System.Collections.Generic.List[string]]::new()
    $cleanupReasons = [System.Collections.Generic.List[string]]::new()
    $isCanonical = Test-SamePath $path $ProjectRecord.canonicalPath

    if (-not (Test-Path -LiteralPath $path -PathType Container)) {
        $risks.Add("MissingPath")
        $cleanupReasons.Add("worktree path is missing")
    }
    if ($null -eq $registration -and -not $isCanonical) {
        $risks.Add("Unregistered")
        $cleanupReasons.Add("worktree is not registered")
    }
    if ($LiveWorktree.detached) {
        $risks.Add("DetachedHead")
        $cleanupReasons.Add("HEAD is detached")
    }
    if ($LiveWorktree.prunable) {
        $risks.Add("PrunableMetadata")
        $cleanupReasons.Add("Git reports prunable worktree metadata")
    }
    $taskLifecycle = if ($null -ne $registration) {
        [string](Get-OptionalProperty -Object $registration -Name "lifecycle" -Default "active")
    } else { "" }
    if (-not $isCanonical -and $null -ne $registration -and $taskLifecycle -ne "completed") {
        $risks.Add("TaskLifecycle:$taskLifecycle")
        $cleanupReasons.Add("task lifecycle is '$taskLifecycle', not 'completed'")
    }
    if ($null -ne $registration -and
        -not [string]::Equals(
            [string]$registration.branch, [string]$LiveWorktree.branch,
            [System.StringComparison]::Ordinal)) {
        $risks.Add("RegistrationBranchMismatch")
        $cleanupReasons.Add("registered branch differs from live branch")
    }

    $dirtyCount = $null
    $behindBase = $null
    $aheadBase = $null
    $upstream = ""
    $unpushed = $null
    $mergedIntoBase = $false
    $baseAvailable = $false

    if (Test-Path -LiteralPath $path -PathType Container) {
        $dirty = Invoke-Git -Path $path -Arguments @("status", "--porcelain=v1") -AllowFailure
        if ($dirty.ExitCode -eq 0) {
            $dirtyCount = @($dirty.Output | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
            if ($dirtyCount -gt 0) {
                $risks.Add("Dirty:$dirtyCount")
                $cleanupReasons.Add("$dirtyCount uncommitted or untracked entries")
            }
        } else {
            $risks.Add("StatusUnavailable")
            $cleanupReasons.Add("git status failed")
        }

        $baseCheck = Invoke-Git -Path $path -Arguments @("rev-parse", "--verify", $baseRef) -AllowFailure
        $baseAvailable = $baseCheck.ExitCode -eq 0
        if ($baseAvailable) {
            $counts = Invoke-Git -Path $path -Arguments @(
                "rev-list", "--left-right", "--count", "$baseRef...HEAD") -AllowFailure
            if ($counts.ExitCode -eq 0 -and $counts.Text -match '^(\d+)\s+(\d+)$') {
                $behindBase = [int]$Matches[1]
                $aheadBase = [int]$Matches[2]
                if ($behindBase -gt 0) { $risks.Add("BehindBase:$behindBase") }
            }
            $merged = Invoke-Git -Path $path -Arguments @(
                "merge-base", "--is-ancestor", "HEAD", $baseRef) -AllowFailure
            $mergedIntoBase = $merged.ExitCode -eq 0
            if (-not $isCanonical -and -not $mergedIntoBase) {
                $risks.Add("UnmergedIntoBase")
                $cleanupReasons.Add("HEAD is not an ancestor of $baseRef")
            }
        } else {
            $risks.Add("BaseRefMissing:$baseRef")
            $cleanupReasons.Add("base ref '$baseRef' is unavailable")
        }

        $upstreamResult = Invoke-Git -Path $path -Arguments @(
            "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}") -AllowFailure
        if ($upstreamResult.ExitCode -eq 0) {
            $upstream = $upstreamResult.Text
            $unpushed = Get-GitCount -Path $path -Range "$upstream..HEAD"
            if ($null -ne $unpushed -and $unpushed -gt 0) {
                $risks.Add("Unpushed:$unpushed")
                $cleanupReasons.Add("$unpushed commits are not in upstream '$upstream'")
            }
        } elseif (-not $isCanonical) {
            $risks.Add("NoUpstream")
            if (-not $mergedIntoBase) { $cleanupReasons.Add("branch has no upstream") }
        }

        if ($null -ne $registration -and
            -not [string]::IsNullOrWhiteSpace([string]$registration.baselineCommit)) {
            $baselineCheck = Invoke-Git -Path $path -Arguments @(
                "merge-base", "--is-ancestor", [string]$registration.baselineCommit, "HEAD") -AllowFailure
            if ($baselineCheck.ExitCode -ne 0) {
                $risks.Add("BaselineNotAncestor")
                $cleanupReasons.Add("registered baseline is not an ancestor of HEAD")
            }
        }
    }

    if ($isCanonical) { $cleanupReasons.Add("canonical checkout is never a cleanup candidate") }

    [int64]$worktreeBytes = 0
    [int64]$buildBytes = 0
    $buildDetails = @()
    if ($MeasureDisk -and (Test-Path -LiteralPath $path -PathType Container)) {
        $worktreeBytes = Get-DirectoryBytes -Path $path
        foreach ($relative in @($ProjectRecord.buildArtifactPaths)) {
            $bytes = Get-DirectoryBytes -Path (Join-Path $path $relative)
            $buildBytes += $bytes
            $buildDetails += [pscustomobject]@{
                relativePath = $relative
                bytes = $bytes
                display = Format-Bytes $bytes
            }
        }
    }

    $safe = (-not $isCanonical) -and ($null -ne $registration) -and
        (-not $LiveWorktree.detached) -and (-not $LiveWorktree.prunable) -and
        ($dirtyCount -eq 0) -and $baseAvailable -and $mergedIntoBase -and
        (($null -eq $unpushed) -or ($unpushed -eq 0)) -and
        ($cleanupReasons.Count -eq 0)

    return [pscustomobject]@{
        project = $ProjectRecord.name
        path = $path
        canonical = $isCanonical
        task = if ($null -ne $registration) { $registration.task } else { "" }
        lifecycle = $taskLifecycle
        branch = $LiveWorktree.branch
        head = $LiveWorktree.head
        baselineCommit = if ($null -ne $registration) { $registration.baselineCommit } else { "" }
        baselineSource = if ($null -ne $registration) {
            Get-OptionalProperty -Object $registration -Name "baselineSource" -Default "legacy"
        } else { "" }
        pullRequest = if ($null -ne $registration) { $registration.pullRequest } else { "" }
        lastBuildSeed = if ($null -ne $registration) {
            Get-OptionalProperty -Object $registration -Name "lastBuildSeed"
        } else { $null }
        upstream = $upstream
        dirtyCount = $dirtyCount
        behindBase = $behindBase
        aheadBase = $aheadBase
        unpushed = $unpushed
        mergedIntoBase = $mergedIntoBase
        risks = @($risks)
        cleanupDecision = if ($safe) { "safe" } else { "blocked" }
        cleanupReasons = @($cleanupReasons)
        worktreeBytes = $worktreeBytes
        worktreeSize = if ($MeasureDisk) { Format-Bytes $worktreeBytes } else { "not measured" }
        buildBytes = $buildBytes
        buildSize = if ($MeasureDisk) { Format-Bytes $buildBytes } else { "not measured" }
        buildDetails = $buildDetails
    }
}

function Get-AuditData {
    param($Registry, [string]$ProjectName, [switch]$MeasureDisk, [switch]$RefreshRemote)
    $projects = if ([string]::IsNullOrWhiteSpace($ProjectName)) {
        @($Registry.projects)
    } else { @(Get-ProjectRecord -Registry $Registry -Name $ProjectName) }
    $results = @()
    foreach ($projectRecord in $projects) {
        if ($RefreshRemote) {
            Invoke-Git -Path $projectRecord.canonicalPath -Arguments @(
                "fetch", "--prune", $projectRecord.remote) | Out-Null
        }
        $live = Get-PorcelainWorktrees -Canonical $projectRecord.canonicalPath
        foreach ($worktree in $live) {
            $results += Get-WorktreeStatus -ProjectRecord $projectRecord `
                -LiveWorktree $worktree -MeasureDisk:$MeasureDisk
        }
        foreach ($registered in @($projectRecord.worktrees)) {
            $found = @($live | Where-Object { Test-SamePath $_.path $registered.path }).Count -gt 0
            if (-not $found) {
                $results += [pscustomobject]@{
                    project = $projectRecord.name; path = $registered.path; canonical = $false
                    task = $registered.task; branch = $registered.branch; head = ""
                    lifecycle = Get-OptionalProperty -Object $registered -Name "lifecycle" -Default "active"
                    baselineCommit = $registered.baselineCommit; pullRequest = $registered.pullRequest
                    baselineSource = Get-OptionalProperty -Object $registered -Name "baselineSource" -Default "legacy"
                    lastBuildSeed = Get-OptionalProperty -Object $registered -Name "lastBuildSeed"
                    upstream = ""; dirtyCount = $null; behindBase = $null; aheadBase = $null
                    unpushed = $null; mergedIntoBase = $false
                    risks = @("RegisteredButMissing"); cleanupDecision = "blocked"
                    cleanupReasons = @("registered worktree is absent from git worktree list")
                    worktreeBytes = 0; worktreeSize = "not measured"
                    buildBytes = 0; buildSize = "not measured"; buildDetails = @()
                }
            }
        }
    }
    return [pscustomobject]@{
        generatedAtUtc = [DateTime]::UtcNow.ToString("o")
        registryPath = ConvertTo-NormalPath $RegistryPath
        remoteRefs = if ($RefreshRemote) { "fetched" } else { "cached-local-tracking-refs" }
        worktrees = @($results)
    }
}

function Convert-AuditToMarkdown {
    param($Audit)
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("# Git worktree maintenance audit")
    $lines.Add("")
    $lines.Add("- Generated UTC: $($Audit.generatedAtUtc)")
    $lines.Add("- Registry: $($Audit.registryPath)")
    $lines.Add("- Remote refs: $($Audit.remoteRefs)")
    $lines.Add("")
    $lines.Add("| Project | Task | Lifecycle | Branch | Behind | Dirty | Unpushed | Merged | Cleanup | Disk | Build | Path |")
    $lines.Add("| --- | --- | --- | --- | ---: | ---: | ---: | --- | --- | ---: | ---: | --- |")
    foreach ($item in $Audit.worktrees) {
        $displayTask = if ([string]::IsNullOrWhiteSpace($item.task)) { "(canonical)" } else { $item.task }
        $displayLifecycle = if ([string]::IsNullOrWhiteSpace($item.lifecycle)) { "n/a" } else { $item.lifecycle }
        $lines.Add("| $($item.project) | $displayTask | $displayLifecycle | $($item.branch) | $($item.behindBase) | $($item.dirtyCount) | $($item.unpushed) | $($item.mergedIntoBase) | $($item.cleanupDecision) | $($item.worktreeSize) | $($item.buildSize) | $($item.path) |")
    }
    $lines.Add("")
    foreach ($item in $Audit.worktrees) {
        $displayLifecycle = if ([string]::IsNullOrWhiteSpace($item.lifecycle)) { "n/a" } else { $item.lifecycle }
        $lines.Add("## $($item.project): $($item.task) [$($item.branch)]")
        $lines.Add("")
        $lines.Add("- Path: ``$($item.path)``")
        $lines.Add("- HEAD: ``$($item.head)``")
        $baselineText = if ([string]::IsNullOrWhiteSpace($item.baselineCommit)) { "n/a" } else { "``$($item.baselineCommit)``" }
        $baselineSourceText = if ([string]::IsNullOrWhiteSpace($item.baselineSource)) { "n/a" } else { $item.baselineSource }
        $prText = if ([string]::IsNullOrWhiteSpace($item.pullRequest)) { "not recorded" } else { $item.pullRequest }
        $lines.Add("- Baseline: $baselineText")
        $lines.Add("- Baseline source: $baselineSourceText")
        $lines.Add("- Task lifecycle: $displayLifecycle")
        $lines.Add("- PR: $prText")
        if ($null -ne $item.lastBuildSeed) {
            $lines.Add("- Last build seed: $($item.lastBuildSeed.seededAtUtc) from ``$($item.lastBuildSeed.sourcePath)`` at ``$($item.lastBuildSeed.commit)``")
        } else {
            $lines.Add("- Last build seed: none")
        }
        $riskText = if (@($item.risks).Count -eq 0) { "none" } else { @($item.risks) -join ', ' }
        $cleanupText = if (@($item.cleanupReasons).Count -eq 0) {
            "eligible by Git checks; close processes before removal"
        } else { @($item.cleanupReasons) -join '; ' }
        $lines.Add("- Risks: $riskText")
        $lines.Add("- Cleanup: $($item.cleanupDecision) -- $cleanupText")
        $lines.Add("")
    }
    return $lines -join [Environment]::NewLine
}

function Assert-RelativePaths {
    param([string[]]$Paths, [string]$Label)
    foreach ($relative in @($Paths)) {
        if ([string]::IsNullOrWhiteSpace($relative) -or
            [System.IO.Path]::IsPathRooted($relative) -or
            $relative -match '(^|[\\/])\.\.([\\/]|$)') {
            throw "$Label must contain non-empty repository-relative paths: '$relative'."
        }
    }
}

function Assert-NoOverlappingPaths {
    param([string[]]$Paths, [string]$Label)
    $normalized = @($Paths | ForEach-Object {
        ([string]$_).Replace('\', '/').Trim('/')
    } | Sort-Object -Unique)
    for ($i = 0; $i -lt $normalized.Count; ++$i) {
        for ($j = $i + 1; $j -lt $normalized.Count; ++$j) {
            if ($normalized[$j].StartsWith(
                    $normalized[$i] + '/',
                    [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "$Label overlap and would be counted or copied twice: '$($normalized[$i])' and '$($normalized[$j])'."
            }
        }
    }
}

function Register-ProjectAction {
    if ([string]::IsNullOrWhiteSpace($CanonicalPath)) { throw "-CanonicalPath is required." }
    $root = Assert-GitRepository -Path $CanonicalPath
    $name = if ([string]::IsNullOrWhiteSpace($Project)) { Split-Path -Leaf $root } else { $Project }
    $registry = Read-Registry
    $duplicate = @($registry.projects | Where-Object {
        [string]::Equals($_.name, $name, [System.StringComparison]::OrdinalIgnoreCase) -or
        (Test-SamePath $_.canonicalPath $root)
    })
    if ($duplicate.Count -gt 0) { throw "Project name or canonical path is already registered." }
    Assert-RelativePaths -Paths $BuildArtifactPath -Label "Build artifact paths"
    Assert-RelativePaths -Paths $BuildSeedPath -Label "Build seed paths"
    Assert-NoOverlappingPaths -Paths $BuildArtifactPath -Label "Build artifact paths"
    Assert-NoOverlappingPaths -Paths $BuildSeedPath -Label "Build seed paths"
    $record = [pscustomobject]@{
        name = $name; canonicalPath = $root; remote = $Remote; mainBranch = $MainBranch
        buildArtifactPaths = @($BuildArtifactPath | Select-Object -Unique)
        buildSeedPaths = @($BuildSeedPath | Select-Object -Unique)
        worktrees = @(); registeredAtUtc = [DateTime]::UtcNow.ToString("o")
    }
    $registry.projects = @($registry.projects) + $record
    Write-Registry -Registry $registry
    return $record
}

function Update-ProjectAction {
    if ([string]::IsNullOrWhiteSpace($Project)) { throw "-Project is required." }
    $registry = Read-Registry
    $projectRecord = Get-ProjectRecord -Registry $registry -Name $Project
    if ($ScriptParameters.ContainsKey("MainBranch")) { $projectRecord.mainBranch = $MainBranch }
    if ($ScriptParameters.ContainsKey("Remote")) { $projectRecord.remote = $Remote }
    if ($ScriptParameters.ContainsKey("BuildArtifactPath")) {
        Assert-RelativePaths -Paths $BuildArtifactPath -Label "Build artifact paths"
        Assert-NoOverlappingPaths -Paths $BuildArtifactPath -Label "Build artifact paths"
        $projectRecord.buildArtifactPaths = @($BuildArtifactPath | Select-Object -Unique)
    }
    if ($ScriptParameters.ContainsKey("BuildSeedPath")) {
        Assert-RelativePaths -Paths $BuildSeedPath -Label "Build seed paths"
        Assert-NoOverlappingPaths -Paths $BuildSeedPath -Label "Build seed paths"
        $projectRecord.buildSeedPaths = @($BuildSeedPath | Select-Object -Unique)
    }
    Write-Registry -Registry $registry
    return $projectRecord
}

function Register-WorktreeAction {
    if ([string]::IsNullOrWhiteSpace($Project) -or [string]::IsNullOrWhiteSpace($WorktreePath)) {
        throw "-Project and -WorktreePath are required."
    }
    $registry = Read-Registry
    $projectRecord = Get-ProjectRecord -Registry $registry -Name $Project
    $path = Assert-GitRepository -Path $WorktreePath
    $live = @(Get-PorcelainWorktrees -Canonical $projectRecord.canonicalPath | Where-Object {
        Test-SamePath $_.path $path
    })
    if ($live.Count -ne 1) { throw "'$path' is not exactly one live project worktree." }
    if ($null -ne (Get-RegisteredWorktree -ProjectRecord $projectRecord -Path $path)) {
        throw "Worktree '$path' is already registered."
    }
    $branchName = if ([string]::IsNullOrWhiteSpace($Branch)) { $live[0].branch } else { $Branch }
    if ([string]::IsNullOrWhiteSpace($branchName)) { throw "Detached worktrees cannot be registered." }
    $head = (Invoke-Git -Path $path -Arguments @("rev-parse", "HEAD")).Text
    $baselineSource = "explicit"
    $base = $BaselineCommit
    if ([string]::IsNullOrWhiteSpace($base)) {
        $configuredBase = "$($projectRecord.remote)/$($projectRecord.mainBranch)"
        $mergeBase = Invoke-Git -Path $path -Arguments @(
            "merge-base", "HEAD", $configuredBase) -AllowFailure
        if ($mergeBase.ExitCode -ne 0) {
            throw "Cannot infer baseline because '$configuredBase' is unavailable or unrelated."
        }
        $base = $mergeBase.Text
        $baselineSource = "inferred-merge-base"
    }
    $record = [pscustomobject]@{
        path = $path; task = $Task; branch = $branchName; baselineCommit = $base
        baselineSource = $baselineSource
        lifecycle = $Lifecycle; pullRequest = $PullRequest; lastBuildSeed = $null
        createdAtUtc = [DateTime]::UtcNow.ToString("o")
    }
    $projectRecord.worktrees = @($projectRecord.worktrees) + $record
    Write-Registry -Registry $registry
    return $record
}

function Update-WorktreeAction {
    if ([string]::IsNullOrWhiteSpace($WorktreePath)) { throw "-WorktreePath is required." }
    $registry = Read-Registry
    $projectRecord = if ([string]::IsNullOrWhiteSpace($Project)) {
        Get-ProjectForWorktree -Registry $registry -Path $WorktreePath
    } else { Get-ProjectRecord -Registry $registry -Name $Project }
    $registration = Get-RegisteredWorktree -ProjectRecord $projectRecord -Path $WorktreePath
    if ($null -eq $registration) { throw "Worktree is not registered." }
    if ($ScriptParameters.ContainsKey("Task")) { $registration.task = $Task }
    if ($ScriptParameters.ContainsKey("Lifecycle")) { $registration.lifecycle = $Lifecycle }
    if ($ScriptParameters.ContainsKey("PullRequest")) { $registration.pullRequest = $PullRequest }
    if ($ScriptParameters.ContainsKey("BaselineCommit")) {
        $valid = Invoke-Git -Path $WorktreePath -Arguments @(
            "rev-parse", "--verify", "$BaselineCommit^{commit}") -AllowFailure
        if ($valid.ExitCode -ne 0) { throw "Invalid baseline commit '$BaselineCommit'." }
        $registration.baselineCommit = $valid.Text
        $registration | Add-Member -NotePropertyName baselineSource `
            -NotePropertyValue "explicit" -Force
    }
    Write-Registry -Registry $registry
    return $registration
}

function Copy-SeedDirectory {
    param([string]$Source, [string]$Destination)
    if (Test-Path -LiteralPath $Destination) {
        $hasContent = $null -ne (Get-ChildItem -LiteralPath $Destination -Force | Select-Object -First 1)
        if ($hasContent) { throw "Seed destination is not empty: '$Destination'." }
    } else { New-Item -ItemType Directory -Path $Destination -Force | Out-Null }

    $robocopy = Get-Command robocopy.exe -ErrorAction SilentlyContinue
    if ($null -ne $robocopy) {
        & $robocopy.Source $Source $Destination /E /COPY:DAT /DCOPY:DAT /R:2 /W:1 /XJ /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy failed with exit code $LASTEXITCODE." }
    } else {
        Get-ChildItem -LiteralPath $Source -Force | ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination $Destination -Recurse -Force
        }
    }
}

function Assert-SafeSeedPath {
    param([string]$Root, [string]$RelativePath, [switch]$MustExist)
    if ([System.IO.Path]::IsPathRooted($RelativePath) -or $RelativePath -match '(^|[\\/])\.\.([\\/]|$)') {
        throw "Unsafe build seed path '$RelativePath'."
    }
    $rootPath = ConvertTo-NormalPath $Root
    $candidate = ConvertTo-NormalPath (Join-Path $rootPath $RelativePath)
    $prefix = $rootPath + [System.IO.Path]::DirectorySeparatorChar
    if (-not $candidate.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Build seed escapes repository root: '$RelativePath'."
    }
    if ($MustExist -and -not (Test-Path -LiteralPath $candidate -PathType Container)) {
        throw "Build seed source does not exist: '$candidate'."
    }
    if (Test-Path -LiteralPath $candidate) {
        $item = Get-Item -LiteralPath $candidate -Force
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Build seed cannot be a reparse point: '$candidate'."
        }
    }
    return $candidate
}

function Assert-SeedSourceReady {
    param($ProjectRecord, [string]$ExpectedCommit)
    $sourceRoot = ConvertTo-NormalPath $ProjectRecord.canonicalPath
    $sourceDirty = (Invoke-Git -Path $sourceRoot -Arguments @(
        "status", "--porcelain=v1")).Output
    if (@($sourceDirty | Where-Object { $_ }).Count -gt 0) {
        throw "Canonical source worktree is not clean."
    }
    $sourceHead = (Invoke-Git -Path $sourceRoot -Arguments @("rev-parse", "HEAD")).Text
    if (-not [string]::IsNullOrWhiteSpace($ExpectedCommit) -and
        $sourceHead -ne $ExpectedCommit) {
        throw "Build seeding requires the canonical checkout at target baseline. Source=$sourceHead Target=$ExpectedCommit"
    }
    if (@($ProjectRecord.buildSeedPaths).Count -eq 0) {
        throw "Project '$($ProjectRecord.name)' has no registered build seed paths."
    }
    foreach ($relative in @($ProjectRecord.buildSeedPaths)) {
        $source = Assert-SafeSeedPath -Root $sourceRoot -RelativePath $relative -MustExist
        $cache = Get-ChildItem -LiteralPath $source -Filter CMakeCache.txt -File -Recurse `
            -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $cache) {
            throw "Refusing non-relocatable CMake build seed '$relative' because it contains '$($cache.FullName)'. Register portable subdirectories instead."
        }
    }
    return $sourceHead
}

function Invoke-SeedBuild {
    param($ProjectRecord, [string]$TargetPath)
    $sourceRoot = ConvertTo-NormalPath $ProjectRecord.canonicalPath
    $targetRoot = Assert-GitRepository -Path $TargetPath
    if (Test-SamePath $sourceRoot $targetRoot) { throw "Cannot seed canonical checkout into itself." }

    $registry = Read-Registry
    $persistedProject = Get-ProjectRecord -Registry $registry -Name $ProjectRecord.name
    $registration = Get-RegisteredWorktree -ProjectRecord $persistedProject -Path $targetRoot
    if ($null -eq $registration) { throw "Build seeding requires a registered target worktree." }

    $targetDirty = (Invoke-Git -Path $targetRoot -Arguments @("status", "--porcelain=v1")).Output
    if (@($targetDirty | Where-Object { $_ }).Count -gt 0) { throw "Target worktree is not clean." }
    $targetHead = (Invoke-Git -Path $targetRoot -Arguments @("rev-parse", "HEAD")).Text
    $sourceHead = Assert-SeedSourceReady -ProjectRecord $ProjectRecord `
        -ExpectedCommit $targetHead

    foreach ($relative in @($ProjectRecord.buildSeedPaths)) {
        $ignoreProbe = ($relative.TrimEnd([char]'/', [char]'\')) + "/.codex-seed-probe"
        $ignored = Invoke-Git -Path $targetRoot -Arguments @(
            "check-ignore", "-q", "--no-index", "--", $ignoreProbe) -AllowFailure
        if ($ignored.ExitCode -ne 0) {
            throw "Build seed destination must be ignored by Git: '$relative'."
        }
    }

    $copyPlan = @()
    foreach ($relative in @($ProjectRecord.buildSeedPaths)) {
        $source = Assert-SafeSeedPath -Root $sourceRoot -RelativePath $relative -MustExist
        $destination = Assert-SafeSeedPath -Root $targetRoot -RelativePath $relative
        $cache = Get-ChildItem -LiteralPath $source -Filter CMakeCache.txt -File -Recurse `
            -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $cache) {
            throw "Refusing non-relocatable CMake build seed '$relative' because it contains '$($cache.FullName)'. Register portable subdirectories instead."
        }
        if (Test-Path -LiteralPath $destination) {
            $hasContent = $null -ne (Get-ChildItem -LiteralPath $destination -Force | Select-Object -First 1)
            if ($hasContent) { throw "Seed destination is not empty: '$destination'." }
        }
        $copyPlan += [pscustomobject]@{
            relativePath = $relative
            source = $source
            destination = $destination
            sourceBytes = Get-DirectoryBytes -Path $source
        }
    }

    $seedResults = @()
    foreach ($plan in $copyPlan) {
        Copy-SeedDirectory -Source $plan.source -Destination $plan.destination
        $destinationBytes = Get-DirectoryBytes -Path $plan.destination
        if ($plan.sourceBytes -ne $destinationBytes) {
            throw "Seed verification failed for '$($plan.relativePath)': source=$($plan.sourceBytes) destination=$destinationBytes."
        }
        $seedResults += [pscustomobject]@{
            relativePath = $plan.relativePath; bytes = $destinationBytes
            display = Format-Bytes $destinationBytes
        }
    }
    $stateRoot = Split-Path -Parent (ConvertTo-NormalPath $RegistryPath)
    $safeProjectName = $ProjectRecord.name -replace '[^A-Za-z0-9._-]', '_'
    $manifestDirectory = Join-Path (Join-Path $stateRoot "seeds") $safeProjectName
    New-Item -ItemType Directory -Path $manifestDirectory -Force | Out-Null
    $manifestPath = Join-Path $manifestDirectory (
        "$($sourceHead.Substring(0, 12))-$([DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')).json")
    $manifest = [pscustomobject]@{
        schemaVersion = 1; project = $ProjectRecord.name; sourcePath = $sourceRoot
        targetPath = $targetRoot; commit = $sourceHead
        seededAtUtc = [DateTime]::UtcNow.ToString("o"); paths = $seedResults
        manifestPath = $manifestPath
    }
    [System.IO.File]::WriteAllText(
        $manifestPath, ($manifest | ConvertTo-Json -Depth 6) + [Environment]::NewLine,
        [System.Text.UTF8Encoding]::new($false))

    $registration | Add-Member -NotePropertyName lastBuildSeed -NotePropertyValue ([pscustomobject]@{
        sourcePath = $sourceRoot
        commit = $sourceHead
        seededAtUtc = $manifest.seededAtUtc
        manifestPath = $manifestPath
        paths = $seedResults
    }) -Force
    Write-Registry -Registry $registry
    return $manifest
}

$result = switch ($Action) {
    "register-project" { Register-ProjectAction }
    "update-project" { Update-ProjectAction }
    "register-worktree" { Register-WorktreeAction }
    "update-worktree" { Update-WorktreeAction }
    "create" {
        if ([string]::IsNullOrWhiteSpace($Project) -or
            [string]::IsNullOrWhiteSpace($WorktreePath) -or
            [string]::IsNullOrWhiteSpace($Task) -or
            [string]::IsNullOrWhiteSpace($Branch)) {
            throw "create requires -Project, -WorktreePath, -Task, and -Branch."
        }
        $registry = Read-Registry
        $projectRecord = Get-ProjectRecord -Registry $registry -Name $Project
        $resolvedBase = if ([string]::IsNullOrWhiteSpace($BaseRef)) {
            "$($projectRecord.remote)/$($projectRecord.mainBranch)"
        } else { $BaseRef }
        $baseline = (Invoke-Git -Path $projectRecord.canonicalPath -Arguments @(
            "rev-parse", "--verify", $resolvedBase)).Text
        if ($SeedBuild) {
            Assert-SeedSourceReady -ProjectRecord $projectRecord `
                -ExpectedCommit $baseline | Out-Null
        }
        Invoke-Git -Path $projectRecord.canonicalPath -Arguments @(
            "worktree", "add", (ConvertTo-NormalPath $WorktreePath), "-b", $Branch, $resolvedBase) | Out-Null
        $BaselineCommit = $baseline
        $registered = Register-WorktreeAction
        $seedResult = $null
        if ($SeedBuild) {
            $registry = Read-Registry
            $projectRecord = Get-ProjectRecord -Registry $registry -Name $Project
            $seedResult = Invoke-SeedBuild -ProjectRecord $projectRecord -TargetPath $WorktreePath
        }
        [pscustomobject]@{ registration = $registered; buildSeed = $seedResult }
    }
    "status" {
        $registry = Read-Registry
        Get-AuditData -Registry $registry -ProjectName $Project `
            -MeasureDisk:$IncludeDiskUsage -RefreshRemote:$Fetch
    }
    "audit" {
        $registry = Read-Registry
        $audit = Get-AuditData -Registry $registry -ProjectName $Project `
            -MeasureDisk:$true -RefreshRemote:$Fetch
        $reportDirectory = if ([string]::IsNullOrWhiteSpace($ReportPath)) {
            Join-Path $HOME ".codex/worktree-manager/reports"
        } else { ConvertTo-NormalPath $ReportPath }
        New-Item -ItemType Directory -Path $reportDirectory -Force | Out-Null
        $stamp = [DateTime]::UtcNow.ToString("yyyyMMdd-HHmmss")
        $markdownPath = Join-Path $reportDirectory "worktree-audit-$stamp.md"
        $jsonPath = Join-Path $reportDirectory "worktree-audit-$stamp.json"
        [System.IO.File]::WriteAllText(
            $markdownPath, (Convert-AuditToMarkdown $audit) + [Environment]::NewLine,
            [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText(
            $jsonPath, ($audit | ConvertTo-Json -Depth 10) + [Environment]::NewLine,
            [System.Text.UTF8Encoding]::new($false))
        [pscustomobject]@{ audit = $audit; markdownReport = $markdownPath; jsonReport = $jsonPath }
    }
    "can-clean" {
        if ([string]::IsNullOrWhiteSpace($WorktreePath)) { throw "-WorktreePath is required." }
        $registry = Read-Registry
        $projectRecord = Get-ProjectForWorktree -Registry $registry -Path $WorktreePath
        $live = @(Get-PorcelainWorktrees -Canonical $projectRecord.canonicalPath | Where-Object {
            Test-SamePath $_.path $WorktreePath
        })
        if ($live.Count -ne 1) { throw "Worktree is not present exactly once in Git metadata." }
        Get-WorktreeStatus -ProjectRecord $projectRecord -LiveWorktree $live[0] `
            -MeasureDisk:$IncludeDiskUsage
    }
    "seed-build" {
        if ([string]::IsNullOrWhiteSpace($WorktreePath)) { throw "-WorktreePath is required." }
        $registry = Read-Registry
        $projectRecord = if ([string]::IsNullOrWhiteSpace($Project)) {
            Get-ProjectForWorktree -Registry $registry -Path $WorktreePath
        } else { Get-ProjectRecord -Registry $registry -Name $Project }
        Invoke-SeedBuild -ProjectRecord $projectRecord -TargetPath $WorktreePath
    }
}

if ($Json) { $result | ConvertTo-Json -Depth 12 } else { $result }
