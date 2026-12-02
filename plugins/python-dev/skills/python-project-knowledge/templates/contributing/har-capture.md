# Snippet: CONTRIBUTING.md, Capturing HAR Files (reverse-engineered projects only)

Include when the project reverse-engineers a web portal: `*.har` in
`.gitignore`, "reverse-engineers" in the README, or an existing section of this
name. It comes with the `> [!WARNING]` callout in the README; both are present
or both absent.

```markdown
## Capturing HAR Files

HAR files are useful for reverse-engineering portal changes. To capture one:

1. Open the [PORTAL NAME] in a browser (Edge or Chrome)
2. Open DevTools → Network tab
3. Perform the [login / operation] you want to analyze
4. Right-click any request → **Save all as HAR with content**

> [!IMPORTANT]
> HAR files contain your credentials and real [business] data in plaintext.
> They are excluded by `.gitignore` (`*.har`) — never commit them.

If the portal UI changes and a step breaks, capture a new HAR, compare the
request sequence against the flow documented in `src/[package]/[client-file].py`,
and update accordingly.
```
