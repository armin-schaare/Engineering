// platform-url.ts — base URL of the Platform Service for backend calls.
//
// Worker-safe: no 'server-only', no 'next/headers' — imported by the user plane
// (platform-token.ts) and by the service identity (platform-service-token.ts) alike.
//
// Internal apps.internal URL from VCAP_SERVICES for backend calls; PLATFORM_URL only as a
// local-dev fallback. The IdP (login + token endpoint) is always external. Ops scripts do not
// use this: they usually run outside the container and pass the public route explicitly
// (platform-admin-token.ts → adminConfiguration).

/**
 * The PS base URL, or '' when neither VCAP_SERVICES nor PLATFORM_URL provides one. No
 * hardcoded default and no throw here: callers fail fast on the first real call instead,
 * so the mock/dev path — which never calls the SDK — keeps working.
 */
export function platformServiceUrl(): string {
  try {
    const vcap = JSON.parse(process.env.VCAP_SERVICES ?? '{}') as {
      'user-provided'?: Array<{ name: string; credentials?: { url?: string } }>;
    };
    const svc = vcap['user-provided']?.find(s => /platform/i.test(s.name) && s.credentials?.url);
    if (svc?.credentials?.url) {
      return svc.credentials.url; // http://platform-<stage>.apps.internal:<port>
    }
  } catch {
    // VCAP_SERVICES absent/unparsable → fall through to the env fallback
  }
  return process.env.PLATFORM_URL ?? '';
}
