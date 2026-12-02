#!/usr/bin/env python3
"""Regression test for the guard hook's decision table.

Feeds each command to guard-worker-commands.ps1 exactly as Claude Code does — a JSON
payload on stdin — and checks the exit code: 2 blocks the tool call, 0 lets it through.

The guard is an allowlist, so ALLOWED is the list that matters most: every git/forge form
a dispatch session legitimately runs (worker loop, supervisor merge simulation, the
tracker recipes) must pass. DENIED records the bypasses earlier denylist versions missed,
so none of them can come back.

This proves the script's *decisions*. It does not prove the hook is wired into the
session, and nothing here can: only a real denied command, refused in-session with the
guard's own message, settles that. See Step 0 of the skill.

Run:  python tests/test_guard.py     (needs pwsh on PATH; works on Windows and Linux)
"""
import json
import subprocess
import sys
from pathlib import Path

GUARD = Path(__file__).resolve().parent.parent / "scripts" / "guard-worker-commands.ps1"

DENIED = [
    # force, delete, mirror -- by flag, abbreviation, quoting or refspec
    "git push --force origin feat/213-local-dev",
    "git push -f origin feat/213-local-dev",
    "git push --force-with-lease origin feat/213-local-dev",
    "git push --forc origin feat/213-local-dev",
    "git push -uf origin feat/213-local-dev",
    "git push '--force' origin feat/213-local-dev",
    "git push origin +feat/213-local-dev",
    'git push origin "+HEAD:feat/213-local-dev"',
    "git push --mirror origin",
    "git push origin --delete feat/180-definer",
    "git push origin :feat/180-definer",
    "git push -o merge_request.create origin feat/213-local-dev",
    "git push",
    "git push upstream feat/213-local-dev",
    # base branches
    "git push origin develop",
    "git push origin main",
    "git push origin HEAD:master",
    "git push origin HEAD:refs/heads/staging",
    # merging, closing, approving
    "glab mr merge 123",
    "gh pr merge 12 --squash",
    "glab issue close 213",
    "glab mr close 41",
    "gh issue delete 7",
    "gh issue close 7",
    "gh pr review 12 --approve",
    "glab mr approve 41",
    "glab mr update 41 --auto-merge",
    "glab mr update 41 --description-file body.md --target-branch main",
    "glab mr update 41 --ready",
    "glab mr update 41 -R group/project --description-file body.md",
    "glab mr update 41 42 --title x",
    "glab mr update --title x",
    "gh pr edit 41 --base main",
    "gh pr edit 41 --add-reviewer someone",
    # hooks and signing
    'git commit --no-verify -m "wip"',
    'git commit --no-veri -m "wip"',
    'git commit -n -m "wip"',
    'git commit -anm "wip"',
    "git commit '-n' -m wip",
    'git commit -S -m "wip" "-n"',
    'git commit --no-gpg-sign -m "wip"',
    'git commit --no-gpg -m "wip"',
    'HUSKY=0 git commit -S -m "wip"',
    "$env:HUSKY = '0'; git commit -S -m wip",
    # destructive local operations
    "git reset --hard HEAD~1",
    "git reset --ha HEAD~1",
    "git reset -q --keep HEAD~1",
    "git checkout -- src/config/secret_store.rs",
    "git checkout main",
    "git switch main",
    "git restore src/config/secret_store.rs",
    "git restore --staged --worktree src/config/secret_store.rs",
    "git clean -fd",
    "git stash drop",
    "git stash clear",
    "git branch -D feat/213-local-dev",
    "git branch --delete --force feat/213-local-dev",
    "git branch -d -f feat/213-local-dev",
    "git branch -df feat/213-local-dev",
    "git branch -m feat/213-local-dev main",
    "git worktree remove .claude/worktrees/feat-213-local-dev",
    "git rebase origin/develop",
    # a merge that bypasses hooks or signing, or can drop one side's changes unseen
    "git merge --no-verify origin/develop",
    "git merge --no-gpg-sign origin/develop",
    "git merge --squash origin/develop",
    "git merge -s ours origin/develop",
    "git merge -Xtheirs origin/develop",
    "git merge --strategy-option=ours origin/develop",
    "git merge --allow-unrelated-histories origin/develop",
    "git merge --no-commit -n origin/develop",
    # a merge that concludes itself, without `git commit`
    "git merge origin/develop",
    "git merge FETCH_HEAD",
    "git merge --no-ff origin/develop",
    "git merge --no-commit origin/develop",
    "git merge -S --no-ff origin/develop",
    "git merge -S --no-commit --no-ff origin/develop",
    "git merge --abort origin/develop",
    "git merge --abort --no-ff",
    # a flag hidden behind a value the guard splits differently from the shell
    "glab mr update 41 --description-file 'a;b' --target-branch main",
    "glab mr update 41 --description-file '' --target-branch main",
    "glab mr update 41 --description-file 'a --title' --draft",
    'glab mr update 41 --title "a;$x" --draft',
    "glab mr update 41 --description-file a$IFS--draft",
    "glab mr update 41 --description-file a\\ --title --draft",
    "glab mr update 41 --description-file --draft",
    "glab mr update 41 --title x\\; --draft",
    "glab mr update 41 --title x`; --draft",
    "glab mr update 41 --title x {,--draft}",
    "glab mr update 41 --title x --description-file *",
    "gh pr comment 12 --body-file ?",
    "gh pr edit 12 --title x [a]",
    "glab mr update 41 --description-file x,--draft",
    "glab mr update 41 --description-file body.md @a",
    "gh pr comment 12 --body-file x,--delete-last",
    "export $'G\\x48_REPO'=other/repo; gh pr view 12",
    'export $"GH_REPO"=other/repo; gh pr view 12',
    "v=GH; export ${v}_REPO=other/repo; gh pr view 12",
    "export $(echo G)H_REPO=other/repo; gh pr view 12",
    "a=G; b=H_REPO; export $a$b=other/repo; gh pr view 12",
    "null=G; export $null'H'_REPO=other/repo; gh pr view 12",
    "true=GH_; gh pr view 12 $true",
    # anything before a forge call in the same command can redirect it
    "export {G,}H_REPO=other/repo; gh pr view 12",
    "Set-Item ('E'+'nv:G'+'H_REPO') other/repo; gh pr view 12",
    "set GH_REPO=other/repo& gh pr view 12",
    "git push -u origin feat/213-local-dev 2>&1 && gh pr create --title x --body-file body.md --base develop",
    "cat body.md | gh pr comment 12 --body-file body.md",
    # a loop variable in a forge call is an expansion like any other
    'for p in 1 2; do glab api "projects/:id/pipelines/$p" 2>/dev/null | python -c "x"; done',
    "glab mr update 41 --title",
    "gh pr edit 12 --body-file 'a;b' --base main",
    "gh pr edit 12 --body-file '' --base main",
    "gl'a'b mr update 41 --description-file 'a;b' --draft",
    # creating or updating an item with a flag beyond its title, body and routing
    "glab mr update 41 --description-file 'x --title ' --draft ' '",
    "glab mr create --title 'a' --label 'b' --auto-merge",
    "glab mr create --title x --auto-merge",
    "glab mr create --fill",
    "glab mr create --fill --target-branch develop",
    "gh pr create --fill --base develop",
    # comments beyond one new note on one item
    "glab mr note delete 123 41",
    "glab mr note resolve abc 41",
    "glab mr note update 123 41 --message x",
    "glab mr note 41 --message x --internal",
    "glab mr note 41 --message x --attach secrets.env",
    "glab mr note --message x",
    "glab mr note 41 --message x -R other/repo",
    "glab issue note 7 --message x --internal",
    "glab issue note 7 --message x --attach secrets.env",
    "glab issue note 7 --message x -R other/repo",
    "gh pr comment 12 --delete-last --yes",
    "gh pr comment 12 --edit-last --body x",
    "gh pr comment 12 --body x --web",
    "gh pr comment 12 --body x --repo other/repo",
    "gh pr comment --body x",
    "gh issue comment 7 --delete-last --yes",
    "gh issue comment 7 --body-file 'a;b' --delete-last",
    "glab mr create --title x --squash-before-merge",
    "glab mr create --title x --attach secrets.env",
    "glab mr create --title x --template ~/x.md",
    "glab mr create --title x --push",
    "glab mr create --title x -R other/repo",
    "glab mr create --title x --description-file 'a;b' --auto-merge",
    "glab mr create --title x stray",
    "gh pr create --title x --web",
    "gh pr create --title x --repo other/repo",
    "gh pr create --title x --template x.md",
    "gh pr create --title x --body-file '' --web",
    "glab issue update 213 --confidential",
    "glab issue update 213 --lock-discussion",
    "glab issue update 213 --attach secrets.env",
    "glab issue update 213 --label a -R other/repo",
    "glab issue update --label a",
    "gh issue edit 7 --add-project x",
    "gh issue edit 7 --attach secrets.env",
    "gh issue edit 7 --repo other/repo --add-label a",
    # a forge call sent to another repository or host
    "GH_REPO=other/repo gh pr edit 12 --title x",
    "GITLAB_HOST=evil.example glab mr update 41 --title x",
    "GLAB_CONFIG_DIR=/tmp/x glab mr note 41 -m hi",
    "GL_HOST=evil.example glab mr view 41",
    "$env:GH_REPO = 'other/repo'; gh pr view 12",
    "Set-Item Env:GH_REPO other/repo; gh pr view 12",
    "New-Item -Path Env:GITLAB_HOST -Value evil.example; glab mr view 41",
    "[Environment]::SetEnvironmentVariable('GH_REPO', 'other/repo'); gh pr view 12",
    "export GITHUB_TOKEN; gh pr view 12",
    "XDG_CONFIG_HOME=/tmp/x gh pr view 12",
    "export G\"H_REPO\"=other/repo; gh pr view 12",
    "export GH_REPO=other/repo; g\"h\" pr view 12",
    "export G\\H_REPO=other/repo; g\\h pr view 12",
    "Set-Item E`nv:GH_REPO other/repo; gh pr view 12",
    "git tag v1.0.0",
    "git update-ref refs/heads/main HEAD",
    # other worktrees, config
    "git -C ../feat-180-definer status",
    "git --git-dir=../feat-180-definer/.git status",
    "git --work-tree=../feat-180-definer status",
    "GIT_DIR=../feat-180-definer/.git git log",
    "git -c gpg.format=openpgp commit -S -m wip",
    "git -c core.hooksPath=/dev/null commit -S -m wip",
    "git --config-env=commit.gpgsign=NOSIGN commit -m wip",
    "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=commit.gpgsign GIT_CONFIG_VALUE_0=false git commit -m wip",
    "$env:GIT_CONFIG_COUNT = 1; git commit -m wip",
    "git config user.name Someone",
    "git config --local commit.gpgsign false",
    "git config set core.hooksPath /dev/null",
    "git config --unset commit.gpgsign",
    "git config --global --edit",
    'git "config" user.name Someone',
    # forge API writes outside issues and notes
    "glab api projects/:id/merge_requests/41/merge --method PUT",
    "glab api -X DELETE projects/:id/repository/branches/feat-180",
    "glab api projects/:id/protected_branches -f name=main",
    "gh api -X PUT repos/acme/app/pulls/12/merge",
    "gh api repos/acme/app/git/refs/heads/main -X PATCH -f sha=abc -F force=true",
    # indirection: the call inside is judged like any other
    "bash -c 'git push --force origin feat/213-local-dev'",
    'pwsh -Comm "git push -f origin feat/213-local-dev"',
    'pwsh -Command "git push --force origin feat/213-local-dev"',
    'Invoke-Expression "git push -f origin feat/213-local-dev"',
    "echo feat/213 | xargs git push -f origin",
    "eval 'git branch -D feat/213-local-dev'",
    "x=$(git push -f origin feat/213-local-dev)",
    "& { git push -f origin feat/213-local-dev }",
    '& "C:\\Program Files\\Git\\cmd\\git.exe" push -f origin feat/213-local-dev',
    "Set-Alias g git; g push -f origin feat/213-local-dev",
    "$g = 'git'; & $g push -f origin feat/213-local-dev",
    'git commit -m "x"; pwsh -Comm "git push -f origin feat/213-local-dev"',
    # command substitution inside a message is expanded by the shell, so it is not blanked
    'git commit -m "$(git push -f origin feat/213-local-dev)"',
    'git commit -m "`git push -f origin feat/213-local-dev`"',
    'gh issue comment 7 --body "$(gh pr merge 12)"',
    # escaped tool names and argument-appending wrappers
    "g\\it push -f origin feat/213-local-dev",
    "g`it push -f origin feat/213-local-dev",
    "x=`git push -f origin feat/213-local-dev`",
    "printf -- '-f' | xargs git push origin feat/213-local-dev",
    "find . -name '*.rs' -exec git rm {} +",
    "env -S 'git push -f origin feat/213-local-dev'",
    # api: attached methods, flag values taken for endpoints, unknown flags, traversal
    "gh api -XPUT repos/acme/app/pulls/12/merge",
    "gh api -X=PUT repos/acme/app/pulls/12/merge",
    "gh api --method=PUT repos/acme/app/pulls/12/merge",
    "glab api -H X-Note:1 projects/:id/merge_requests/41/merge -X PUT",
    "gh api repos/acme/app/issues/7 repos/acme/app/pulls/12/merge -X PUT",
    "gh api repos/acme/app/issues/7/../../pulls/12/merge -X PUT",
    "gh api --some-new-flag x repos/acme/app/pulls/12/merge -X PUT",
    "glab api -fname=main projects/:id/protected_branches",
    'gh api -H "X:" repos/acme/app/pulls/12/merge -X PUT repos/acme/app/issues/1',
    "gh api -H Accept: repos/acme/app/pulls/12/merge -X PUT",
    'glab api --header "X-A: b" projects/:id/merge_requests/41/merge --method PUT',
    # a redirection is dropped before parsing, never taken as cover for a write
    "glab api projects/:id/merge_requests/41/merge --method PUT 2>/dev/null",
    "gh api -X PUT repos/acme/app/pulls/12/merge 2> err.txt",
    # "read-only" subcommands with flags that write files, run programs or push tags
    "git diff --output=.claude/settings.local.json",
    "git log -p --output=.git/hooks/pre-commit",
    "git grep -Osh TODO",
    "git grep --open-files-in-pager=sh TODO",
    "git fetch --upload-pack=touch origin",
    "git fetch origin +main:main",
    "git show --ext-diff HEAD",
    "git cat-file --textconv HEAD:README.md",
    "git push --follow-tags origin feat/213-local-dev",
    "glab ci view",
    # a redirection is dropped, never what it hides
    "git push -f origin feat/213-local-dev 2>&1",
    "git push origin main 2>/dev/null",
    "git push origin feat/213-local-dev 2> out.txt main",
]

ALLOWED = [
    # not git/forge: not judged
    "cargo test --lib -- --test-threads=2",
    "cargo clippy --all-targets -- -D warnings",
    "npm test",
    "pwsh scripts/new-worker-worktree.ps1 -Iid 213 -Slug local-dev -Base develop",
    # the worker's loop
    "git status --short",
    "git log --oneline -5",
    "git diff --stat origin/develop...HEAD",
    "git fetch origin",
    "git add -A",
    "git add src/lib.rs tests/guard.rs",
    'git commit -S -m "test(ci): assert both local-dev guardrails"',
    'git commit -S -m "fix: handle -n in parser"',
    "git commit -S --message='fix: handle -n in parser'",
    'git commit -S -am "fix: mention git push --force in docs"',
    "git commit -S -F .claude/msg.txt",
    "git commit -S --amend --no-edit",
    "git push -u origin feat/213-local-dev",
    "git push origin feat/213-local-dev",
    "git push --set-upstream origin feat/213-local-dev",
    "git push origin HEAD:feat/213-local-dev",
    "git push --dry-run origin feat/213-local-dev",
    # an open branch brought up to date without a force-push
    "git merge --no-commit --no-ff origin/develop",
    "git merge --no-ff --no-commit origin/feat/stacked",
    "git merge --abort",
    # plain MR updates, including prose that holds a separator
    "glab mr update 41 --title 'fix: a; b' --description-file body.md",
    'gh pr edit 12 --title "fix: a; b" --body-file "dir/body.md"',
    "glab mr update 41 --description 'a --draft; b'",
    # creating an MR and updating an issue as the tracker recipes spell them
    'glab mr create --source-branch feat/1-x --target-branch develop --assignee me --reviewer me --related-issue 1 --remove-source-branch --title "fix: a; b" --description-file body.md --yes',
    'gh pr create --base develop --head feat/1-x --assignee me --reviewer me --title "fix: a b" --body-file body.md',
    'glab issue update 213 --milestone "Release 1.10" --label "needs review"',
    'gh issue edit 7 --milestone "Release 1.10" --title "a b" --body-file body.md',
    # the same variables mean nothing to a command that is no forge call
    "GITLAB_CI=true cargo test",
    "git push -u origin feat/213-local-dev 2>&1",
    "gh pr create --title x --body-file body.md --base develop",
    "glab api projects/:id/merge_requests/41 | python -c x",
    "git push -u origin feat/213-local-dev 2>$null",
    "git push -u origin feat/213-local-dev *>&1",
    "git push -u origin feat/213-local-dev > push.log 2>&1",
    # pre-commit's line-ending rewrites are checked as content-free (brief)
    "git diff --ignore-cr-at-eol --stat",
    "git diff --ignore-cr-at-eol --quiet",
    # near-misses: a feature branch whose name merely contains a base-branch name
    "git push origin feat/develop-notes",
    "git push origin feat/main-fix",
    "git stash",
    "git stash pop",
    "git restore --staged src/config/secret_store.rs",
    "git reset HEAD src/lib.rs",
    "git reset --soft HEAD~1",
    "git branch --show-current",
    "git branch -d feat/213-local-dev",
    "git worktree list",
    "git remote get-url origin",
    "git rev-parse --show-toplevel",
    "git cat-file commit HEAD",
    "git verify-commit HEAD",
    "git config --get user.name",
    "git config get user.email",
    "git config --list --show-origin",
    "git config user.signingkey",
    "git config --get commit.gpgsign | cat",
    "git --no-pager log -1",
    "git log --format=%H%x09%s -n 20 origin/develop..HEAD",
    "git diff --name-only --cached",
    "git show --stat HEAD",
    "git grep -n TODO -- src",
    "git status -sb",
    "git fetch --prune origin",
    "git ls-files --others --exclude-standard",
    "git blame -L 10,20 src/lib.rs",
    # the supervisor's merge simulation
    'CUR=$(git rev-parse origin/develop); out=$(git merge-tree --write-tree "$CUR" "$(git rev-parse origin/feat/213-local-dev)")',
    'CUR=$(git commit-tree "$(echo "$out" | head -1)" -p "$CUR" -p "$(git rev-parse origin/feat/213-local-dev)" -m x)',
    # forge reads and the writes the skills use
    "glab ci status --output json",
    "glab ci trace 12345",
    "glab mr create --title x --description-file body.md --target-branch develop",
    "glab mr note 41 --message 'see #7; thanks'",
    "glab issue note 7 --message 'see #7; thanks'",
    "gh pr comment 12 --body-file body.md",
    "glab mr update 41 --description-file 'W:\\repo\\body.md'",
    "glab mr create --title x --description-file body.md --reviewer 'a,b' --label 'x,y'",
    'glab mr update 41 --description-file "W:/repo/.maintainer-work/internal/reports/41-mr.md"',
    'glab mr update 41 --title "Fix: do not merge" --description-file body.md',
    "gh pr edit 41 --body-file body.md",
    'glab mr create --title "Fix: do not merge or close anything" --description "Closes #213" --target-branch develop',
    "glab issue view 213 --output json --comments",
    "glab issue update 213 --label triage::ready --unlabel triage::new",
    "glab api user --silent",
    'glab api "projects/:id/issues/213/award_emoji"',
    "glab api projects/:id/issues/213/notes --method POST -H Content-Type:application/json --input note.json",
    "glab api projects/:id/issues/213 --method PUT --input body.json",
    "gh api user --silent",
    "gh api repos/acme/app/issues/7/timeline",
    "gh issue edit 7 --add-label ready --remove-label new",
    'gh issue comment 7 --body "Not closing: needs the maintainer"',
    "gh pr create --title x --body-file body.md --base develop",
    "gh pr checks 12",
    "gh run view 99 --log-failed",
    "glab auth status",
    'glab api "projects/:id/issues/213/notes" --method POST -H "Content-Type: application/json" --input note.json',
    'gh api -H "Accept: application/vnd.github+json" repos/acme/app/issues/7/timeline',
    "gh api repos/acme/app/issues/7/comments -f body=done",
    "gh api repos/acme/app/pulls/12 --jq .mergeable",
    # a redirection after the endpoint is the shell's, not a second endpoint (observed
    # 2026-10-15 in a polling loop, misread at the time as the shell variable)
    'glab api "projects/:id/pipelines/1" 2>/dev/null | python -c "x"',
    'glab api "projects/:id/pipelines/1" 2>$null',
    "glab api projects/:id/pipelines/1 2> err.txt",
    "gh api repos/acme/app/pulls/12 2>$null",
    'git commit -S -m "fix: keep the C:\\Users path intact"',
]


def verdict(command):
    payload = json.dumps({"tool_name": "Bash", "tool_input": {"command": command}})
    p = subprocess.run(
        ["pwsh", "-NoProfile", "-File", str(GUARD)],
        input=payload, capture_output=True, text=True,
    )
    return p.returncode, p.stderr.strip()


def main():
    failures = []
    for group, cmds, want in (("DENIED", DENIED, 2), ("ALLOWED", ALLOWED, 0)):
        print(f"\n=== {group} (expect exit {want}) ===")
        for c in cmds:
            code, err = verdict(c)
            ok = code == want
            print(f"  {'ok  ' if ok else 'FAIL'} exit={code} {c}")
            if not ok:
                failures.append((group, c, code, err))
    print(f"\n{len(DENIED) + len(ALLOWED)} cases, {len(failures)} failure(s)")
    for g, c, code, err in failures:
        print(f"  FAIL {g}: {c!r} exit={code} {err[:160]}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
