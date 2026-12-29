/**
 * Contact-form relay — a standalone bunny.net Edge Script.
 *
 * Takes a static site's contact form POST and relays it as one plain-text mail
 * through a transactional-mail provider's HTTPS API (Lettermint by default) or a
 * mailbox's own SMTP server; see PROVIDERS. Stores nothing, logs no submission
 * content, calls no third party but that provider.
 *
 * Single file, no build step: the deploy action and `bunny scripts deploy` upload
 * this file verbatim, so every import must be a URL the edge runtime resolves.
 *
 * Four rules this file must not quietly break:
 *
 *  1. NEVER answer 2xx when the mail did not leave. The form's error state falls
 *     back to a mailto: link, so a real error is strictly better than a lie. The
 *     one deliberate exception is a spam drop, which answers like a success so
 *     the sender learns nothing.
 *  2. NEVER log the submission. The privacy policy can state "retention = the
 *     inbox" only because nothing here keeps a copy. Logs carry outcomes and field
 *     NAMES; never a value a visitor typed, and no IP address either, because
 *     Bunny does not document how long it keeps script logs.
 *  3. NEVER add storage or a further third-party call. Both are legal changes,
 *     not technical ones: they add a processor to the privacy policy.
 *  4. NEVER widen ORIGINS to a wildcard. It is the entire public surface; a new
 *     origin is a decision that belongs in a diff.
 *
 * Generated from the `bunny-contact-relay` skill; port of the
 * `/api/contact` endpoint of the Next.js app it was ported from.
 */

import * as BunnySDK from "https://esm.sh/@bunny.net/edgescript-sdk@0.13.0";
import process from "node:process";
import tls from "node:tls";

// ---------------------------------------------------------------------------
// Site configuration — the only part to edit per site. Values here are public
// (they are in the repo); the provider credential is an Edge Script SECRET.
// ---------------------------------------------------------------------------

/** Appears in the subject line, e.g. "[Contact Example] …". */
const SITE_NAME = "Example";

/**
 * Mail provider: a key of PROVIDERS below. Its secret (the token or API key) is
 * an Edge Script SECRET under the name that adapter declares.
 */
const MAIL_PROVIDER: ProviderName = "lettermint";

/** `From` header, "Name <address>". The domain must be verified at the provider. */
const FROM = "Example <no-reply@example.com>";

/**
 * Only for MAIL_PROVIDER "smtp": the mailbox's server, with TLS from the first byte
 * (port 465, not 587). The login is the FROM address, so FROM has to be the mailbox
 * itself. Give the relay a mailbox of its own: its password opens the whole mailbox.
 */
const SMTP = { host: "smtp.example.com", port: 465 };

/**
 * Allowed origins, each mapped to the stage it belongs to and the inbox its mail
 * goes to. The stage is derived from the Origin rather than configured per
 * deployment, so ONE script serves both the live and the preview site without
 * a preview test ever landing unmarked in the live inbox.
 *
 * Origins are scheme + host, no trailing slash — exactly what browsers send.
 */
const ORIGINS: Record<string, { stage: "live" | "preview"; to: string }> = {
  "https://example.com": { stage: "live", to: "contact@example.com" },
  "https://www.example.com": { stage: "live", to: "contact@example.com" },
  // "https://sites-example-website-preview-abc123.b-cdn.net": { stage: "preview", to: "dev@example.com" },
};

type Field = {
  name: string; // form field name
  label: string; // label in the relayed mail
  max: number;
  required?: boolean;
  kind?: "text" | "email" | "multiline";
};

/** The visitor-facing fields, in the order the mail lists them. */
const FIELDS: Field[] = [
  { name: "name", label: "Name", max: 200, required: true },
  { name: "email", label: "E-mail", max: 254, required: true, kind: "email" },
  { name: "company", label: "Company", max: 200 },
  { name: "phone", label: "Phone", max: 50 },
  { name: "subject", label: "Subject", max: 200 },
  { name: "message", label: "Message", max: 10_000, required: true, kind: "multiline" },
];

/** Which fields build the subject line and the Reply-To. */
const NAME_FIELD = "name";
const EMAIL_FIELD = "email";
const SUBJECT_FIELD = "subject";

/** Mail text around the fields. Localize to the site's language. */
const TEXT = {
  intro: `New inquiry via the contact form of ${SITE_NAME}.`,
  consentHeading: "Privacy policy acknowledgement",
  consent: "Consent",
  timestamp: "Received",
  // Sent by the form's hidden field `policyVersion`; see Phase 7 of the skill.
  policyVersion: "Policy version",
  notSent: "not sent",
  replyHint: "Reply to this message: Reply-To carries the visitor's address.",
  defaultSubject: "Contact",
};

/** Submissions faster than this (form on screen → sent) are treated as bots. */
const MIN_ELAPSED_MS = 1_500;

/**
 * Best-effort rate limit, per client IP, per isolate. Edge isolates are many and
 * short-lived, so this only stops a burst that keeps hitting the same isolate.
 * The real limit is a Shield rate-limit rule on the script's pull zone.
 */
const RATE_LIMIT_MAX = 5;
const RATE_LIMIT_WINDOW_MS = 10 * 60 * 1_000;

// ---------------------------------------------------------------------------
// Below here: generic. Changes belong in the skill's template, not per site.
// ---------------------------------------------------------------------------

// --- Mail providers. One adapter per provider's HTTPS send API; each provider's
// --- contract is documented in transactional-email-knowledge →
// --- references/email-providers/<provider>.md, section "HTTPS send API".
// --- To add one: add an adapter here, and that section to its provider note.

type Mail = { from: string; to: string; replyTo: string; subject: string; text: string };
type SendResult = { ok: true } | { ok: false; detail: string };
type Provider = {
  /** Edge Script secret holding the credential. */
  secret: string;
  send: (mail: Mail, credential: string) => Promise<SendResult>;
};

const SEND_TIMEOUT_MS = 10_000;

/** "Name <a@b>" → { name, email }; a bare address → { email }. */
function parseAddress(value: string): { name?: string; email: string } {
  const m = value.match(/^\s*(.*?)\s*<([^>]+)>\s*$/);
  return m ? { ...(m[1] ? { name: m[1].replace(/^"|"$/g, "") } : {}), email: m[2]! } : { email: value.trim() };
}

/**
 * The loggable part of a provider error: the HTTP status, plus the provider's
 * error code when it is a bare token. Never the raw body — a validation error
 * can echo back what was sent (an address, a subject), and rule 2 forbids
 * logging any submitted value.
 */
async function errorDetail(res: Response): Promise<string> {
  let code = "";
  try {
    const parsed = (await res.json()) as Record<string, unknown>;
    const candidate = parsed.code ?? parsed.error ?? parsed.error_code;
    if (typeof candidate === "string" && /^[A-Za-z0-9_.-]{1,64}$/.test(candidate)) code = ` ${candidate}`;
  } catch {
    // Not JSON, or no usable code: the status alone is the detail.
  }
  return `HTTP ${res.status}${code}`;
}

/** POSTs JSON; any 2xx is success. Failures report status and error code only. */
async function postJson(url: string, headers: Record<string, string>, body: unknown): Promise<SendResult> {
  try {
    const res = await fetch(url, {
      method: "POST",
      headers: { "content-type": "application/json", accept: "application/json", ...headers },
      body: JSON.stringify(body),
      // Without a timeout a wedged upstream leaves the visitor's form hanging.
      signal: AbortSignal.timeout(SEND_TIMEOUT_MS),
    });
    if (res.ok) return { ok: true };
    return { ok: false, detail: await errorDetail(res) };
  } catch (error) {
    return { ok: false, detail: error instanceof Error ? error.message : String(error) };
  }
}

/** UTF-8 text as base64. */
function base64(text: string): string {
  let binary = "";
  for (const byte of new TextEncoder().encode(text)) binary += String.fromCharCode(byte);
  return btoa(binary);
}

/** A header value as RFC 2047 encoded words, unless it is plain ASCII already. */
function encodeHeader(value: string): string {
  if (/^[\x20-\x7e]*$/.test(value) && !value.includes("=?")) return value;
  const words: string[] = [];
  let chunk = "";
  // By code point, so that no word ends inside a character; 45 bytes keep it under 75.
  for (const char of value) {
    if (new TextEncoder().encode(chunk + char).length > 45) {
      words.push(chunk);
      chunk = "";
    }
    chunk += char;
  }
  words.push(chunk);
  return words.map((word) => `=?UTF-8?B?${base64(word)}?=`).join("\r\n ");
}

/** Plain ASCII addresses only: nothing in them can add a second address or a header. */
const HEADER_ADDRESS_RE = /^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9.-]+$/;

function buildMessage(mail: Mail): string {
  const from = parseAddress(mail.from);
  const headers = [
    `From: ${from.name ? `${encodeHeader(from.name)} ` : ""}<${from.email}>`,
    `To: <${parseAddress(mail.to).email}>`,
    // An address left out here is still in the text of the mail.
    ...(HEADER_ADDRESS_RE.test(mail.replyTo) ? [`Reply-To: <${mail.replyTo}>`] : []),
    `Subject: ${encodeHeader(mail.subject)}`,
    `Date: ${new Date().toUTCString().replace("GMT", "+0000")}`,
    `Message-ID: <${crypto.randomUUID()}@${from.email.split("@")[1]}>`,
    "MIME-Version: 1.0",
    "Content-Type: text/plain; charset=utf-8",
    "Content-Transfer-Encoding: base64",
  ];
  const body = base64(mail.text.replace(/\r?\n/g, "\r\n")).match(/.{1,76}/g) ?? [];
  // No line can start with a dot: header lines do not, and base64 has none.
  return `${[...headers, "", ...body].join("\r\n")}\r\n.`;
}

/**
 * Hands one mail to an SMTP server. Failures report the step and the reply code only:
 * the server's text can repeat an address, and rule 2 forbids logging it.
 */
function sendSmtp(mail: Mail, password: string): Promise<SendResult> {
  const sender = parseAddress(mail.from).email;
  // Each step: the command to send, and the reply code that lets the next one follow.
  const steps: { name: string; command?: string; expect: number }[] = [
    { name: "greeting", expect: 220 },
    { name: "EHLO", command: `EHLO ${sender.split("@")[1]}`, expect: 250 },
    { name: "AUTH", command: `AUTH PLAIN ${base64(`\0${sender}\0${password}`)}`, expect: 235 },
    { name: "MAIL", command: `MAIL FROM:<${sender}>`, expect: 250 },
    { name: "RCPT", command: `RCPT TO:<${parseAddress(mail.to).email}>`, expect: 250 },
    { name: "DATA", command: "DATA", expect: 354 },
    { name: "message", command: buildMessage(mail), expect: 250 },
  ];
  return new Promise((resolve) => {
    let at = 0;
    let buffer = "";
    let settled = false;
    const finish = (result: SendResult) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (result.ok) socket.end("QUIT\r\n");
      else socket.destroy();
      resolve(result);
    };
    const fail = (reason: string) => finish({ ok: false, detail: `SMTP ${steps[at]!.name}: ${reason}` });
    // One limit for the whole exchange, so a server that trickles cannot outlast it.
    const timer = setTimeout(() => fail("timeout"), SEND_TIMEOUT_MS);
    const socket = tls.connect({ host: SMTP.host, port: SMTP.port, servername: SMTP.host });
    socket.on("error", (error: Error & { code?: string }) => fail(error.code ?? "connection error"));
    socket.on("close", () => fail("connection closed"));
    socket.on("data", (data: Uint8Array) => {
      buffer += new TextDecoder().decode(data);
      let end: number;
      while (!settled && (end = buffer.indexOf("\n")) !== -1) {
        const line = buffer.slice(0, end);
        buffer = buffer.slice(end + 1);
        // "250-…" announces more lines; "250 …" or a bare "250" is the last one.
        const code = line.match(/^(\d{3})(?: |\r?$)/)?.[1];
        if (!code) continue;
        if (Number(code) !== steps[at]!.expect) return fail(`code ${code}`);
        // The server has taken the mail: from here on it counts as sent.
        if (at === steps.length - 1) return finish({ ok: true });
        at += 1;
        socket.write(`${steps[at]!.command}\r\n`);
      }
    });
  });
}

const PROVIDERS = {
  // POST /v1/send, `x-lettermint-token`, `to`/`reply_to` are arrays, 202 on success.
  lettermint: {
    secret: "LETTERMINT_API_TOKEN",
    send: (mail, token) => {
      const route = process.env.LETTERMINT_ROUTE?.trim();
      return postJson("https://api.lettermint.co/v1/send", { "x-lettermint-token": token }, {
        from: mail.from,
        to: [mail.to],
        reply_to: [mail.replyTo],
        subject: mail.subject,
        text: mail.text,
        ...(route ? { route } : {}),
      });
    },
  },
  // POST /v3/smtp/email, `api-key` (an API key, NOT the SMTP key), objects not strings, 201 on success.
  brevo: {
    secret: "BREVO_API_KEY",
    send: (mail, apiKey) =>
      postJson("https://api.brevo.com/v3/smtp/email", { "api-key": apiKey }, {
        sender: parseAddress(mail.from),
        to: [parseAddress(mail.to)],
        replyTo: parseAddress(mail.replyTo),
        subject: mail.subject,
        textContent: mail.text,
      }),
  },
  // Any mailbox whose server takes mail over TLS on port 465; see SMTP above.
  smtp: {
    secret: "SMTP_PASSWORD",
    send: sendSmtp,
  },
} satisfies Record<string, Provider>;

type ProviderName = keyof typeof PROVIDERS;

const hits = new Map<string, number[]>();

function rateLimited(ip: string, now: number): number | null {
  const recent = (hits.get(ip) ?? []).filter((t) => now - t < RATE_LIMIT_WINDOW_MS);
  if (recent.length >= RATE_LIMIT_MAX) {
    hits.set(ip, recent);
    return Math.ceil((recent[0]! + RATE_LIMIT_WINDOW_MS - now) / 1000);
  }
  recent.push(now);
  hits.set(ip, recent);
  // Keep the map from growing without bound in a long-lived isolate.
  if (hits.size > 10_000) hits.clear();
  return null;
}

function corsHeaders(origin: string): Record<string, string> {
  return {
    "Access-Control-Allow-Origin": origin,
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Access-Control-Allow-Headers": "Content-Type, Accept",
    "Access-Control-Max-Age": "86400",
    Vary: "Origin",
  };
}

function json(payload: unknown, status: number, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      // The CDN in front must never cache an answer that names one origin.
      "cache-control": "no-store",
      ...headers,
    },
  });
}

/** Strips CR/LF so nothing a visitor typed can forge a mail header. */
function singleLine(value: string): string {
  return value.replace(/[\r\n]+/g, " ").trim();
}

async function readBody(request: Request): Promise<Record<string, string>> {
  const type = request.headers.get("content-type") ?? "";
  if (type.includes("application/json")) {
    const parsed = await request.json();
    const out: Record<string, string> = {};
    if (parsed && typeof parsed === "object") {
      for (const [k, v] of Object.entries(parsed)) {
        if (typeof v === "string" || typeof v === "number" || typeof v === "boolean") out[k] = String(v);
      }
    }
    return out;
  }
  const form = await request.formData();
  const out: Record<string, string> = {};
  for (const [k, v] of form.entries()) if (typeof v === "string") out[k] = v;
  return out;
}

type Issue = { field: string; message: string };

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

/** Validates and normalizes. Issues name fields, never echo values. */
function validate(raw: Record<string, string>): { values: Record<string, string>; issues: Issue[] } {
  const values: Record<string, string> = {};
  const issues: Issue[] = [];
  for (const f of FIELDS) {
    let v = raw[f.name] ?? "";
    v = f.kind === "multiline" ? v.trim() : v.replace(/\s+/g, " ").trim();
    if (!v) {
      if (f.required) issues.push({ field: f.name, message: "required" });
      continue;
    }
    if (v.length > f.max) issues.push({ field: f.name, message: `max ${f.max} characters` });
    else if (f.kind === "email" && !EMAIL_RE.test(v)) issues.push({ field: f.name, message: "invalid e-mail" });
    else values[f.name] = v;
  }
  // FormData sends "on" for a ticked checkbox and omits an unticked one.
  const consent = (raw.consent ?? "").toLowerCase();
  if (!consent || ["false", "off", "0"].includes(consent)) {
    issues.push({ field: "consent", message: "required" });
  }
  return { values, issues };
}

function formatTimestamp(date: Date): string {
  const paris = new Intl.DateTimeFormat("fr-FR", {
    timeZone: "Europe/Paris",
    dateStyle: "short",
    timeStyle: "medium",
  }).format(date);
  return `${date.toISOString()} (${paris} Europe/Paris)`;
}

function buildText(values: Record<string, string>, policyVersion: string | undefined, at: Date): string {
  const width = Math.max(...FIELDS.map((f) => f.label.length), TEXT.policyVersion.length) + 2;
  const pad = (label: string) => label.padEnd(width) + ": ";
  const lines: string[] = [TEXT.intro, ""];
  for (const f of FIELDS) {
    if (f.kind === "multiline" || values[f.name] === undefined) continue;
    lines.push(pad(f.label) + values[f.name]);
  }
  for (const f of FIELDS) {
    if (f.kind !== "multiline" || values[f.name] === undefined) continue;
    lines.push("", `${f.label}:`, "", values[f.name]!);
  }
  lines.push("", "—".repeat(30), TEXT.consentHeading, "");
  lines.push(pad(TEXT.consent) + "yes");
  lines.push(pad(TEXT.timestamp) + formatTimestamp(at));
  lines.push(pad(TEXT.policyVersion) + (policyVersion || TEXT.notSent));
  lines.push("", TEXT.replyHint);
  return lines.join("\n");
}

async function handle(request: Request): Promise<Response> {
  const origin = request.headers.get("origin");
  const target = origin !== null ? ORIGINS[origin] : undefined;

  // The stage and the recipient are keyed by Origin, so a request without an
  // allowed one has nowhere to go. Test with curl by sending `-H "Origin: …"`.
  if (!target) {
    return json({ ok: false, error: "origin_not_allowed" }, 403);
  }
  const cors = corsHeaders(origin!);

  if (request.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: { ...cors, "cache-control": "no-store" } });
  }
  if (request.method !== "POST") {
    return json({ ok: false, error: "method_not_allowed" }, 405, { ...cors, Allow: "POST, OPTIONS" });
  }

  // The documented source for standalone scripts first. Bunny replaces any
  // visitor-sent X-Real-IP with the real address.
  const { bunny } = request as Request & { bunny?: { clientIp?: string | null } };
  const ip = bunny?.clientIp ?? request.headers.get("x-real-ip") ?? "unknown-client";
  const retryAfter = rateLimited(ip, Date.now());
  if (retryAfter !== null) {
    console.warn(`[contact] rate limited`);
    return json({ ok: false, error: "rate_limited" }, 429, { ...cors, "Retry-After": String(retryAfter) });
  }

  let raw: Record<string, string>;
  try {
    raw = await readBody(request);
  } catch {
    return json({ ok: false, error: "unreadable_body" }, 400, cors);
  }

  const { values, issues } = validate(raw);
  if (issues.length > 0) {
    console.warn(`[contact] invalid payload fields=${issues.map((i) => i.field).join(",")}`);
    return json({ ok: false, error: "invalid_payload", details: issues }, 400, cors);
  }

  // Spam checks. Every one answers like a success on purpose: a bot that is told
  // what betrayed it comes back fixed.
  if ((raw.website ?? "").trim() !== "") {
    console.warn(`[contact] honeypot filled — dropped`);
    return json({ ok: true }, 200, cors);
  }
  // Absent counts as failed: the form always adds it at submit time. Judged here,
  // not in validate(), so a 400 never names a field the form's HTML lacks.
  const elapsed = Number.parseInt(raw.elapsedMs ?? "", 10);
  if (!Number.isFinite(elapsed) || elapsed < MIN_ELAPSED_MS) {
    console.warn(`[contact] too fast or no elapsedMs — dropped`);
    return json({ ok: true }, 200, cors);
  }

  const provider: Provider = PROVIDERS[MAIL_PROVIDER];
  const credential = process.env[provider.secret]?.trim();
  if (!credential) {
    console.error(`[contact] ${provider.secret} not set — cannot send`);
    return json({ ok: false, error: "mail_not_configured" }, 503, cors);
  }

  const marker = target.stage === "live" ? "" : `[${target.stage.toUpperCase()}] `;
  const who = singleLine(values[NAME_FIELD] ?? "");
  const topic = values[SUBJECT_FIELD] ?? TEXT.defaultSubject;
  const subject = singleLine(`${marker}[Contact ${SITE_NAME}] ${topic} — ${who}`).slice(0, 200);
  const policyVersion = raw.policyVersion ? singleLine(raw.policyVersion).slice(0, 100) : undefined;

  const result = await provider.send(
    {
      from: FROM,
      to: target.to,
      replyTo: singleLine(values[EMAIL_FIELD]!),
      subject,
      text: buildText(values, policyVersion, new Date()),
    },
    credential
  );

  if (!result.ok) {
    console.error(`[contact] send failed via ${MAIL_PROVIDER}: ${result.detail}`);
    return json({ ok: false, error: "mail_send_failed" }, 502, cors);
  }
  console.info(`[contact] relayed stage=${target.stage}`);
  return json({ ok: true }, 200, cors);
}

BunnySDK.net.http.serve(handle);
