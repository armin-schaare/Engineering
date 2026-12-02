---
name: python-refactor-verification
description: >-
  Use this skill after any structural Python refactor that moves code between modules —
  splitting a monolithic ``server.py`` into submodules, extracting helpers into a new
  file, restructuring into a ``src/`` layout, renaming a package, or relocating
  functions that depended on module-level state. Runs ``ruff check --select=F`` (and
  optionally ``ty`` / ``mypy``) on the touched files to surface undefined-name (F821)
  and orphaned-import (F401) errors that a mock-based pytest suite cannot catch.
  Invoke with /python-refactor-verification, or use for any post-restructure verification in
  a Python project.
---

# Python Refactor Verification

When you move code between Python modules, the module-level imports and
globals that *were* visible to every function become module-local to whichever
file received them. Functions that ended up in other files still reference
those names by bare name — and Python won't complain until the line actually
executes. If those lines are inside a branch your mock-based test suite never
reaches, you ship a runtime `NameError` with all 285 tests green.

This skill is the cheap, mechanical check that catches that whole class of
bug in under a second.

---

## The bug class, concretely

A monolith like this:

```python
# server.py
import requests
SNIPEIT_TOKEN = os.getenv("SNIPEIT_TOKEN")

def model_files(action, ...):
    if action == "upload":
        response = requests.post(url, headers={"Authorization": f"Bearer {SNIPEIT_TOKEN}"}, ...)
```

gets refactored into:

```python
# src/snipeit_mcp/client.py
import requests
SNIPEIT_TOKEN = os.getenv("SNIPEIT_TOKEN")

# src/snipeit_mcp/tools/foundational.py
from .. import client as _client

def model_files(action, ...):
    if action == "upload":
        response = requests.post(url, headers={"Authorization": f"Bearer {SNIPEIT_TOKEN}"}, ...)
        #          ^^^^^^^^                                   ^^^^^^^^^^^^^^
        # both NameError — never imported into this module
```

The test for `model_files` mocks `_client.get_direct_api`, calls with no
`file_path`, hits the early-return validation, and passes. The bare-name
error is in a code path the test never reaches. A real upload blows up in
production.

`ruff check --select=F` reports both sites instantly:

```text
src/snipeit_mcp/tools/foundational.py:1249: F821 Undefined name `requests`
src/snipeit_mcp/tools/foundational.py:1246: F821 Undefined name `SNIPEIT_TOKEN`
```

---

## Why a green test suite isn't evidence

Mock-based unit tests systematically shortcircuit the exact lines where
this bug lives. Patterns to suspect:

- `mock.patch("pkg.client.get_*")` — bypasses everything below the
  `client.X` call site.
- Tests that pass `action="upload"` but no `file_path`, hitting an early
  `return {"success": False, "error": "..."}` branch.
- Tests that pass `action="list"` and assert `result["success"] is True`
  on an empty mocked response, never iterating the projection block.

If your tests pass and you've never run static analysis on the new module
layout, you have **no evidence** that the moved code can actually execute.
That's the precise gap this skill closes.

---

## The procedure

Run in order. Each step is independent of the rest.

### Step 1 — Identify what moved

Get the list of files that changed in this refactor:

```bash
git diff --name-only <pre-refactor-base>..HEAD -- '*.py'
```

If you don't have a clean base ref, fall back to:

```bash
git diff --name-only --diff-filter=AM main -- '*.py'
```

Focus the rest of the skill on these files. If the user is mid-refactor
(no commits yet), use `git status --short` to find modified and new
`.py` files.

### Step 2 — Run pyflakes-rule ruff check

This is the load-bearing step. Pyflakes-rule (`F`) ruff catches every
F821 (undefined name) and F401 (unused import — i.e. an import that the
move orphaned).

```bash
uv run ruff check --select=F --no-fix <files...>
```

If the project doesn't use `uv`, fall back to:

```bash
ruff check --select=F --no-fix <files...>
```

If `ruff` isn't installed at all, install it transiently:

```bash
uvx ruff check --select=F --no-fix <files...>
```

**Report every F821 hit verbatim.** These are runtime NameErrors waiting
to execute. The fix is one of:

- Add the missing `import X` to the file, or
- Qualify the reference (`pkg.X` instead of `X`), reaching it through an
  already-imported module alias.

Report every F401 hit too — they signal imports the move left behind.
The fix is to delete them.

### Step 3 — Optional: type-level check

If the project uses `ty` or `mypy`, run it on the touched files. Type
checkers catch a different class of refactor bug (wrong argument types
after a signature change, attribute access on a renamed symbol). Skip
this step if neither tool is configured.

```bash
uv run ty check <files...>    # if ty is in dev deps
uv run mypy <files...>        # if mypy is configured
```

### Step 4 — Grep for module-level objects that didn't move

Identify names that were module-level in the original file but are now
in a different submodule. Common offenders:

- `import requests`, `import httpx`, other third-party HTTP libs
- Env-derived constants (`*_TOKEN`, `*_URL`, `*_API_KEY`)
- Logger instances (`logger = logging.getLogger(...)`)
- Module-level helper functions used by formerly co-located code

For each, grep the new submodules:

```bash
# Example: every file that uses `requests.` but doesn't `import requests`
grep -L "^import requests" <files-that-use-requests>
```

Anything referenced without a local import is suspect even if F821 missed
it (rare — only happens when the name exists in the module via `from X import *`).

### Step 5 — Tighten the test suite where coverage was a mirage

For each `F821` hit you fixed in step 2, ask:

> "Is the line that would have NameError'd reachable from any test in
> the suite?"

If no, the test suite is fine but **the gap is permanent** — the next
similar bug will also slip through. Add at least one regression test
that drives the real branch end-to-end, using `unittest.mock.patch` to
substitute the network call, **not** the entire client. Pattern:

```python
def test_upload_invokes_requests_with_bearer_token(self, mock_direct_api, tmp_path):
    upload_path = tmp_path / "manual.pdf"
    upload_path.write_bytes(b"pdf-bytes")
    with patch("pkg.tools.foundational.requests") as req:
        req.post.return_value = _stub_response()
        result = get_tool_fn(model_files)(
            action="upload", model_id=1, file_path=str(upload_path)
        )
    assert result["success"] is True
    req.post.assert_called_once()
```

The key move is patching `pkg.tools.foundational.requests` — the
*module-local* binding — not `requests` globally. If the `import
requests` is missing, the patch target doesn't exist and the test fails
loudly, exactly as we want.

---

## Output format

When you finish, report this:

```text
Refactor verification: <project>

Files checked: <N>
  - <relative/path/1>
  - <relative/path/2>
  ...

ruff F-rules:    <PASS | N errors>
  <verbatim ruff output if not PASS>

Type checker:    <PASS | N errors | skipped — no ty/mypy>

Module-level grep audit:
  - <name> used in <file> without local import  ← FIX
  - or: clean

Test coverage gaps:
  - <function.branch> in <file> would NameError but no test reaches it
  - or: covered

Recommendation: <ship | fix N items above | add regression tests for X>
```

Keep the report tight. If everything passes, one line is enough:
`Refactor verification: clean (N files, ruff F-rules pass, type check pass).`

---

## When NOT to use this skill

- One-line bug fixes that don't move code between modules
- Refactors inside a single file (renaming locals, extracting helper
  functions in the same module)
- Documentation-only changes
- Non-Python refactors

Use the regular test suite for those. This skill is specifically for the
*cross-module* refactor failure mode where module-level state silently
unbinds.
