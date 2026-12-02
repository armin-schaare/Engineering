# Clearer login error texts (Login V2 hosted login)

> **Prefer Login V2 for every app.** It is ZITADEL's current default and the only login UI still
> being actively developed; **Login V1 is deprecated and frozen**. Keep every app on V2 — don't set
> `oidcConfig.loginVersion.loginV1`, and never downgrade an app to V1 to regain a V1-only feature
> (e.g. the legacy `text/login` Custom Login Texts). Customize V2's texts through the Settings v2
> API below instead; anything V1 can do that matters, V2 can do through a supported, forward-looking
> path.

ZITADEL runs **Login V2** (the TypeScript/hosted login) by default — instance feature
`loginV2.required` and/or per-app `oidcConfig.loginVersion.loginV2` (read the app config to
confirm; `""` baseUri means the hosted default). Two rough edges bite **invited** users and are
**IdP-config-only** — they happen entirely inside the hosted login and never reach the app (no
token, no callback), so the app can't fix them:

- **Wrong password shows a misleading message.** A failed password *should* read "username or
  password wrong", but when the password-check error carries no attempt counter the login falls
  back to the generic key `password.errors.couldNotCreateSessionForUser` = *"Sitzung für Benutzer
  konnte nicht erstellt werden"* (and `loginname.errors.couldNotCreateSession` on the username
  screen). Traced to `apps/login/src/lib/server/password.ts` in zitadel/zitadel — the `catch`
  after `createSessionAndUpdateCookie` only shows the friendly "failedToAuthenticate (X of Y
  attempts)" message when `error.failedAttempts` is present.
- **Registering with an existing email dead-ends.** An already-registered invitee who clicks
  *Register* hits `register.errors.couldNotCreateUser` = *"Benutzer konnte nicht erstellt werden"*
  (register.ts, the create-user `catch`) with no steer back to sign-in. The key is generic: it
  fires on **every** failed user creation, not only on an existing address, so its override must
  stay conditional ("Registration failed. If your account already exists, please sign in") and
  never claim the account exists. The reliable steer to sign-in is app-side (see the end of this
  file).

**The legacy Custom Login Texts do NOT fix this.** `/management/v1/text/login/{lang}` feeds only
the deprecated **Login V1** UI; Login V2 ignores it entirely (zitadel/zitadel
[#8608](https://github.com/zitadel/zitadel/issues/8608)). The correct lever is the **Settings v2
Hosted Login Translation API** — override individual login-app i18n keys (mirroring
`apps/login/locales/<locale>.json`), merged onto the shipped defaults key-by-key
([#9850](https://github.com/zitadel/zitadel/issues/9850)). **Don't** switch the app back to Login
V1 to regain V1 texts — V1 is deprecated.

## MCP path (preferred)

The forked ZITADEL MCP adds two org-scoped tools (default org level, ORG_OWNER — same
least-privilege stance as the login-policy tools):

- `zitadel_get_hosted_login_translation` — read the effective merged file, or `onlyOverrides:
  true` for just this level's stored keys.
- `zitadel_set_hosted_login_translation` — `{ locale, translations }` with flat dot-path keys
  (e.g. `password.errors.couldNotCreateSessionForUser`); reads this level's own overrides,
  deep-merges, and PUTs — idempotent, and never writes the full default bundle back (which would
  freeze translations against upstream fixes). Repeat once per language you support. The MCP runs
  it as its own standing `svc-zitadel-mcp` identity (see the skill's *The ZITADEL MCP*).

```jsonc
zitadel_set_hosted_login_translation({
  locale: "de",
  translations: {
    "password.errors.couldNotCreateSessionForUser": "Benutzername oder Passwort falsch. Bitte versuchen Sie es erneut.",
    "loginname.errors.couldNotCreateSession":        "Benutzername oder Passwort falsch. Bitte versuchen Sie es erneut.",
    "register.errors.couldNotCreateUser":            "Registrierung fehlgeschlagen. Falls Sie bereits ein Acme-Konto haben, melden Sie sich bitte an."
  }
})
```

**Name the account after the operator, not "Zitadel".** Four shipped keys put the IdP's name in
front of the user (key sets differ between ZITADEL versions — read the deployed file with
`zitadel_get_hosted_login_translation` rather than upstream `main`): `register.description` (*"Erstellen Sie Ihr Zitadel-Konto."*, the subtitle of
the password step during registration), `common.title` (the browser tab), `idp.signInWithZitadel`,
and the device-authorization consent (`device.request.description` in `de`,
`device.request.disclaimer` in `en` — the locale files differ). Override them together with the
error texts above, the "user not found" messages, and the German strings that still use *du* or
English jargon (`authenticator.linkWithIDP`, `idp.completeRegister.description`, `logout.*`,
"Loginname").

**The pages after sign-in need the same treatment, and they are where invitees get stuck.** A
mail held in a recipient's quarantine for days outlives its code: ZITADEL's invitation and
verification codes are valid for days, not weeks. The verification page then shows only
`verify.errors.couldNotVerifyInvite` — *"Einladung konnte nicht verifiziert werden"* — with no hint
that the code expired or that **Code erneut senden** sits right above it (seen at two customers
behind Microsoft Defender, 2026-10). The template therefore also overrides:

- every rejected-code text (`verify.errors.couldNotVerify*`, `password.set.errors.*`,
  `otp.errors.couldNotVerifyCode`): *invalid or expired*, plus what to do. These keys fire for
  an expired, mistyped or superseded code alike. The verification and reset texts first send the
  user to the code in the **most recent** mail and only then to the resend button: every resend
  replaces all earlier codes, so a user releasing several quarantined mails one by one keeps
  typing codes that the last resend already invalidated (seen in a user's event history,
  `zitadel_get_user_history`: two resends and six rejections within three minutes);
- the administrator's view ("Benutzer verifizieren", "Der Benutzer wurde erfolgreich verifiziert",
  "2-Faktor einrichten") in the person's own words: *their* address, *a* second factor;
- internal errors that leak implementation details (`error.unknownContext` mentions
  "loginName als Suchparameter", `password.errors.failedPrecondition` reads "Vorbedingung
  fehlgeschlagen") with one text: start signing in again, else write to the support address;
- send failures with a next step (try again in a few minutes);
- every "contact your administrator" — nobody at a customer administers these accounts — with the
  support address. The `idp.*` errors are included before any external IdP is enabled, so they
  are right the day one is.

All of it, `de` and `en`, is in the operator-neutral template
[`templates/login-texts.json`](../templates/login-texts.json)
with an `${ACCOUNT_BRAND}` placeholder and a `${SUPPORT_CONTACT}` placeholder (the address users
write to about their account, e.g. `accounts@example.com`), one `zitadel_set_hosted_login_translation` call per
locale and level (see the box above); the same rules as for the mail texts apply ([`message-texts.md`](message-texts.md)). Leave
`{appName}` alone — it is the login app's own placeholder.

## Management API + PAT (no MCP)

Same read-merge-write against `/v2/settings/hosted_login_translation`, scriptable for CI:

```bash
# Inputs: ZITADEL_API (issuer base), ZITADEL_PAT (provisioner token), ORG_ID, LOCALE=de
# 1) read only THIS level's overrides (ignoreInheritance=true → NOT the merged defaults)
EXIST=$(curl -s "$ZITADEL_API/v2/settings/hosted_login_translation?organizationId=$ORG_ID&locale=$LOCALE&ignoreInheritance=true" \
  -H "Authorization: Bearer $ZITADEL_PAT" | jq '.translations // {}')
# 2) deep-merge your keys in (jq '*' merges objects recursively), then PUT the result
PATCH='{"password":{"errors":{"couldNotCreateSessionForUser":"Benutzername oder Passwort falsch. Bitte versuchen Sie es erneut."}}}'
BODY=$(jq -n --arg o "$ORG_ID" --arg l "$LOCALE" \
  --argjson t "$(jq -s '.[0] * .[1]' <(echo "$EXIST") <(echo "$PATCH"))" \
  '{organizationId:$o, locale:$l, translations:$t}')
curl -s -X PUT "$ZITADEL_API/v2/settings/hosted_login_translation" \
  -H "Authorization: Bearer $ZITADEL_PAT" -H "Content-Type: application/json" -d "$BODY"
```

Instance-wide instead of org: swap `organizationId=$ORG_ID` for `instance=true` in both the query
and the body (needs an IAM-level grant).

> [!IMPORTANT]
> **Set Login V2 overrides at both levels, instance and org.** The pages rendered before the
> login knows the user — the login-name page and the register form — use the **instance-level**
> texts, because no org is resolved yet; from the password step on, the user's **org-level**
> texts apply. Overrides at org level only therefore look half-applied: the register form still
> says *"Create your Zitadel account."* while the password step right after it shows the
> override (seen on a production instance, 2026-10-13). Write the same keys with
> `level: "instance"` and at the default org level.

## Confirm it took

- **API read-back** (authoritative): `zitadel_get_hosted_login_translation({ locale: "de",
  onlyOverrides: true })` lists exactly the keys you set.
- **End to end** (the real check): open the org's hosted login and enter a wrong password — it now
  reads "Benutzername oder Passwort falsch" instead of the session message. Changes are live
  immediately (no redeploy). Pair this with self-registration ([`self-registration.md`](self-registration.md)) so an invited user who
  mis-clicks *Register* is steered back to sign-in.

This rewrites **IdP-side** wording only. Steering an invited user to "sign in first" from the
**app** side (invitation email copy + landing page) is a separate app-side change — keep the two
concerns distinct.
