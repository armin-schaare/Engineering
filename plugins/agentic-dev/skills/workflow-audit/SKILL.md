---
name: workflow-audit
description: >-
  Weekly workflow audit across all local repos. Pulls Claude Code session insights via
  /insights, scans git history from the past 7 days across all directories listed in
  ~/.claude/settings.json permissions.additionalDirectories, surfaces repeated task patterns and
  co-change clusters, and produces a ranked list of automation candidates. Use for a
  weekly review of what you worked on, to find repetitive tasks, or to decide what to
  automate next; invoke with /workflow-audit.
---

# Workflow Audit

One week of commits across all your repos contains a clear signal: what you actually do vs. what you think you do. This skill reads that signal and turns it into three things — a summary of what shipped, a map of repetitive patterns, and a ranked list of what to automate next.

---

## the core job

Scan every git repo found under the directories in `~/.claude/settings.json → permissions.additionalDirectories` for the past 7 days. Aggregate the commit history. Find patterns. Output a structured weekly briefing with concrete automation recommendations.

**Output:** A markdown report with four sections — activity summary, pattern analysis, automation candidates, and a recommended first action.

---

## the process

Run these steps in order. Steps 1 and 2 can run in parallel.

### Step 1: Pull Claude Code session insights

Invoke `/insights` to get a summary of your Claude Code activity for the past 7 days. This covers:

- Which sessions were opened and on which projects
- Which skills were invoked (and how often)
- Rough task type distribution (coding, writing, reviewing, etc.)
- Any patterns Claude Code itself has flagged

When processing the `/insights` output, extract:

- Skills invoked more than twice → candidates for improvement or consolidation
- Projects that appear frequently → confirm they also show up in the git history
- Task types with high counts → informs which patterns to look for in step 6

If `/insights` is unavailable or returns no data, skip to step 2 and note it in the report.

### Step 2: Resolve scan directories

Read `~/.claude/settings.json` and extract the `permissions.additionalDirectories` array:

```bash
jq '.permissions.additionalDirectories' ~/.claude/settings.json
```

Use every path in `permissions.additionalDirectories` as a root to scan for git repos. These are the directories Claude Code already knows about — they're the right scope for a personal workflow audit.

If `~/.claude/settings.json` doesn't exist, is unreadable, or `permissions.additionalDirectories` is absent or empty, stop and ask:

> "I couldn't find any configured directories in `~/.claude/settings.json`. Which directories should I scan? You can give me one or more — either a folder containing multiple repos (like `W:\GitHub`) or a specific repo path."

Wait for the answer before continuing.

### Step 3: Discover active repos

For each resolved directory, find all git repos inside it (one level deep is usually enough — repos are rarely nested):

```bash
find "<directory>" -maxdepth 2 -name ".git" -type d 2>/dev/null | sed 's|/.git$||' | sort
```

Run in parallel across all directories. Collect the full list of repos, then filter to only those with activity in step 4.

### Step 4: Collect 7-day git history

For each repo, run:

```bash
git -C "<repo-path>" log --since="7 days ago" --oneline --no-merges --stat 2>/dev/null
```

Collect results in parallel. Discard repos with no output (no activity this week).

Also pull the author summary per active repo:

```bash
git -C "<repo-path>" log --since="7 days ago" --no-merges --format="%s" 2>/dev/null
```

### Step 5: Read project context for active repos

For each repo that had activity, check for a `CLAUDE.md` at the root. Read it if present — this tells you what kind of work the repo involves, which sharpens pattern recognition in step 6.

### Step 6: Analyze patterns

Work through these four lenses:

**A. Commit type breakdown**
Tally commit prefixes (feat/fix/docs/refactor/chore/style/test) per repo and across all repos. More than 3 fixes in one repo = something is getting revisited repeatedly.

**B. Co-change clusters**
Which files always get modified together? Look for file pairs or triples that appear in multiple commits. Example: `SKILL.md` + `README.md` always together → skill creation has a manual documentation step that could be templated.

**C. Repeated task signatures**
Look for commit messages that follow the same pattern more than twice:

- Same verb + same noun ("update README", "add skill", "fix typo in")
- Same file touched 3+ times across separate commits
- Sequential fix/feat pairs on the same component

**D. Manual friction signals**
These message patterns suggest manual overhead that a skill or routine could absorb:

- "wip", "temp", "cleanup", "forgot", "missed", "also"
- Amend-worthy patterns: small fix commits right after a feature commit
- Cross-repo duplication: same type of work done in multiple repos separately

### Step 7: Build the report

Structure the output as follows:

---

## Weekly Workflow Audit — [date range]

### Claude Code Insights

| Metric | Value |
| -------- | ------- |
| Sessions | X |
| Top skills used | skill-a (N), skill-b (N) |
| Most active project | repo-name |

_(Omit section if `/insights` returned no data.)_

### Git Activity Summary

| Repo | Commits | Dominant type | Notable |
| ------ | --------- | --------------- | --------- |
| ... | ... | ... | ... |

**Total:** X commits across Y repos

---

### Pattern Analysis

For each pattern found, one paragraph: what the pattern is, how many times it appeared, which repos it showed up in.

If nothing stood out as a pattern, say so plainly. Don't invent patterns.

---

### Automation Candidates

Ranked by estimated time savings (highest first):

**1. [Candidate name]**

- Pattern: [what you observed]
- Frequency: [how often it appeared]
- Recommendation: [skill / scheduled routine / shell alias / template]
- Effort to build: [low / medium / high]

Repeat for each candidate. Cap at 5.

---

### Recommended First Action

One specific thing to build or change this week. Be concrete: name the skill, describe what it would do, estimate how long it would take to set up.

---

### Step 8: Optional — post to Slack

If the Slack MCP tool is available in this session, offer to post a condensed version of the report (Activity Summary + top 2 Automation Candidates) to a channel of the user's choice.

Keep the Slack version short enough to read in the channel without expanding it. Use bullet points; Slack does not render Markdown tables.

---

## notes on interpreting results

**Low commit count isn't a problem.** This audit looks for patterns, not volume. 8 commits with 3 of the same type is more actionable than 30 commits of 30 different types.

**"No patterns found" is a valid result.** If this was a varied week, say so. The audit is most useful after a week of focused work on one or two projects.

**Commit message quality affects accuracy.** If commit messages are vague ("update", "fix stuff"), the pattern detection is limited to file-level co-change analysis. That still works, but the candidate recommendations will be less specific.

**The 7-day window is a default.** If the user asks for a different range ("past 2 weeks", "this month"), adjust the `--since` value accordingly.
