// The Bunny SDK is imported by URL, because the script is uploaded without a build step.
// TypeScript does not fetch URLs, so the function the script uses is declared here. Keep
// the version equal to the one in the script's import.
declare module "https://esm.sh/@bunny.net/edgescript-sdk@0.13.0" {
  export const net: {
    http: { serve(handler: (request: Request) => Response | Promise<Response>): void };
  };
}
