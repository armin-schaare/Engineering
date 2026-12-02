<#
.SYNOPSIS
    Detects host conditions that silently reset connections into a WSL2 VM running
    in mirrored networking mode, and says what to do about each one.

.DESCRIPTION
    Under networkingMode=mirrored, the VM mirrors the host's network adapters.
    Every host power or adapter transition -- entering or leaving Modern Standby,
    a network adapter dropping or regaining its link -- re-syncs that mirrored
    network, and the re-sync drops every established TCP connection into the VM.
    Nothing crashes and nothing restarts, so it does not look like a network
    fault. It looks like flaky tests: a long suite against a containerized
    database fails in scattered places with WSAECONNRESET (10054) on the client
    and "unexpected EOF on client connection" in the server's log, and a
    different set of tests fails on every run.

    This script looks for the triggers and reports each one with its remedy:

      - Running on battery: Windows enters standby far sooner on battery than on
        AC, and additionally forces it to protect the battery ("Austerity Battery
        Drain Budget Exceeded"), which no idle setting controls. Remedy: connect
        the power supply.
      - Recent Modern Standby entries: the direct cause. Remedy, where a power
        supply is not at hand: run long work under keep-awake.ps1.
      - An enabled wired adapter with no cable in it: power-saving features make
        an unplugged NIC cycle its link, and each cycle is another re-sync.
        Remedy: disable the adapter while it is unused.

    Do not answer any of this by switching WSL back to NAT mode. That removes the
    amplifier but loses what mirrored mode exists for -- the NAT relay drops
    Docker's attach stream -- and brings back the per-boot NAT IP.

.PARAMETER Days
    How far back to read the System event log for evidence. Defaults to 7.

.NOTES
    No administrator privileges required. Read-only: it changes nothing.
    Every value is read in a locale-independent form (adapter media types, driver
    registry keywords, raw power-setting indices, event IDs), because the
    human-readable output of powercfg and the adapter tools is translated.

    Exit code is 0 when no risk factor is found and 1 when at least one is, so it
    can gate a script -- though every finding is advice, not a broken setup.

    Part of the docker-wsl2-setup skill.
#>

param(
    [int]$Days = 7
)

$ErrorActionPreference = "Continue"

$since    = (Get-Date).AddDays(-$Days)
$findings = 0
$advice   = New-Object System.Collections.Generic.List[string]

function Format-Idle([long]$seconds) {
    if ($seconds -le 0)        { return "never" }
    if ($seconds % 60 -eq 0)   { return "$($seconds / 60) min" }
    return "$seconds s"
}

# powercfg translates its labels, but prints the current AC and DC indices as the
# last two hex values of a single-setting query, in that order, in every locale.
function Get-IdleTimeout([string]$subgroup, [string]$setting) {
    $hex = [regex]::Matches((powercfg /query SCHEME_CURRENT $subgroup $setting | Out-String), '0x[0-9a-fA-F]{8}')
    if ($hex.Count -lt 2) { return $null }
    [pscustomobject]@{
        AC = [Convert]::ToInt64($hex[$hex.Count - 2].Value, 16)
        DC = [Convert]::ToInt64($hex[$hex.Count - 1].Value, 16)
    }
}

# The reason sits on the message's last line as "<label>: <reason>." -- the label
# is translated, the reason is not, so take whatever follows the final colon.
function Get-StandbyReason($event) {
    $line = $event.Message -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1
    if ($line -match ':\s*(.+?)\.?\s*$') { return $Matches[1] }
    return "reason code $($event.Properties[0].Value)"
}

Write-Host "Checking for host conditions that reset connections into WSL2..." -ForegroundColor Yellow
Write-Host "  evidence window: last $Days day(s)" -ForegroundColor Gray
Write-Host ""

# --- 1. Networking mode -------------------------------------------------------
$wslConfig = Join-Path $env:USERPROFILE ".wslconfig"
$mode = "nat"
if ((Test-Path $wslConfig) -and ((Get-Content $wslConfig -Raw) -match '(?im)^\s*networkingMode\s*=\s*(\S+)')) {
    $mode = $Matches[1].ToLower()
}
if ($mode -ne "mirrored") {
    Write-Host "  SKIPPED  networkingMode is '$mode', not mirrored -- this check targets mirrored mode" -ForegroundColor Yellow
    exit 0
}
Write-Host "  OK       networkingMode=mirrored" -ForegroundColor Green

# --- 2. Power source and idle timeouts ----------------------------------------
Add-Type -AssemblyName System.Windows.Forms
$power      = [System.Windows.Forms.SystemInformation]::PowerStatus
$hasBattery = $power.BatteryChargeStatus -ne [System.Windows.Forms.BatteryChargeStatus]::NoSystemBattery
$onBattery  = $hasBattery -and $power.PowerLineStatus -eq [System.Windows.Forms.PowerLineStatus]::Offline
$standbyIdle = Get-IdleTimeout "SUB_SLEEP" "STANDBYIDLE"
$displayIdle = Get-IdleTimeout "SUB_VIDEO" "VIDEOIDLE"

$timeouts = ""
if ($standbyIdle) {
    $timeouts = "standby after $(Format-Idle $standbyIdle.DC) idle on battery, $(Format-Idle $standbyIdle.AC) on AC"
    if ($displayIdle) {
        $timeouts += "; display off after $(Format-Idle $displayIdle.DC) / $(Format-Idle $displayIdle.AC)"
    }
}

# --- 3. Modern Standby entries (event 506: "entering Modern Standby") ---------
$standby = @(Get-WinEvent -FilterHashtable @{
    LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 506; StartTime = $since
} -ErrorAction SilentlyContinue)
$austerity = @($standby | Where-Object {
    $_.Properties[0].Value -eq 55 -or (Get-StandbyReason $_) -match 'Austerity'
})

# --- 4. Mirrored-network re-syncs (vSwitch "NIC connect") ---------------------
$resyncs = @(Get-WinEvent -FilterHashtable @{
    LogName = 'System'; ProviderName = 'Microsoft-Windows-Hyper-V-VmSwitch'; Id = 291; StartTime = $since
} -ErrorAction SilentlyContinue).Count

# --- Report: power ------------------------------------------------------------
if ($onBattery) {
    $findings++
    Write-Host "  RISK     running on battery ($([math]::Round($power.BatteryLifePercent * 100))% charge)" -ForegroundColor Red
    if ($timeouts) { Write-Host "           power plan: $timeouts" -ForegroundColor Gray }
    $line = "Connect the power supply."
    if ($standbyIdle -and $standbyIdle.AC -ne $standbyIdle.DC) {
        $line += " This power plan enters standby after $(Format-Idle $standbyIdle.DC) idle on battery but $(Format-Idle $standbyIdle.AC) on AC."
    }
    if ($austerity.Count -gt 0) {
        $line += " $($austerity.Count) of the $($standby.Count) recent standby entries were 'Austerity Battery Drain Budget Exceeded', which Windows only forces on battery and which no idle setting prevents."
    }
    $advice.Add($line)
} elseif ($hasBattery) {
    Write-Host "  OK       on AC power" -ForegroundColor Green
    if ($timeouts) { Write-Host "           power plan: $timeouts" -ForegroundColor Gray }
} else {
    Write-Host "  OK       no battery (desktop)" -ForegroundColor Green
}

# --- Report: standby ----------------------------------------------------------
if ($standby.Count -gt 0) {
    $findings++
    Write-Host "  RISK     $($standby.Count) Modern Standby entr$(if ($standby.Count -eq 1) {'y'} else {'ies'}) in the last $Days day(s), each dropping open connections into WSL2" -ForegroundColor Red
    $standby | Group-Object { Get-StandbyReason $_ } | Sort-Object Count -Descending | ForEach-Object {
        Write-Host ("           {0,4} x {1}" -f $_.Count, $_.Name) -ForegroundColor Gray
    }
    $keepAwake = Join-Path $env:USERPROFILE ".docker\keep-awake.ps1"
    if (-not (Test-Path $keepAwake)) {
        $keepAwake = (Resolve-Path (Join-Path $PSScriptRoot "..\assets\keep-awake.ps1")).Path
    }
    $advice.Add("Run long work -- test suites, builds, migrations against a container -- under keep-awake, which holds the machine out of standby only while the command runs:`n       powershell -ExecutionPolicy Bypass -File `"$keepAwake`" cargo test")
} else {
    Write-Host "  OK       no Modern Standby entries in the last $Days day(s)" -ForegroundColor Green
}
if ($resyncs -gt 0) {
    Write-Host "           $resyncs mirrored-network re-sync(s) logged by the Hyper-V vSwitch in the same window" -ForegroundColor Gray
}

# --- 5. Enabled wired adapters with no cable ----------------------------------
# PhysicalMediaType is not translated; 802.3 is wired Ethernet. -Physical keeps
# VPN and Hyper-V virtual adapters out of it.
$powerSaving = @('EEELinkAdvertisement', 'EEE', '*EEE', 'EnableK1', 'ULPMode',
                 'ReduceSpeedOnPowerDown', 'EnableGreenEthernet', 'GigaLite', 'PowerSavingMode')
$idleWired = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object {
    $_.PhysicalMediaType -eq '802.3' -and $_.Status -eq 'Disconnected' -and $_.AdminStatus -eq 'Up'
})
foreach ($nic in $idleWired) {
    $findings++
    Write-Host "  RISK     '$($nic.Name)' ($($nic.InterfaceDescription)) is enabled but has no link" -ForegroundColor Red
    $saving = @(Get-NetAdapterAdvancedProperty -Name $nic.Name -ErrorAction SilentlyContinue | Where-Object {
        $powerSaving -contains $_.RegistryKeyword -and "$($_.RegistryValue)" -notmatch '^\{?0\}?$'
    })
    if ($saving.Count -gt 0) {
        Write-Host "           power saving that cycles an idle link: $(($saving | ForEach-Object { $_.DisplayName }) -join ', ')" -ForegroundColor Gray
    }
    $advice.Add("Disable '$($nic.Name)' while no cable is plugged in -- it carries no traffic, and every link transition is another re-sync. From an Administrator PowerShell:`n       Disable-NetAdapter -Name '$($nic.Name)' -Confirm:`$false`n     Re-enable it before plugging a cable in: Enable-NetAdapter -Name '$($nic.Name)'")
}
if ($idleWired.Count -eq 0) {
    Write-Host "  OK       no enabled wired adapter without a link" -ForegroundColor Green
}

# --- Summary ------------------------------------------------------------------
Write-Host ""
if ($findings -eq 0) {
    Write-Host "No host condition found that resets connections into WSL2." -ForegroundColor Green
    exit 0
}

Write-Host "$findings risk factor(s) found. What to do, most effective first:" -ForegroundColor Yellow
for ($i = 0; $i -lt $advice.Count; $i++) {
    Write-Host ""
    Write-Host "  $($i + 1). $($advice[$i])" -ForegroundColor Yellow
}
Write-Host ""
Write-Host "Do not switch WSL to NAT mode to avoid this: it loses Docker's attach stream and brings back the per-boot NAT IP." -ForegroundColor Gray
Write-Host "To confirm a failure was this: client WSAECONNRESET (10054) + server 'unexpected EOF on client connection', clustered within seconds of a standby entry." -ForegroundColor Gray
exit 1
