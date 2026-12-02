# Branding (logo, icon, colors)

The text overrides in [`message-texts.md`](message-texts.md) and [`login-texts.md`](login-texts.md) leave ZITADEL's own logo on the login and in every identity mail. The
branding is the **label policy**: colors for light and dark mode, theme mode, logo, icon and font.

## MCP path (preferred)

- `zitadel_get_branding` — the active policy, and whether the draft holds changes not yet
  activated.
- `zitadel_set_branding` — colors, `themeMode`, `hideLoginNameSuffix`, `disableWatermark`; merges
  onto the draft.
- `zitadel_upload_branding_asset` — `asset: "logo" | "icon" | "font"`, `mode: "light" | "dark"`,
  `filePath` of a local file **inside the folder `ZITADEL_ASSETS_DIR` names** (set in the MCP's
  secrets file and read at startup; unset, every upload is refused). The folder is resolved on
  every upload, so it may be created or filled after the server started. The asset is published
  at a public URL, so the
  tool reads nothing outside that folder, follows no symlink out of it, and checks that the
  file's leading bytes match the declared type.
- `zitadel_activate_branding` — promotes the draft to the active policy.

**Every write lands in a draft.** Nothing changes for users until `zitadel_activate_branding` runs:
set the colors, upload every asset, check with `zitadel_get_branding`, then activate once. An org
still inheriting the instance default gets its own policy on the first write, seeded from the
inherited one, so fields left alone keep their inherited values.

**Brand both levels, instance and org** (`level: "instance"`, which needs the IAM-level grant, and
the default org level). On a production instance (2026-10-15) only the org carried the operator's
logo while the instance default had none — the same split that bit the Login V2 texts, whose
pre-login pages read the instance level (see [`login-texts.md`](login-texts.md)).

**Asset URLs follow the host the policy is read through.** ZITADEL builds them from the request's
origin (`https://<host>/assets/v1/<resource owner>/policy/label/logo-<id>`), so after a custom
domain goes live, confirm that the logo in a triggered identity mail points to the custom domain.

## Console path

Under **Organization → Branding** (or the instance's **Default settings → Branding**). Four Console
traps:

- **The preview is a Login V1 mock-up.** It renders V1's default texts (*"login with your
  Zitadel-Account"*, *"Loginname"*, *"User could not be found!"*), which no Login V2 override
  touches. Only the logo, colors and font in it are yours — check the real login (sign in from an
  app) instead, and don't override the deprecated V1 texts just to tidy the mock-up.
- **Light and dark mode have separate slots.** With *Auto Mode* the login follows the visitor's
  browser theme, so upload the logo and the icon under both *Light Mode* and *Dark Mode*, then
  **Apply settings**. Uploads land in a draft until applied. (The same holds on the MCP path:
  one upload per `mode`, then `zitadel_activate_branding`.)
- **The blue dots mark what is in effect** (*Current Settings*, the active mode), not unsaved
  changes — they stay after Apply.
- **PNG, not SVG.** The logo also goes into the identity mails, and mail clients do not render
  SVG; the limit is 524 kB. Use a logo with a transparent background and **anti-aliased alpha
  edges**: a raster flattened onto white keeps a light rim of edge pixels that shows on the dark
  login. Logo ~512 px square, icon ~128 px (the Console's organization switcher).
