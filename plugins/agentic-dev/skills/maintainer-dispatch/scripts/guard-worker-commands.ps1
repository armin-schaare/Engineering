#!/usr/bin/env pwsh
<#
.SYNOPSIS
PreToolUse hook: let through only the git/forge commands a dispatch session needs.

.DESCRIPTION
Reads the hook payload from stdin (JSON with tool_name and tool_input.command), and
exits 2 — which blocks the tool call and feeds the message back to the agent — unless
every git, glab and gh invocation in the command is on the allowlist below. These are
structural controls: they hold for a worker that has talked itself into a shortcut, which
an instruction in the brief does not.

An allowlist, not a denylist. A denylist has to enumerate every spelling of a dangerous
command — quoted flags, abbreviated long options, `-df` for `-D`, `--git-dir` for `-C` —
and each review found the next one. Here a form nobody listed is refused: it fails
closed, and a legitimate command a worker needs is added to the allowlist on purpose. The
allowlist covers flags too: a "read-only" subcommand still has flags that write files or
run programs (`diff --output`, `grep -O`, `fetch --upload-pack`), so each one names its own.
Commands that are not git, glab or gh (builds, tests, linters) are not judged.

How a command is read: message and body arguments are blanked (so a commit message that
mentions `push --force` is not taken for one), quote characters are removed (the shell
strips them before git parses its arguments), and the text is split at every command
boundary — `;`, `&&`, `||`, `|`, `&`, parentheses, braces, backticks, newlines. Every
occurrence of the word git/glab/gh then starts an invocation that must pass on its own,
so a call inside `$(…)`, `sh -c '…'`, `eval` or `iex` is judged like any other. The text
is read a second time with backslashes and backticks removed, so `g\it` is still git, and
a call behind a wrapper that appends unseen arguments (`xargs`, `find -exec`) is refused.

Still a backstop, not the boundary: a command assembled at run time (`$g = 'gi' + 't'`) or
a script that calls git itself is out of sight. Protect the base branches on the forge —
no force-push, merge only through a reviewed MR, signed commits required — so the hook is
never the only control.

Wire it in .claude/settings.local.json — see ../templates/hooks.json.
#>
$ErrorActionPreference = 'Continue'

$raw = [Console]::In.ReadToEnd()
if (-not $raw) { exit 0 }
try { $payload = $raw | ConvertFrom-Json } catch { exit 0 }

if ($payload.tool_name -notin @('Bash', 'PowerShell')) { exit 0 }
$cmd = [string]$payload.tool_input.command
if (-not $cmd) { exit 0 }

function Block([string]$why) {
    [Console]::Error.WriteLine("BLOCKED by maintainer guard: $why. Command: $cmd")
    exit 2
}

# --- environment and configuration side doors -------------------------------------------
# Checked on the raw text: these change what an allowed git command does.
if ($cmd -match '\bGIT_[A-Z_]+\s*=|\$env:GIT_') { Block 'no GIT_* environment overrides (config, git dir, work tree)' }
if ($cmd -match 'core\.hooksPath|\bHUSKY\s*=|\$env:HUSKY') { Block 'hooks are not bypassed' }
# Forge overrides send an allowed glab or gh call to another repository, host or config. They
# are set in many spellings (`X=`, `export`, `Set-Item Env:`, `[Environment]::Set…`), so any
# mention of such a variable or of the Env: drive refuses the whole forge call. Both the name and
# the tool are matched with quotes, backslashes and backticks removed too, since the shell joins
# `G"H_REPO"` and `g\h` back into GH_REPO and gh.
foreach ($form in @($cmd, ($cmd -replace '["''\\`]', ''))) {
    if ($form -match '\b(GH|GL|GLAB|GITLAB|GITHUB)_\w+|\bXDG_CONFIG_HOME\b|\bEnv:|SetEnvironmentVariable' -and $form -match '(?<![\w.-])(glab|gh)(?![\w-])') {
        Block 'no GH_*, GL_*, GLAB_*, GITLAB_*, GITHUB_* or XDG_CONFIG_HOME variables and no Env: changes in a command with a forge call (repository, host, token, config)'
    }
    # Any expansion can build a name the readings above never see (`$'\x47H_REPO'`, `${v}_REPO`,
    # `$(echo G)H_REPO`), so a forge call may not share a command with one. Only PowerShell's
    # `2>$null` redirection is exempt: elsewhere `$null` may be a bash variable named null.
    if (($form -replace '\d?>\s*\$null\b', '') -match '\$' -and $form -match '(?<![\w.-])(glab|gh)(?![\w-])') {
        Block 'no $ expansion in a command with a forge call; run the forge call on its own with literal arguments'
    }
}
if ($cmd -match '\b(Set-Alias|New-Alias|alias|doskey)\b' -and $cmd -match '(?<![\w.-])(git|glab|gh)(?![\w-])') {
    Block 'git, glab and gh are not aliased'
}

# --- normalize ----------------------------------------------------------------------------
# Blank message/body values, so prose is not read as arguments — but only where they belong
# to a git commit or a glab/gh call in the same segment. A bare `-…m "…"` rule would also
# blank the payload of `pwsh -Comm "git push -f"` (PowerShell accepts the abbreviation).
# Only *inert* values are blanked: single-quoted ones, and double-quoted ones without `$`,
# a backtick or a backslash. The shell still expands `$(…)` inside double quotes, so
# `git commit -m "$(git push -f …)"` keeps its message and the push inside is judged.
$inSegment = '[^;&|\r\n(){}`$]*?'
$inert = '("[^"$`\\]*"|''[^'']*'')'
$text = $cmd -replace ('(\bgit(?:\.exe)?\s+commit\b' + $inSegment + '\s(?:-[a-zA-Z]*m\s*|--message(?:=|\s+)))' + $inert), '$1__TEXT__'
# Each pass blanks one value per call, so repeat until a call's prose values are all blank.
do {
    $previous = $text
    $text = $text -replace ('(\b(?:glab|gh)(?:\.exe)?\s' + $inSegment + '--(?:title|body|description|comment|message|milestone|label|unlabel|add-label|remove-label)(?:=|\s+))' + $inert), '$1__TEXT__'
} while ($text -cne $previous)
# A quoted header value is one argument to the shell; keep it one token once quotes go,
# so `-H "Content-Type: application/json"` cannot be read as a header plus an endpoint.
$text = [regex]::Replace($text, '((?:^|\s)(?:-H|--header)(?:=|\s+))("[^"]*"|''[^'']*'')', { param($m) $m.Groups[1].Value + ($m.Groups[2].Value -replace '\s+', '') })
# Test-ForgeFlags pairs flags with values word by word, after the quotes are gone. Whatever the
# shell keeps as one word but this reading splits, or the reverse, shifts that pairing and hides
# a flag behind a value: a quoted separator or space, an empty value, an escaped space, an
# expansion. Prose values are blanked above, so only such forms are refused.
if (($text -replace '["''\\`]', '') -match '(?<![\w.-])(glab(\.exe)?\s+(mr\s+(update|create|note)|issue\s+(update|note))|gh(\.exe)?\s+(pr\s+(edit|create|comment)|issue\s+(edit|comment)))(?![\w-])') {
    $unplain = [regex]::Matches($text, '"[^"]*"|''[^'']*''') | Where-Object { $_.Value.Substring(1, $_.Length - 2) -notmatch '^[\w./:\\~,-]+$' }
    # Outside quotes the shell also escapes (`x\;` is one word here, two segments to the guard),
    # expands braces (`{,--draft}`) and globs (`*` can match a file named `--draft`), and
    # PowerShell turns `x,--draft` into two arguments and `@x` into a splat.
    $unquoted = $text -replace '"[^"]*"|''[^'']*''', ''
    if ($unplain -or $text -match '\$' -or $unquoted -match '[\\`{}*?\[\],@()]') {
        Block 'creating, updating or commenting on an MR or issue takes plain values: literal prose in quotes after a long flag, an unquoted or plainly quoted file path, no shell expansion, and no other command in the same call'
    }
}
$text = $text -replace '["'']', ''

# The same text is read in two ways, and a command is blocked if either reading blocks it:
# with backticks as command boundaries (bash command substitution), and with backslashes and
# backticks removed as escapes (`g\it` in bash and ``g`it`` in PowerShell both run git).
$readings = @($text, ($text -replace '[\\`]', ''))

$BaseBranches = '^(develop|main|master|staging)$'

function Remove-Redirections([string[]]$a) {
    # Output redirections belong to the shell, not to the tool: drop them and their targets,
    # so `git push -u origin feat/x 2>&1` (split at `&` into `… 2>`) is not read as a refspec,
    # nor `glab api <endpoint> 2>/dev/null` as a second endpoint.
    $kept = @()
    for ($k = 0; $k -lt $a.Count; $k++) {
        if ($a[$k] -match '^[\d*]?>>?&?\d?$') {
            if ($a[$k] -notmatch '&' -and $k + 1 -lt $a.Count) { $k++ }   # `2> file`: skip the target too
            continue
        }
        if ($a[$k] -match '^[\d*]?>>?\S+$') { continue }   # `2>/dev/null`, `2>$null`
        $kept += $a[$k]
    }
    return , $kept
}

function Test-Git([string[]]$a) {
    $a = Remove-Redirections $a

    # Global options before the subcommand change where or how git acts: only --no-pager.
    $i = 0
    while ($i -lt $a.Count -and $a[$i] -like '-*') {
        if ($a[$i] -cnotin @('--no-pager', '-P')) { return "git global option $($a[$i]) (e.g. -C, -c, --git-dir) is not allowed" }
        $i++
    }
    if ($i -ge $a.Count) { return $null }   # bare `git`: prints help
    $sub = $a[$i]; $rest = @($a | Select-Object -Skip ($i + 1))
    # Flags compare case-sensitively: git's -D is not -d.
    $flags = @($rest | Where-Object { $_ -like '-*' })
    $pos = @($rest | Where-Object { $_ -notlike '-*' })

    # Even "read-only" subcommands take flags that write files or run programs
    # (`diff --output=…`, `grep -O<cmd>`, `fetch --upload-pack=<cmd>`, `--ext-diff`,
    # `--textconv`), so each one lists the flags it may use. Values passed as a separate
    # token (`-n 5`, `-L 10,20`) are positionals and pass.
    $logFlags = '--oneline|--graph|--decorate(=\w+)?|--no-decorate|--all|--stat|--shortstat|--numstat|--name-only|--name-status|' +
        '-p|--patch|--no-patch|-s|--show-signature|--no-merges|--merges|--first-parent|--reverse|--abbrev-commit|--no-abbrev-commit|' +
        '--format=.*|--pretty(=.*)?|--date=.*|--since=.*|--until=.*|--after=.*|--before=.*|--author=.*|--committer=.*|--grep=.*|' +
        '-n|--max-count=\d+|-\d+|--skip=\d+|--left-right|--cherry-pick|--cherry-mark|--boundary|--follow|-M|-C|--no-renames|' +
        '--color=(never|always|auto)|--no-color|--word-diff(=\w+)?|-U\d+|--unified=\d+|--diff-filter=\w+|--merge-base|' +
        '--cached|--staged|--check|--quiet|--exit-code|--no-ext-diff|--no-textconv|--ignore-all-space|-w|--ignore-space-change|-b|' +
        '--ignore-cr-at-eol|--ignore-space-at-eol|--ignore-blank-lines|' +
        '--relative|--full-index|--binary|-z|--no-prefix|-L|--raw|--summary|--dirstat(=.*)?|--minimal|--patience|--histogram|-r|-t|--root'
    $flagAllow = @{
        'status'        = '-s|--short|-b|--branch|--porcelain(=v[12])?|-u\w*|--untracked-files(=\w+)?|--ignored(=\w+)?|-z|--ahead-behind|--no-ahead-behind|-v|--verbose|-sb|-bs'
        'log'           = $logFlags
        'diff'          = $logFlags
        'show'          = $logFlags
        'reflog'        = $logFlags
        'shortlog'      = '-s|--summary|-n|--numbered|-e|--email|-sn|-ns|-sne|--all|--no-merges|--since=.*|--until=.*'
        'rev-list'      = $logFlags + '|--count|--objects'
        'rev-parse'     = '--show-toplevel|--show-prefix|--show-cdup|--git-dir|--git-common-dir|--absolute-git-dir|--is-inside-work-tree|' +
                          '--is-bare-repository|--abbrev-ref(=\w+)?|--symbolic-full-name|--verify|--short(=\d+)?|-q|--quiet|--default|--sq|--symbolic'
        'ls-files'      = '-o|--others|-m|--modified|-d|--deleted|-c|--cached|-s|--stage|-u|--unmerged|-i|--ignored|--exclude-standard|' +
                          '--error-unmatch|--eol|-z|--full-name|--directory|--no-empty-directory|-t|-v'
        'ls-tree'       = '-r|-t|-d|-l|--long|-z|--name-only|--name-status|--full-name|--full-tree|--abbrev(=\d+)?|--format=.*'
        'cat-file'      = '-t|-s|-p|-e|--batch-check(=.*)?|--batch(=.*)?'
        'blame'         = '-L|-w|-M|-C|-e|-s|-l|-t|-n|--porcelain|--line-porcelain|--show-email|--date=.*|--root|-L\d.*'
        'grep'          = '-n|--line-number|-i|--ignore-case|-l|--files-with-matches|-L|--files-without-match|-w|--word-regexp|-v|--invert-match|' +
                          '-e|-E|--extended-regexp|-F|--fixed-strings|-P|--perl-regexp|-c|--count|-h|-H|--cached|-I|-q|--quiet|-o|--only-matching|' +
                          '-A\d*|-B\d*|-C\d*|--context=\d+|--break|--heading|-r|--recursive|--untracked|--no-index|--exclude-standard|-[nilwvcEFIhHoq]+'
        'merge-base'    = '--is-ancestor|--all|-a|--fork-point|--octopus|--independent'
        'merge-tree'    = '--write-tree|--name-only|--messages|--no-messages|-z|--merge-base=.*|--allow-unrelated-histories'
        'describe'      = '--tags|--all|--always|--long|--dirty(=.*)?|--abbrev=\d+|--exact-match|--first-parent|--contains|--match=.*|--exclude=.*'
        'for-each-ref'  = '--format=.*|--sort=.*|--count=\d+|--contains(=.*)?|--no-contains(=.*)?|--merged(=.*)?|--no-merged(=.*)?|--points-at=.*'
        'show-ref'      = '--verify|--heads|--branches|--tags|-q|--quiet|-s|--hash(=\d+)?|--exists|-d|--dereference'
        'verify-commit' = '-v|--verbose|--raw'
        'fetch'         = '--prune|-p|--all|-q|--quiet|-v|--verbose|--no-tags|--depth=\d+|--deepen=\d+|--unshallow|--dry-run'
        'add'           = '-A|--all|-u|--update|-N|--intent-to-add|-v|--verbose|-n|--dry-run|--renormalize|--ignore-removal'
        'rm'            = '--cached|-r|-q|--quiet|-n|--dry-run|--ignore-unmatch|-rq|-qr'
        'mv'            = '-n|--dry-run|-v|--verbose|-k'
        'commit-tree'   = '-p|-m|-F|-S|--gpg-sign(=.*)?'
        # Bringing a feature branch up to date needs no force-push. --no-commit leaves the
        # conclusion to `git commit`, which keeps its hooks and signing, and --no-ff keeps a
        # fast-forward from moving HEAD without one; the check below requires both. Strategy
        # options, --squash and unrelated histories stay out: each can drop one side's changes unseen.
        'merge'         = '--no-ff|--no-commit|--abort'
        'help'          = '.*'
        'version'       = '.*'
    }
    if ($flagAllow.ContainsKey($sub)) {
        foreach ($f in $flags) {
            if ($f -eq '--') { continue }
            if ($f -cnotmatch "^($($flagAllow[$sub]))$") { return "git $sub $f is not on the dispatch allowlist" }
        }
        if ($sub -eq 'merge') {
            $aborts = $flags.Count -eq 1 -and $flags[0] -ceq '--abort' -and $pos.Count -eq 0
            if (-not $aborts -and ($flags -cnotcontains '--no-commit' -or $flags -cnotcontains '--no-ff' -or $flags -ccontains '--abort')) {
                return 'git merge runs as --abort alone, or with --no-commit --no-ff and then git commit -S'
            }
        }
        if ($sub -eq 'reflog' -and $pos.Count -and $pos[0] -cnotin @('show')) { return 'git reflog only shows' }
        # fetch updates remote-tracking refs only: no refspec may write a local branch.
        if ($sub -eq 'fetch' -and ($pos | Where-Object { $_ -match '[:+]' })) { return 'git fetch takes no refspec that writes a branch' }
        return $null
    }
    switch ($sub) {
        'commit' {
            # -m/-F/--message/--file take a value; combined short flags may only use S a m s q.
            $ok = '^(-S|--gpg-sign(=.*)?|-m|--message(=.*)?|-F|--file(=.*)?|-a|--all|--amend|--no-edit|-s|--signoff|-q|--quiet)$'
            foreach ($f in $flags) {
                if ($f -cmatch $ok -or $f -cmatch '^-[Samsq]+$') { continue }
                return "git commit $f is not allowed (hooks and signing stay on)"
            }
            return $null
        }
        'push' {
            foreach ($f in $flags) {
                if ($f -cnotin @('-u', '--set-upstream', '-q', '--quiet', '--dry-run')) {
                    return "git push $f is not allowed (no force, no delete, no mirror)"
                }
            }
            if ($pos.Count -lt 2) { return 'git push names its remote and branch: git push -u origin <feature-branch>' }
            if ($pos[0] -cne 'origin') { return 'git push goes to origin only' }
            foreach ($ref in @($pos | Select-Object -Skip 1)) {
                if ($ref -cnotmatch '^(HEAD:)?(refs/heads/)?[A-Za-z0-9._/-]+$') { return "refspec $ref is not a plain branch (no +force, no :delete)" }
                $dest = ($ref -split ':')[-1] -replace '^refs/heads/', ''
                if ($dest -cmatch $BaseBranches) { return 'workers push only their feature branch' }
            }
            return $null
        }
        'stash' {
            if ($pos.Count -and $pos[0] -cnotin @('push', 'save', 'list', 'show', 'pop', 'apply')) { return "git stash $($pos[0]) is not allowed" }
            return $null
        }
        'restore' {
            if (($flags -cnotcontains '--staged' -and $flags -cnotcontains '-S') -or ($flags | Where-Object { $_ -cin @('--worktree', '-W') })) {
                return 'git restore touches the worktree only with --staged; use stash'
            }
            return $null
        }
        'reset' {
            foreach ($f in $flags) { if ($f -cnotin @('--soft', '--mixed', '-q', '--quiet')) { return "git reset $f is not allowed; use stash" } }
            return $null
        }
        'branch' {
            $ok = '^(--show-current|-a|--all|-r|--remotes|-v|-vv|--verbose|--list|-l|--contains|--no-contains|--merged|--no-merged|--format=.*|--sort=.*|-d)$'
            foreach ($f in $flags) { if ($f -cnotmatch $ok) { return "git branch $f is not allowed (branches are not force-deleted, moved or copied)" } }
            return $null
        }
        'worktree' {
            if ($pos.Count -eq 0 -or $pos[0] -cne 'list') { return 'worktrees are created and removed by the supervisor''s script' }
            return $null
        }
        'remote' {
            if ($pos.Count -and $pos[0] -cnotin @('get-url', 'show')) { return "git remote $($pos[0]) is not allowed" }
            foreach ($f in $flags) { if ($f -cnotin @('-v', '--verbose', '--push', '--all')) { return "git remote $f is not allowed" } }
            return $null
        }
        'config' {
            # Reads only: a single key, or --get/--list style options, or the get/list subcommands.
            $ok = '^(--get|--get-all|--get-regexp|--list|-l|--show-origin|--show-scope|--null|-z|--name-only|--type=.*|--default=.*|--global|--local|--system|--worktree)$'
            foreach ($f in $flags) { if ($f -cnotmatch $ok) { return "git config $f is not allowed (no config writes)" } }
            $keys = @($pos | Where-Object { $_ -cnotin @('get', 'list') })
            if ($pos.Count -and $pos[0] -cnotin @('get', 'list') -and $pos[0] -cmatch '^(set|unset|rename-section|remove-section|edit)$') { return 'no git config writes' }
            if ($keys.Count -gt 1 -and $flags -cnotcontains '--get-regexp') { return 'no git config writes' }
            return $null
        }
    }
    return "git $sub is not on the dispatch allowlist"
}

function Test-ApiWrite([string[]]$rest, [string]$tool) {
    # Parse every flag, skipping the values of those that take one, so a header or a jq
    # filter is never mistaken for the endpoint; an unknown flag fails closed. glab/gh api
    # default to GET, and to POST once a field or an input file is given.
    $valueFlags = '-X', '--method', '-H', '--header', '-f', '-F', '--field', '--raw-field', '--input',
        '-q', '--jq', '-t', '--template', '--hostname', '--cache', '-p', '--preview', '-R', '--repo'
    $boolFlags = '--paginate', '--silent', '-i', '--include', '--slurp', '--verbose'
    $bodyFlags = '-f', '-F', '--field', '--raw-field', '--input'
    $method = $null; $hasBody = $false; $positional = @()
    for ($k = 0; $k -lt $rest.Count; $k++) {
        $tok = $rest[$k]; $flag = $null; $val = $null
        if ($tok -cin $boolFlags) { continue }
        if ($tok -cin $valueFlags) {
            if ($k + 1 -ge $rest.Count) { return "$tool api $tok needs a value" }
            $flag = $tok; $val = $rest[++$k]
        } elseif ($tok -cmatch '^(--[a-z-]+)=(.*)$' -and $Matches[1] -cin $valueFlags) {
            $flag = $Matches[1]; $val = $Matches[2]
        } elseif ($tok -cmatch '^(-[XHfFqtpR])=?(.+)$') {
            $flag = $Matches[1]; $val = $Matches[2]
        } elseif ($tok -like '-*') {
            return "$tool api flag $tok is not on the dispatch allowlist"
        } else { $positional += $tok; continue }
        # Quoted header values were joined into one token above; one still ending in `:` was
        # unquoted, so its value is the next shell word — refuse rather than guess.
        if ($flag -cin @('-H', '--header') -and $val -notmatch ':.') { return "$tool api header $val must be quoted as one name:value argument" }
        if ($flag -cin @('-X', '--method')) { $method = $val.ToUpper() }
        if ($flag -cin $bodyFlags) { $hasBody = $true }
    }
    if ($positional.Count -ne 1) { return "$tool api takes exactly one endpoint" }
    if (-not $method) { $method = if ($hasBody) { 'POST' } else { 'GET' } }
    if ($method -eq 'GET') { return $null }
    $path = $positional[0].TrimStart('/') -replace '\?.*$', ''
    if ($path -match '\.\.|%') { return "$tool api endpoint $path is not a plain path" }
    $writable = if ($tool -eq 'glab') {
        '^projects/[^/]+/(issues(/\d+(/notes)?)?|merge_requests/\d+/notes)$'
    } else {
        '^repos/[^/]+/[^/]+/issues(/\d+(/comments|/labels)?)?$'
    }
    if ($method -in @('POST', 'PUT', 'PATCH') -and $path -match $writable) { return $null }
    return "$tool api $method $path is not allowed (writes only to issues and notes)"
}

# The verbs that create, update or comment on an MR or issue also set auto-merge, read files for
# upload, change who can see the item, and delete or resolve notes, so each lists the long flags
# it may use: `values` take a value, `switches` do not, and `numbers` counts the bare item numbers
# it names. A subcommand is an unlisted word and so refused. A worker may rewrite its MR's title
# and description and nothing else; which MR is its own is the brief's rule, since the guard
# cannot tell. --fill stays out because it pushes the current branch, past the `git push` check.
$ForgeFlags = @{
    'glab mr update'    = @{ numbers = 1; switches = ''; values = 'description-file|description|title' }
    'gh pr edit'        = @{ numbers = 1; switches = ''; values = 'body-file|body|title' }
    'glab mr create'    = @{ numbers = 0; switches = 'remove-source-branch|yes|draft'; values = 'source-branch|target-branch|assignee|reviewer|related-issue|label|milestone|title|description-file|description' }
    'gh pr create'      = @{ numbers = 0; switches = 'draft'; values = 'base|head|assignee|reviewer|label|milestone|title|body-file|body' }
    'glab issue update' = @{ numbers = 1; switches = ''; values = 'label|unlabel|milestone|assignee|title|description-file|description' }
    'gh issue edit'     = @{ numbers = 1; switches = ''; values = 'add-label|remove-label|milestone|add-assignee|remove-assignee|title|body-file|body' }
    'glab mr note'      = @{ numbers = 1; switches = ''; values = 'message' }
    'glab issue note'   = @{ numbers = 1; switches = ''; values = 'message' }
    'gh pr comment'     = @{ numbers = 1; switches = ''; values = 'body-file|body' }
    'gh issue comment'  = @{ numbers = 1; switches = ''; values = 'body-file|body' }
}

function Test-ForgeFlags([string]$command, [string[]]$a) {
    $set = $ForgeFlags[$command]
    $numbers = 0
    for ($i = 0; $i -lt $a.Count; $i++) {
        if ($a[$i] -cmatch '^\d+$') { $numbers++ }
        elseif ($set.switches -and $a[$i] -cmatch "^--($($set.switches))$") { }
        elseif ($a[$i] -cmatch "^--($($set.values))=") { }
        elseif ($a[$i] -cmatch "^--($($set.values))$") {
            $i++
            if ($i -ge $a.Count -or $a[$i] -like '-*') { return "$command $($a[$i - 1]) needs a value that does not start with -" }
        }
        else { return "$command $($a[$i]) is not on the dispatch allowlist; it takes only long flags from: $($set.values -replace '\|', ', ') $($set.switches -replace '\|', ', ')" }
    }
    if ($numbers -ne $set.numbers) { return "$command names exactly $($set.numbers) item(s) by number" }
    return $null
}

function Test-Forge([string]$tool, [string[]]$a) {
    $a = Remove-Redirections $a
    if ($a.Count -eq 0) { return $null }
    $group = $a[0]; $verb = if ($a.Count -gt 1) { $a[1] } else { '' }
    $rest = @($a | Select-Object -Skip 1)
    if ($group -eq 'api') { return Test-ApiWrite $rest $tool }
    if ($ForgeFlags.ContainsKey("$tool $group $verb")) {
        return Test-ForgeFlags "$tool $group $verb" @($a | Select-Object -Skip 2)
    }
    $allowed = if ($tool -eq 'glab') {
        @{ auth = 'status'; repo = 'view'; issue = 'view|list|update|note'; mr = 'view|list|diff|create|note'
           ci = 'status|trace|list|get'; version = '.*'; help = '.*' }
    } else {
        @{ auth = 'status'; repo = 'view'; issue = 'view|list|comment|edit'; pr = 'view|list|diff|checks|create|comment|status'
           run = 'view|list|watch'; version = '.*'; help = '.*' }
    }
    if (-not $allowed.ContainsKey($group)) { return "$tool $group is not on the dispatch allowlist" }
    if ($verb -notmatch "^($($allowed[$group]))$") {
        if ($verb -match '^(merge|close|delete|approve|reopen)$') { return "$tool $group $verb is the maintainer's decision" }
        return "$tool $group $verb is not on the dispatch allowlist"
    }
    return $null
}

# Wrappers that append arguments the guard cannot see (from stdin or a file list).
$Appenders = '^(xargs|parallel|-exec|-execdir|-ok|-okdir|ForEach-Object|%)$'

foreach ($reading in $readings) {
    $segIndex = -1
    foreach ($seg in ($reading -split '\|\||&&|[;|&\r\n(){}`]|\$\(')) {
        $segIndex++
        $tokens = @($seg -split '\s+' | Where-Object { $_ })
        for ($t = 0; $t -lt $tokens.Count; $t++) {
            # The tool may follow a path (C:\…\git.exe) or an assignment (x=git).
            if ($tokens[$t] -notmatch '(?:^|[=\\/:])(git|glab|gh)(?:\.exe)?$') { continue }
            $tool = $Matches[1].ToLower()
            # Whatever runs before a forge call in the same command can point it at another
            # repository, host or config, in more spellings than any list of variable names
            # covers (brace expansion, string concatenation, %…%). Shell state does not carry
            # over between tool calls, so a forge call that opens its command, and is followed
            # by nothing but pipes into readers, can only run as written.
            if ($tool -ne 'git' -and ($segIndex -ne 0 -or $t -ne 0)) {
                Block "$tool must open its own command, with nothing before it; run any other step as a separate command"
            }
            $rest = @($tokens | Select-Object -Skip ($t + 1))
            $before = @($tokens | Select-Object -First $t)
            if ($before | Where-Object { $_ -match $Appenders }) { Block "$tool behind an argument-appending wrapper (xargs, find -exec) runs arguments the guard cannot see" }
            if (($before -join ' ') -match '(^|\s)env\s+(-S|--split-string)') { Block "$tool behind env -S runs arguments the guard cannot see" }
            # A bare tool name inside a larger segment is being passed around as a value
            # (`$g = git`) rather than run with arguments we can see.
            if ($rest.Count -eq 0 -and $tokens.Count -gt 1) { Block "$tool is used as a value; run it directly" }
            $why = if ($tool -eq 'git') { Test-Git $rest } else { Test-Forge $tool $rest }
            if ($why) { Block $why }
            break   # the rest of the segment are this invocation's arguments
        }
    }
}
exit 0
