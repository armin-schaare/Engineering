'use strict';

// Maps the bound S3 object-storage CUPS onto the S3_* / S3_WORM_* env vars the
// app and worker expect. Provisioned by the stackit-object-storage-bucket skill,
// which stores {endpoint, accessKey, secretKey, bucket, region} in each CUPS.
//
// Convention — identifies services by name suffix:
//   *-s3        → S3_*       (main document store)
//   *-s3-worm   → S3_WORM_*  (immutable / WORM audit store)
//
// The two suffixes MUST be distinct: a worm CUPS named "<space>-s3-worm" is
// matched by the worm rule; a main CUPS named "<space>-s3" by the main rule.
// Naming a worm CUPS "...-s3" (so it also ends in -s3) makes the two ambiguous —
// keep worm CUPS on the "-s3-worm" suffix.
//
// Usage in scripts/cf-start.js (after the DB block, before requiring the server):
//   require('./cf-s3-credentials')();
//
// Credential rotation (no code redeploy needed):
//   cf update-user-provided-service <space>-s3 -p '{"endpoint":"https://object.storage.eu01.onstackit.cloud","accessKey":"...","secretKey":"...","bucket":"...","region":"eu01"}'
//   cf restart <app>   # restage only if the build reads the credentials

module.exports = function applyS3Credentials() {
  const ups = (JSON.parse(process.env.VCAP_SERVICES || '{}')['user-provided']) || [];

  const main = ups.find(s => /-s3$/.test(s.name));
  const worm = ups.find(s => /-s3-worm$/.test(s.name));

  if (main && main.credentials) {
    const c = main.credentials;
    process.env.S3_ENDPOINT    = c.endpoint;
    process.env.S3_ACCESS_KEY  = c.accessKey;
    process.env.S3_SECRET_KEY  = c.secretKey;
    process.env.S3_BUCKET_NAME = c.bucket;
    if (c.region) process.env.S3_REGION = c.region;
    console.log(`[cf-s3-credentials] S3_* set from CUPS '${main.name}' (bucket ${c.bucket}).`);
  } else {
    console.log('[cf-s3-credentials] INFO: no "*-s3" CUPS bound — S3_* not set from VCAP_SERVICES.');
  }

  if (worm && worm.credentials) {
    const c = worm.credentials;
    process.env.S3_WORM_ENDPOINT    = c.endpoint;
    process.env.S3_WORM_ACCESS_KEY  = c.accessKey;
    process.env.S3_WORM_SECRET_KEY  = c.secretKey;
    process.env.S3_WORM_BUCKET_NAME = c.bucket;
    console.log(`[cf-s3-credentials] S3_WORM_* set from CUPS '${worm.name}' (bucket ${c.bucket}).`);
  }
};
