<#
.SYNOPSIS
    Reads the Windows default playback (system output) device mute state and
    writes it to a JSON status file. Optionally commits + pushes that file so a
    remote reader (e.g. Claude on the web) can query it while you're away.

.DESCRIPTION
    Uses the Windows Core Audio COM API (IAudioEndpointVolume.GetMute) directly,
    so there are no external PowerShell modules to install. Writes a small JSON
    document describing whether system output is muted, the volume level, the
    machine name, and a UTC timestamp. The timestamp lets any reader detect a
    stale reading (PC asleep / off / task stopped).

.PARAMETER OutFile
    Full path to the JSON status file to write.

.PARAMETER Commit
    If set, runs `git add / commit --amend / push --force-with-lease` in the
    directory that contains OutFile (which is expected to be a git worktree
    checked out to the status branch). Amending keeps the branch at a single
    ever-updating commit so history never bloats.

.PARAMETER Branch
    The status branch name to push (default: desktop-status).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File Report-MuteStatus.ps1 `
        -OutFile C:\overlays-status\mute-status.json -Commit
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$OutFile,

    [switch]$Commit,

    [string]$Branch = "desktop-status"
)

$ErrorActionPreference = "Stop"

# --- Self-contained Core Audio interop (no external modules) ----------------
$typeName = "DesktopMute.Audio"
if (-not ($typeName -as [type])) {
    $source = @"
using System;
using System.Runtime.InteropServices;

namespace DesktopMute {
    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator {
        int NotImpl1();
        int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice ppDevice);
    }

    [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice {
        int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams,
            [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
    }

    // Methods must appear in exact vtable order up to the ones we call (GetMute).
    [Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioEndpointVolume {
        int RegisterControlChangeNotify(IntPtr n);
        int UnregisterControlChangeNotify(IntPtr n);
        int GetChannelCount(out int c);
        int SetMasterVolumeLevel(float l, ref Guid e);
        int SetMasterVolumeLevelScalar(float l, ref Guid e);
        int GetMasterVolumeLevel(out float l);
        int GetMasterVolumeLevelScalar(out float l);
        int SetChannelVolumeLevel(uint n, float l, ref Guid e);
        int SetChannelVolumeLevelScalar(uint n, float l, ref Guid e);
        int GetChannelVolumeLevel(uint n, out float l);
        int GetChannelVolumeLevelScalar(uint n, out float l);
        int SetMute([MarshalAs(UnmanagedType.Bool)] bool m, ref Guid e);
        int GetMute([MarshalAs(UnmanagedType.Bool)] out bool m);
    }

    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    class MMDeviceEnumeratorComObject { }

    public class MuteResult {
        public bool Muted;
        public int VolumePercent;
    }

    public static class Audio {
        public static MuteResult Get() {
            var enumerator = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
            IMMDevice dev;
            // dataFlow: eRender = 0 (playback);  role: eConsole = 0
            Marshal.ThrowExceptionForHR(enumerator.GetDefaultAudioEndpoint(0, 0, out dev));
            Guid iid = typeof(IAudioEndpointVolume).GUID;
            object o;
            Marshal.ThrowExceptionForHR(dev.Activate(ref iid, 23, IntPtr.Zero, out o)); // CLSCTX_ALL
            var vol = (IAudioEndpointVolume)o;
            bool muted;
            Marshal.ThrowExceptionForHR(vol.GetMute(out muted));
            float scalar;
            Marshal.ThrowExceptionForHR(vol.GetMasterVolumeLevelScalar(out scalar));
            return new MuteResult { Muted = muted, VolumePercent = (int)Math.Round(scalar * 100) };
        }
    }
}
"@
    Add-Type -TypeDefinition $source -Language CSharp | Out-Null
}

# --- Read the mute state ----------------------------------------------------
$nowUtc = [DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ")
try {
    $result = [DesktopMute.Audio]::Get()
    $payload = [ordered]@{
        muted         = [bool]$result.Muted
        volumePercent = [int]$result.VolumePercent
        target        = "system-output"
        machine       = $env:COMPUTERNAME
        checkedUtc    = $nowUtc
        ok            = $true
        error         = $null
    }
}
catch {
    # Still publish something so the reader sees the failure rather than silence.
    $payload = [ordered]@{
        muted         = $null
        volumePercent = $null
        target        = "system-output"
        machine       = $env:COMPUTERNAME
        checkedUtc    = $nowUtc
        ok            = $false
        error         = $_.Exception.Message
    }
}

$json = $payload | ConvertTo-Json -Depth 4

# Write UTF-8 without BOM so GitHub renders it cleanly.
$dir = Split-Path -Parent $OutFile
if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
[System.IO.File]::WriteAllText($OutFile, $json)
Write-Output $json

# --- Publish to the status branch -------------------------------------------
if ($Commit) {
    Push-Location $dir
    try {
        $fileName = Split-Path -Leaf $OutFile
        & git add -- $fileName 2>&1 | Out-Null
        $msg = "status: system-output muted=$($payload.muted) @ $nowUtc"
        # Amend keeps the status branch at a single, ever-updating commit.
        & git commit --amend -m $msg -- $fileName 2>&1 | Out-Null
        & git push --force-with-lease origin $Branch 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            # Recover from a diverged lease (rare; single-writer) so next run succeeds.
            & git fetch origin $Branch 2>&1 | Out-Null
            & git reset --hard "origin/$Branch" 2>&1 | Out-Null
        }
    }
    finally {
        Pop-Location
    }
}
