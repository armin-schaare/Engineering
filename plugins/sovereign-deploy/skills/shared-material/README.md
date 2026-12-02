# shared-material

Files that **more than one skill uses** — **not a skill** (no `SKILL.md`, by design).

A skill's own wells (`references/`, `scripts/`, …) hold what that skill uses. When a second
skill needs the same file, it moves here, into the same well, rather than being copied: this
directory is a *sibling* of the skill directories, so consumers reach it by relative path and
no copy exists to go stale.

```bash
bash <skill-dir>/../shared-material/scripts/install-stackit-cli.sh
```

```powershell
powershell.exe -ExecutionPolicy Bypass -File "<skill-dir>\..\shared-material\scripts\install-stackit-cli.ps1"
```

## Contents

| File | Shared by | Owner | Covers |
| --- | --- | --- | --- |
| `scripts/install-stackit-cli.sh` | `stackit-postgres-flex-instance`, `stackit-object-storage-bucket`, `stackit-vault` | `stackit-postgres-flex-instance` | Fallback installer when Scoop/Homebrew/a Linux package manager is unavailable: downloads the latest STACKIT CLI release, verifies its SHA-256, extracts it to `~/.local/bin` (Linux/macOS/WSL) without touching `PATH` |
| `scripts/install-stackit-cli.ps1` | `stackit-postgres-flex-instance`, `stackit-object-storage-bucket`, `stackit-vault` | `stackit-postgres-flex-instance` | The same, for Windows PowerShell, into `$env:USERPROFILE\bin` |

The three STACKIT skills shipped byte-identical copies of these two scripts until they were
hoisted here. Nothing had diverged yet — which is the point of hoisting on the *second* consumer
rather than after the first contradiction: identical copies carry no signal that the others exist,
so a fix lands in one and the other two go stale with nothing to show for it.

## Rules

- **Keep this directory a sibling of the skills.** The `../shared-material/…` paths resolve
  only because it sits alongside them. Moving it under one skill breaks every other consumer.
- **Keep the wells.** A file sits in the well it would occupy inside a skill — prose in
  `references/`, executables in `scripts/` — never loose at this directory's root.
- **Every file has one owner** — named in the Contents table above and in the owning skill's
  own text — so a change has a single place to be reviewed rather than one per consumer.
- **Hoist on the second consumer, not in anticipation of one.** A file exactly one skill uses
  belongs in that skill's own well.

See the knowledge base's *Sharing material across skills* section for the full convention,
including what to do when two skills state the same fact and disagree.
