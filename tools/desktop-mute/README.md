# Desktop mute status (Windows)

Publish this desktop's **system-output** (speakers/headphones) mute state to a
dedicated `desktop-status` branch of this repo, so it can be checked remotely —
including by Claude on the web — while you're away from your desk.

## Why it works this way

Claude running on the web has no connection to your PC's audio hardware. It
*can* read this GitHub repo. So the desktop publishes its own mute state to the
repo on a schedule, and the remote reader just reads the published file. The
file carries a UTC timestamp, so a stale reading (PC asleep, off, or the task
stopped) is always detectable — you never get a false "it's muted."

## What gets installed

- **`Report-MuteStatus.ps1`** — reads the default playback device's mute state
  via the Windows Core Audio API (no external modules) and writes
  `mute-status.json`. With `-Commit`, it publishes that file to the status
  branch (amending a single commit, so history never grows).
- **`Install-MuteStatus.ps1`** — one-time setup: creates the status branch + a
  dedicated git worktree (so your normal working copy is never touched), seeds
  the first reading, and registers a Scheduled Task to refresh every 2 minutes.

## Setup (run once)

From PowerShell, in your local clone of this repo:

```powershell
cd path\to\overlays
powershell -ExecutionPolicy Bypass -File .\tools\desktop-mute\Install-MuteStatus.ps1
```

That's it. During setup you may get a one-time GitHub credential prompt on the
initial push — after that, Git Credential Manager caches it and the scheduled
pushes run unattended.

Requirements / notes:
- **Stay logged in.** Reading audio needs your Windows session, so the task
  runs "while logged in." A **locked screen is fine**; a full log-off is not.
- **HTTPS remote recommended** (credentials cached by Git Credential Manager).
  If you use an SSH remote, make sure your key has no passphrase or an agent is
  running, so unattended pushes can authenticate.

## The published file — `mute-status.json`

```json
{
  "muted": true,
  "volumePercent": 0,
  "target": "system-output",
  "machine": "QORE-DESKTOP",
  "checkedUtc": "2026-07-22T18:42:00Z",
  "ok": true,
  "error": null
}
```

## How to check it while you're away

Just ask Claude on the web, e.g. **"is my desktop muted?"** Claude reads
`mute-status.json` from the `desktop-status` branch and reports the state along
with how fresh the reading is. If the newest reading is older than a few
minutes, Claude will flag it as stale (likely PC asleep/off) instead of
trusting it.

You can also read it yourself any time at the raw file on the `desktop-status`
branch.

## Stop / remove

```powershell
Unregister-ScheduledTask -TaskName QoremTV-MuteStatus -Confirm:$false
git worktree remove ..\overlays-desktop-status
git branch -D desktop-status        # optional: also delete the local branch
```

## Tested behavior / limits

- Reports the **default playback device**. If you switch default output
  devices, it follows the new default automatically.
- `volumePercent` is the master output level (informational); `muted` is the
  authoritative flag.
- Reads system output only (per your setup). Microphone muting is a separate
  endpoint and isn't covered here.
