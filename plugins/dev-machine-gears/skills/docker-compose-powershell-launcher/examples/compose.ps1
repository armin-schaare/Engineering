<#
.SYNOPSIS
    Docker Compose launcher for <project> on Windows — thin pass-through wrapper.
    Copy, rename to compose.ps1, and adapt the two marked spots for your project.

.DESCRIPTION
    Makes `docker compose` work from PowerShell against either Docker Desktop or a bare
    Docker CLI + WSL2 backend, then forwards ALL arguments to docker compose.

    On a bare WSL2 backend the Linux daemon cannot parse a Windows drive-letter path
    (W:\...) as a bind-mount source, so this script converts the project directory to its
    Linux form (/mnt/<drive>/...) and injects it via an environment variable that the
    compose file reads with a Linux-friendly default:

        volumes:
          - ${MYAPP_PROJECT_PATH:-.}:/app

    Docker Desktop translates Windows paths natively, so the variable is left unset there.
    Also works on macOS/Linux (`pwsh ./compose.ps1 up`), where no conversion is needed.

    With no arguments it defaults to `up -d` (detached) so a bare run returns to the prompt. For
    any `up` command it prints the stack's service URLs (see Show-AccessInfo) so you know where
    to reach the app — placed before the logs for a foreground `up`, after for detached `up -d`.

    For a launcher that does substantially more than wrap Compose (prerequisite checks,
    cloud login, file syncing, readiness waits, running a backend), use a descriptive name
    instead of compose.ps1 and add the readiness-detection patterns from SKILL.md (5-6).

.EXAMPLE
    .\compose.ps1                       # docker compose up -d (detached; the default)
    .\compose.ps1 up                    # foreground — start and follow the logs
    .\compose.ps1 up --build
    .\compose.ps1 --profile <name> up -d
    .\compose.ps1 down
    .\compose.ps1 logs -f <service>
#>

#Requires -Version 5.1

# 'Continue', not 'Stop' (Pitfall 7): a bare WSL2 daemon exposed over tcp://...:2375 prints
# a "[DEPRECATION NOTICE]" to stderr on every command; under 'Stop' the 2>&1-captured stderr
# below would be promoted to a terminating error. `throw` still terminates under 'Continue'.
$ErrorActionPreference = 'Continue'

# ADAPT (1/2): the environment variable your docker-compose.yml reads for the bind-mount
# source, e.g. volumes: [ "${MYAPP_PROJECT_PATH:-.}:/app" ].
$ProjectPathVar = 'MYAPP_PROJECT_PATH'

# ADAPT (2/2): your stack's service URLs and handy commands. Shown only for `up` (section 5).
# Print the IPv4 literal, not the name `localhost` (Pitfall 10). A browser would be fine with
# either, but these lines get copied into .env files, healthchecks and test configs, where a
# sequential dialer pays ~21 s per connection on the name against a WSL2-published port.
function Show-AccessInfo {
    Write-Host ''
    Write-Host '<project> - service URLs:' -ForegroundColor Green
    Write-Host '  App:   http://127.0.0.1:<port>'
    # Write-Host '  DB:    127.0.0.1:<port>'
    Write-Host ''
    Write-Host 'Useful commands:'
    Write-Host '  Run in foreground:  .\compose.ps1 up'
    Write-Host '  Follow logs:        .\compose.ps1 logs -f <service>'
    Write-Host '  Restart a service:  .\compose.ps1 restart <service>'
    Write-Host '  Stop:               .\compose.ps1 down'
    Write-Host '  Stop + reset data:  .\compose.ps1 down -v   (drops the volumes)'
    Write-Host ''
}

# Anchor to this script's directory so Docker Compose resolves the compose file and relative
# paths from here, regardless of where the script was invoked from.
Push-Location $PSScriptRoot

try {
    # OS detection WITHOUT assigning to the read-only automatic $IsWindows (Pitfall 8).
    $onWindows = if (Test-Path Variable:IsWindows) { $IsWindows } else { $env:OS -eq 'Windows_NT' }

    # 1. Check Docker is running AND detect the backend type.
    $dockerInfoOutput = docker info 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
        throw "Docker is not running or unreachable. Start the Docker daemon (or your WSL2 distro) first."
    }
    # Docker Desktop translates Windows paths natively; bare WSL2's Linux daemon does not.
    $isDockerDesktop = $dockerInfoOutput -match 'Docker Desktop'

    # 2. Bare WSL2: convert W:\path -> /mnt/<drive>/path and inject via the compose env var.
    if ($onWindows -and -not $isDockerDesktop) {
        if ($PSScriptRoot -match '^([A-Za-z]):\\(.*)') {
            $linuxPath = '/mnt/' + $matches[1].ToLower() + '/' + $matches[2].Replace('\', '/')
            Set-Item "Env:$ProjectPathVar" $linuxPath
            Write-Host "Bare WSL2 backend detected - bind-mount source: $linuxPath"
        }
    }
    # Docker Desktop / macOS / Linux: leave the variable unset so the `.` default applies.

    # 3. Select the Docker Compose command. Prefer the `docker compose` v2 plugin (the canonical
    #    form on modern setups; Compose v1 is EOL since 2023 and a standalone docker-compose
    #    binary today is itself v2). Fall back to a standalone docker-compose only if the plugin
    #    is unavailable. Run the probe BEFORE the if/elseif: PowerShell forbids statements (;)
    #    inside an expression, so `if ((docker help compose 2>&1 | Out-Null; $LASTEXITCODE -eq 0))`
    #    is a parser error (Pitfall 5).
    docker help compose 2>&1 | Out-Null
    $composePlugin = ($LASTEXITCODE -eq 0)

    if ($composePlugin) {
        $dc = { docker compose @args }
        Write-Host "Using docker compose (v2 plugin)"
    } elseif (Get-Command 'docker-compose' -ErrorAction SilentlyContinue) {
        $dc = { docker-compose @args }
        Write-Host "Using standalone docker-compose"
    } else {
        throw "Docker Compose is not installed (neither the 'docker compose' plugin nor a docker-compose binary was found)."
    }

    # 4. Forward all arguments to Docker Compose (default to `up -d` when none are given, so a
    #    bare `.\compose.ps1` starts detached and leaves the service URLs on screen).
    #    The [string[]] cast is required (Pitfall 9): an `if` expression unwraps a single-element
    #    result to a scalar string, and splatting a *string* with @composeArgs enumerates it
    #    char-by-char (e.g. a lone `down` arg -> `... d o w n`). The cast keeps it an array.
    [string[]]$composeArgs = if ($args.Count -gt 0) { $args } else { 'up', '-d' }
    $isUp       = $composeArgs -contains 'up'
    $isDetached = ($composeArgs -contains '-d') -or ($composeArgs -contains '--detach')

    # 5. Show access info ONLY for `up`, keeping the "Running:" line directly above the live
    #    docker output in both modes. A foreground `up` blocks attached to the logs until Ctrl-C
    #    (there is no "after"), so print the access info before the "Running:" line. A detached
    #    `up -d` returns immediately, so print it after the command — keeping the URLs the last
    #    thing on screen rather than scrolled away by 'Container ... Started' lines.
    if ($isUp -and -not $isDetached) { Show-AccessInfo }

    Write-Host "Running: docker compose $($composeArgs -join ' ')"
    Write-Host ""
    & $dc @composeArgs
    $exitCode = $LASTEXITCODE

    if ($isUp -and $isDetached -and $exitCode -eq 0) { Show-AccessInfo }
    exit $exitCode

} catch {
    Write-Error $_
    exit 1
} finally {
    Pop-Location  # always restores the caller's directory, even on error
}
