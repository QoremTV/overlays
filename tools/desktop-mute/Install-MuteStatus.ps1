<#
.SYNOPSIS
    One-time setup for publishing this desktop's system-output mute state to a
    dedicated "desktop-status" branch of this repo, on a schedule.

.DESCRIPTION
    - Creates (if needed) an orphan-ish status branch and a separate git
      worktree so status commits never touch your normal working copy.
    - Seeds the first mute-status.json and pushes it (this initial push also
      lets Git Credential Manager cache your credentials for the scheduled
      pushes that follow).
    - Registers a Scheduled Task that runs every 2 minutes while you are logged
      in, refreshing the status file.

    Run this once, from PowerShell, in your clone of the repo. It is idempotent
    - re-running it just refreshes the setup.

.PARAMETER RepoPath
    Path to your local clone of the overlays repo. Defaults to the repo that
    contains this script.

.PARAMETER WorktreePath
    Where to place the dedicated status worktree. Defaults to a sibling folder
    "<repo>-desktop-status".

.PARAMETER IntervalMinutes
    How often to refresh the status (default 2).

.PARAMETER Branch
    Status branch name (default: desktop-status).
#>
[CmdletBinding()]
param(
    [string]$RepoPath = (Split-Path -Parent (Split-Path -Parent $PSCommandPath)),
    [string]$WorktreePath,
    [int]$IntervalMinutes = 2,
    [string]$Branch = "desktop-status",
    [string]$TaskName = "QoremTV-MuteStatus"
)

$ErrorActionPreference = "Stop"

$RepoPath = (Resolve-Path $RepoPath).Path
if (-not $WorktreePath) {
    $WorktreePath = Join-Path (Split-Path -Parent $RepoPath) ((Split-Path -Leaf $RepoPath) + "-desktop-status")
}
$reporter = Join-Path $RepoPath "tools\desktop-mute\Report-MuteStatus.ps1"
if (-not (Test-Path $reporter)) { throw "Reporter script not found at $reporter" }

Write-Host "Repo:      $RepoPath"
Write-Host "Worktree:  $WorktreePath"
Write-Host "Branch:    $Branch"
Write-Host "Interval:  every $IntervalMinutes min"
Write-Host ""

Push-Location $RepoPath
try {
    # 1. Ensure the status branch exists locally and on origin.
    $branchExists = (& git branch --list $Branch)
    if (-not $branchExists) {
        Write-Host "Creating status branch '$Branch'..."
        & git branch $Branch
    }

    # 2. Ensure a dedicated worktree checked out to the status branch.
    if (-not (Test-Path (Join-Path $WorktreePath ".git"))) {
        Write-Host "Adding worktree at $WorktreePath..."
        & git worktree add $WorktreePath $Branch
    }
}
finally {
    Pop-Location
}

$outFile = Join-Path $WorktreePath "mute-status.json"

# 3. Seed the first reading and push it (caches git credentials for later).
Write-Host "Seeding first reading + initial push..."
& powershell -NoProfile -ExecutionPolicy Bypass -File $reporter -OutFile $outFile -Commit -Branch $Branch

# Make sure the branch is on origin (initial creation).
Push-Location $WorktreePath
try {
    & git push -u origin $Branch 2>&1 | Out-Null
}
finally {
    Pop-Location
}

# 4. Register the scheduled task (every N minutes, while logged in).
Write-Host "Registering scheduled task '$TaskName'..."
$arg = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$reporter`" -OutFile `"$outFile`" -Commit -Branch $Branch"
$action  = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $arg
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) `
    -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes) `
    -RepetitionDuration (New-TimeSpan -Days 3650)
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 3)

Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
    -Description "Publish system-output mute state to the $Branch branch." `
    -User $env:USERNAME -RunLevel Limited | Out-Null

Write-Host ""
Write-Host "Done. Mute status will refresh every $IntervalMinutes minutes on branch '$Branch'." -ForegroundColor Green
Write-Host "To stop later:  Unregister-ScheduledTask -TaskName $TaskName -Confirm:`$false"
Write-Host "To remove worktree:  git worktree remove `"$WorktreePath`""
