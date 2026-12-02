# ── Shared-service CUPS bind (injected by cloud-foundry-shared-service-consumer) ──────
# Binds the <SERVICE> CUPS so its URL reaches VCAP_SERVICES (the app reads it from there).
# Must live in the deploy script (not a one-off): a CF app delete/recreate (e.g. a cache
# reset) drops bindings, so they have to be re-applied on every deploy. Place this next to
# the app's other `cf bind-service` calls and BEFORE the (re)stage/push, so VCAP_SERVICES is
# populated on the next start. Non-fatal: until this skill has created the CUPS in the space,
# the bind just warns instead of failing the deploy.
cf bind-service "<APP>" "<SERVICE>" \
  || echo "WARN: CUPS '<SERVICE>' not bound yet (run cloud-foundry-shared-service-consumer for this space)"
