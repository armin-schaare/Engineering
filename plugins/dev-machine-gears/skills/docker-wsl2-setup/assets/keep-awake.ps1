<#
.SYNOPSIS
    Keeps Windows out of Modern Standby while a command runs, or for a fixed time.

.DESCRIPTION
    Under WSL2 networkingMode=mirrored, every entry into and exit from Modern
    Standby re-syncs the VM's mirrored network, and that drops every established
    TCP connection into it -- including connections to containers published on
    127.0.0.1. A long test suite against a containerized database then fails in
    scattered, non-repeating places: WSAECONNRESET (10054) on the Windows client,
    "unexpected EOF on client connection" in the server's log, and a different set
    of failing tests on every run.

    This holds a system-and-display-required power request for as long as the
    given command runs (or for -Minutes), then releases it. On a Modern Standby
    (S0 Low Power Idle) machine it is the display turning off that starts
    standby, so the display request is the one that matters; the system request
    covers machines that sleep without a display timeout.

    Connecting a power supply is the better fix where one is at hand: on battery,
    Windows also forces standby to protect the battery ("Austerity Battery Drain
    Budget Exceeded"), which no idle setting controls. Run
    scripts\check-host-connection-stability.ps1 from the skill to see which
    triggers apply to this machine.

.EXAMPLE
    keep-awake.ps1 cargo test --lib

    Everything is the command, passed through verbatim with its own flags. A
    leading `--` is accepted and dropped, so `keep-awake.ps1 -- cargo test` works
    too, whichever way the script is invoked.

.EXAMPLE
    keep-awake.ps1 -Minutes 60

    Hold the request for 60 minutes instead of wrapping a command. -Minutes is
    recognized only as the very first argument, so a wrapped command can never
    lose one of its own flags to it.

.NOTES
    No administrator privileges required.

    The request belongs to the thread that made it, so it is released when the
    command ends, when -Minutes elapses, on Ctrl+C, and when this process exits
    for any other reason. An interrupted run cannot leave the machine pinned
    awake.

    The wrapped command's exit code is passed through, so this can sit inside a
    `&&` chain or a CI gate without masking a failure.

    Part of the docker-wsl2-setup skill.
#>

# No param() block, deliberately. Declared parameters break the one thing this
# script has to do -- pass a command line through untouched:
#   - Windows PowerShell 5.1's -File mode does not honor `--` as the end of
#     parameters; it hands `--` to the binder, which rejects it as an empty,
#     ambiguous parameter name.
#   - A declared -Minutes would swallow a wrapped command's own abbreviations,
#     such as git's `-m`.
# So $args is split here by hand, and only a leading -Minutes is ours.
$Minutes = 0
$Command = @($args)
if ($Command.Count -ge 2 -and $Command[0] -eq '-Minutes') {
    $Minutes = [int]$Command[1]
    $Command = @($Command | Select-Object -Skip 2)
}
if ($Command.Count -gt 0 -and $Command[0] -eq '--') {
    $Command = @($Command | Select-Object -Skip 1)
}

# 'Continue', not 'Stop': the wrapped command may well be `docker`, whose tcp
# daemon prints a deprecation notice to stderr on every call.
$ErrorActionPreference = "Continue"

if ($Command.Count -eq 0 -and $Minutes -le 0) {
    Write-Host "Usage: keep-awake.ps1 <command> [args...]" -ForegroundColor Yellow
    Write-Host "       keep-awake.ps1 -Minutes <n>" -ForegroundColor Yellow
    exit 2
}

if (-not ('KeepAwake.Native' -as [type])) {
    Add-Type -Namespace KeepAwake -Name Native -MemberDefinition @'
[DllImport("kernel32.dll")]
public static extern uint SetThreadExecutionState(uint esFlags);
'@
}

# Decimal on purpose: Windows PowerShell 5.1 parses the literal 0x80000000 as a
# negative Int32, which then refuses to convert to UInt32.
$ES_CONTINUOUS       = [uint32]2147483648
$ES_SYSTEM_REQUIRED  = [uint32]1
$ES_DISPLAY_REQUIRED = [uint32]2

$flags = [uint32]($ES_CONTINUOUS -bor $ES_SYSTEM_REQUIRED -bor $ES_DISPLAY_REQUIRED)
if ([KeepAwake.Native]::SetThreadExecutionState($flags) -eq 0) {
    # Zero means the call failed. Say so loudly: running a long suite believing
    # the machine is protected when it is not is worse than not asking at all.
    Write-Host "keep-awake: SetThreadExecutionState failed -- the machine is NOT being kept awake." -ForegroundColor Red
    exit 3
}

$exitCode = 0
try {
    if ($Command.Count -gt 0) {
        Write-Host "keep-awake: holding the machine out of standby while '$($Command -join ' ')' runs" -ForegroundColor Gray
        # Index and re-wrap rather than `$exe, $rest = $Command`: with exactly
        # one argument after the executable, that destructuring leaves $rest a
        # scalar string, and splatting a string passes it one character at a
        # time -- `cargo build` would arrive as `cargo b u i l d`.
        $exe  = $Command[0]
        $rest = @($Command | Select-Object -Skip 1)
        & $exe @rest
        $exitCode = $LASTEXITCODE
    } else {
        Write-Host "keep-awake: holding the machine out of standby for $Minutes minute(s); Ctrl+C releases it early" -ForegroundColor Gray
        Start-Sleep -Seconds ($Minutes * 60)
    }
} finally {
    [void][KeepAwake.Native]::SetThreadExecutionState($ES_CONTINUOUS)
    Write-Host "keep-awake: released" -ForegroundColor Gray
}

exit $exitCode
