# The sweep file

The sweep file is a report in the sense of `agentic-dev-knowledge` §1–§5: its folder, the
archive, the README, the status line, the section order, open ends and user notes, links and
times follow those rules. This file adds what is specific to a Renovate sweep.

The running record of one week's sweep, written by [`../SKILL.md`](../SKILL.md) (*Keep the
sweep file*). It is what the user reads instead of scrolling back through the conversation:
where each PR stands, what waits for them, and what is still open. It is the only place that
holds status (a sweep in a cloud session keeps it on the [sweep page](sweep-page.md) instead): the message in the conversation links it and lists what changed since the
previous message, and repeats none of its content (`agentic-dev-knowledge` §2).

## Where it lives

```text
.renovate-work/
  README.md                  <- the index; regenerated on every write
  sweep-<monday date>.md     <- the current week's sweep, e.g. sweep-2026-11-16.md
  archive/                   <- earlier weeks, moved here whole, never deleted
    sweep-<earlier monday>.md
```

- **Where the earlier weeks are.** A sweep spans many repositories and belongs to none of
  them, so the folder is the user's choice, kept from week to week, and a session may start
  somewhere else. Before writing, find the existing `.renovate-work/`, in this order: the
  directory the session runs in; the place the user's memory or notes name; one level below
  each of the session's working directories (`ls -d <root>/*/.renovate-work`). When it is
  in the directory the session runs in, use it. When it is somewhere else, ask the user
  before writing whether to move it into the session's directory or to keep it where it
  is, and do what they say; never start a second folder beside the first. Create a new one
  only when none exists, in the directory the session runs in, and tell the user its path.
- **Moving it** when the user wants it elsewhere: move the whole folder, `archive/`
  included, compare the copy with `diff -r` before removing the original, add the new
  location to that repository's `.git/info/exclude`, and record the location where the next
  session will find it (the user's memory). Relative links inside the folder keep working
  because the layout is unchanged.
- **Never committed.** When the directory is inside a git repository, add `.renovate-work/`
  to that repository's `.git/info/exclude`, which is local to the clone, rather than to its
  `.gitignore`, which is committed and shared. Check `git check-ignore -q .renovate-work/`
  first; a repository that already ignores it needs nothing.
- **One file per week, named for the Monday** of the Renovate window. A sweep on a Tuesday
  continues Monday's file; a sweep on the Monday itself names the file for today, so a file
  dated today is this week's, not a stale one. The first sweep of a new week moves the
  previous file to `archive/` after rewriting it as an outcome (below), together with any
  folder of that week's material the README points at, then starts a new one and
  regenerates the README.

## When to write it

- **Create it at the start of the week's first sweep**, as soon as discovery (§1) has the
  list of open PRs, with every PR in the table it belongs to. Do not wait for the sweep to
  finish: the user may look at it while it runs.
- **Rewrite it whenever a PR changes state** — merged, handed off, a fix pushed, a review
  asked, a runner run started — and whenever an open end is found or settled. Rewrite the
  whole file from the current state; do not append a log.
- **Take every time in the file from the clock** (`date +%H:%M`), never from your sense of how
  long the session has run: estimated times drifted by up to an hour on 2026-11-16.
- **Re-read it before every rewrite.** The user edits it during the day (the *User notes*
  section, a struck-through row). Keep their edits.
- **Settled** is when *Open ends* is empty and no PR in *Waiting for you* or *In progress*
  remains. Say so in the status line, with the time. A later run the same week reopens it.

## The template

Every PR and MR reference is a clickable link, everywhere in the file: `[repo!n](url)` in
the first column of a per-PR table, and `[!n](url)` or `[#n](url)` in a list such as the
*Merged* table's, where the row already names the repository. The same holds for
pipelines (`[3074696737](https://gitlab.com/<project>/-/pipelines/3074696737)`, linked to
the project that ran it, which in a line naming several repositories is not the first one)
and for issues in other projects (`[typescript-eslint#10940](https://github.com/typescript-eslint/typescript-eslint/issues/10940)`).
A bare number makes the user look it up. Commits are cited as `repo@sha`. Write the file for the user, in their terms;
state, not history.

````markdown
# Renovate sweep — week of <monday date>

**Status:** <in progress | settled at HH:MM> · last updated <date HH:MM> · scope from
`<user-data>/renovate/repositories.md` · runners: <runner list, each with its next scheduled run while the window is open>

| Merged | Waiting for you | In progress | Handed off | Blocked |
| --- | --- | --- | --- | --- |
| <n> | <n> | <n> | <n> | <n> |

## Waiting for you

PRs the sweep cannot finish on its own: its own commits to review, a decision that is the
user's (*Take charge*).

| PR | What changes | Checks | Recommendation |
| --- | --- | --- | --- |
| [repo!n](url) | what the sweep's commit changes; library, test or config | green / running | Merge / merge after !m / look at … first |

## Open ends

- (1) <the action or decision still needed, and from whom; then only the context needed to take it>

## In progress

| PR | State | Next step |
| --- | --- | --- |
| [repo!n](url) | conflict after sibling merges | runner run started HH:MM, merge when green |

## Blocked

| PR | Blocked on | What unblocks it |
| --- | --- | --- |
| [repo!n](url) | cause, with evidence | the fix, its MR, or the decision needed |

## Merged

| Repository | PRs/MRs | Post-merge pipeline |
| --- | --- | --- |
| repo (target branch) | [!n](url) update, [!m](url) update; Renovate automerged [!k](url) lock file maintenance; merged by @user: [!j](url) update | ✅ <pipeline id> / running / ❌ … |

## Handled

- (1) <a settled open end, one line, with its outcome: the link, the commit, or why it was dropped>

## Handed off

| PR | To | Note |
| --- | --- | --- |
| [repo!n](url) | @user | the finding left in the comment, if any |

## Related

- [repo!n](url) update: closed by Renovate (autoclosed HH:MM, superseded by …) / closed by the sweep in favor of [!m](url)
- [repo!n](url) <title>: not a Renovate PR, merged by @user at HH:MM; bears on the sweep because …

## Dashboards

- **Ticked:** <repo: updates ticked>
- **Left for you:** <majors of frameworks and runtimes, with a recommendation each>

## Config and promotion

- **Config alignment MRs:** <merged ones; ones waiting, which are listed above too>
- **Waiting for promotion:** <repo: what promotion would ship>

## Mail

<n> threads labeled `Done`, last pass at HH:MM (the status line's time); <what was left
unlabeled and why: still open, or outside the scope>.

## User notes

*For later: add numbered notes here. The sweep takes them up the next time it updates this file.*
````

- **Leave a section out while it is empty**, except *Open ends* and *User notes*: an empty
  *Open ends* is what "settled" looks like.
- **The order is what needs the user, then what is done:** *Waiting for you*, *Open ends*,
  *In progress* and *Blocked* first; *Merged* and *Handled* (settled open ends, one line
  each with the outcome) after them; reference sections last. This differs from the
  maintainer hand-back, where *Handled* follows *Open ends*: a sweep file is read for what
  to do next, so the settled items go with the merged ones.
- **The *Merged* table holds every Renovate PR merged in the scope this week, whoever
  merged it**: the sweep's merges, Renovate's automerges (lock file maintenance, security
  fixes) and a colleague's merges, each in its repository's row, with who merged it named
  when it was not the sweep. The *Merged* count counts every PR in the table. Do not leave
  them in a paragraph below the table: a row is where the user looks for what landed in a
  repository, and its pipeline verdict covers them too. *(2026-12-21: Renovate's automerges
  and a co-maintainer's merges sat in a paragraph under the table, and the user had them
  moved into it.)*
- ***Related*** **takes what has no row in *Merged* and is not handed off**: Renovate PRs closed without a merge
  (autoclosed, superseded, closed by the sweep with a comment), and PRs that are not
  Renovate's but bear on the sweep, such as a house-rule change that decides who may merge.
  One line each, with who closed or merged it and when. It follows *Handed off*.
- **Open ends keep their numbers** when they move to *Handled*, so a message that cites
  "open end 3" still resolves. Numbers are not reused.
- **Take up a user note** on the next rewrite: act on it, then answer it in place in one line
  or move it into *Open ends*. Notes keep their numbers like open ends.

## What earns an open end

The user reads *Open ends* to learn what is left to do. An entry belongs there only while
somebody has to do or decide something that no other row already asks for. Go through every
entry against this table at each rewrite, not only when one is added:

| The entry | Where it goes |
| --- | --- |
| Is done, or its cause is gone | *Handled* |
| Repeats a PR that has its own row, or an approved update whose PR is now open | That PR's row, usually *Waiting for you* |
| Is a decision somebody has already taken, "leave it" included | *Handled*, with the decision |
| Only waits for an upstream release that Renovate or the forge's alerts will bring up | *Handled*; the update or alert is the reminder |
| Was fixed, and the next sweep exercises it anyway | *Handled*; if it fails again, that sweep opens a new one |
| Lists several items, some of them settled | Cut it down to the ones left |
| Still has its gap, even with nothing for the user to do this minute | Stays, naming what closes it and when |

The last row is the limit: "nothing to do right now" alone does not settle an entry.

**Write what remains, not what happened.** An open end, a *Waiting for you* row and the
status line start with the action ("Push X and reinstall Y before Monday's sweep"), then
give the reason, the deadline and the recommendation, as far as the reader needs them to
act. Leave out how the problem was found, what was tried, what was tested and what already
works; that belongs in the commit, the PR or the *Handled* line. When part of an entry
gets done, rewrite the entry around the rest instead of adding a sentence to it. Two or
three sentences are the normal length.

*(2026-12-29: the user closed three of four open ends one by one, because they were done,
listed elsewhere or only waiting on upstream. The fourth told the whole story of a fix
around the one sentence that mattered, "push dev-catalysts and reinstall the two plugins".
An earlier one had been closed too soon, while its gap still existed.)*

## Archiving a week

Before moving a week's file to `archive/`, rewrite it as an outcome: what merged where, what
was handed off to whom, what was still open and has been carried into the new week's
*Open ends*. A file archived as a list of open work reads, weeks later, as an instruction to
do something already done. Never delete an archived file: the directory is ignored by git,
so it has no other copy.

## The README

Regenerate `README.md` on every write, one line per file, newest first, saying what it is and
when to read it:

```markdown
# Renovate sweeps

- [sweep-2026-11-16.md](sweep-2026-11-16.md) — this week's sweep, settled at 17:40. Read it to see what still waits for you.
- [archive/](archive/) — earlier weeks, rewritten as outcomes. Read one when you need to know why an update was held or handed off.
```
