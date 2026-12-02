import * as cdk from 'aws-cdk-lib'
import * as ssm from 'aws-cdk-lib/aws-ssm'
import { Construct } from 'constructs'

// SSM parameter published by UptimeCheckMonitorProviderBlock in the infrastructure repository's
// account-wide stack.
const SERVICE_TOKEN_PARAMETER_NAME = 'UPTIME_CHECK_MONITOR_SERVICE_TOKEN'

// Kuvasz integrations that receive this repository's alerts, in their "{type}:{name}" form, e.g.
// 'slack:<team-channel>'. Defined in the Kuvasz configuration; one per team, not per monitor.
const DEFAULT_INTEGRATIONS = ['slack:<team-channel>']

// Bump to force every monitor of this repository to be registered again: CloudFormation invokes the
// provider only on a property diff, so a monitor missed while Kuvasz was unavailable, or lost with
// Kuvasz's own data, comes back only through a change here.
const REREGISTER_TRIGGER = '<yyyy-mm-dd>-<reason>'

export interface UptimeCheckMonitorBlockProps {
  // The monitored public host (FQDN). Monitor names are unique across the whole Kuvasz instance, and
  // the handler matches monitors by name, so two stacks registering the same name manage, and on
  // deletion remove, one and the same monitor.
  monitorName: string
  // The endpoint whose answer proves the app healthy, usually the path of its own readiness probe
  monitorUrl: string
  // Defaults to the provider's service token from SSM. Must be passed directly in the account-wide
  // stack that creates the provider: CloudFormation resolves an SSM parameter reference before
  // creating any resource, so that stack's first deploy would not find the parameter.
  serviceToken?: string
  integrations?: string[]
  uptimeCheckIntervalSeconds?: number
  sslCheckEnabled?: boolean
  // Consecutive failed checks before the monitor goes DOWN. Kuvasz defaults to 1, which at a 60s
  // interval turns every pod restart into an alert.
  failureCountThreshold?: number
  // Days before expiry that SSL_WILL_EXPIRE fires. Kuvasz defaults to 30 -- exactly where
  // cert-manager renews a 90-day certificate, so the event would fire on every renewal.
  sslExpiryThresholdDays?: number
  // Defaults to Kuvasz's own default (any 2xx) when omitted
  expectedStatusCodes?: number[]
  // Defaults to true (Kuvasz's own default) when omitted
  followRedirects?: boolean
  // Asserts a substring in the response body, for endpoints whose status code alone does not prove
  // health (e.g. a WebSocket server that answers plain HTTP with 404 either way)
  expectedKeyword?: string
}

// Registers an HTTP uptime monitor for a public host in the central Kuvasz instance. A thin
// cdk.CustomResource: the handler, its IAM grant and the Kuvasz API key live once per account in
// UptimeCheckMonitorProviderBlock, so nothing here needs porting when the handler changes.
//
// Key the construct id on the host (`uptime-check-monitor-${host}`): a host change then replaces the
// resource, and the Delete of the old one removes the old monitor. With a fixed id, the Update would
// register the new name and leave the old monitor behind in Kuvasz.
export class UptimeCheckMonitorBlock extends Construct {
  constructor(scope: Construct, id: string, props: UptimeCheckMonitorBlockProps) {
    super(scope, id)

    // 'monitor', not the 'customresource' of the per-repository copies this block replaces: the
    // differing logical id makes the switch a new resource instead of an update of the old one, which
    // CloudFormation refuses because a custom resource's ServiceToken cannot change.
    new cdk.CustomResource(this, 'monitor', {
      serviceToken: props.serviceToken ?? ssm.StringParameter.valueForStringParameter(this, SERVICE_TOKEN_PARAMETER_NAME),
      resourceType: 'Custom::UptimeCheckMonitor',
      // Every property the handler requires is always sent; the handler defaults nothing.
      properties: {
        MonitorName: props.monitorName,
        MonitorUrl: props.monitorUrl,
        UptimeCheckInterval: props.uptimeCheckIntervalSeconds ?? 60,
        SslCheckEnabled: props.sslCheckEnabled ?? true,
        FailureCountThreshold: props.failureCountThreshold ?? 3,
        SslExpiryThreshold: props.sslExpiryThresholdDays ?? 14,
        Integrations: props.integrations ?? DEFAULT_INTEGRATIONS,
        ...(props.expectedStatusCodes ? { ExpectedStatusCodes: props.expectedStatusCodes } : {}),
        ...(props.followRedirects !== undefined ? { FollowRedirects: props.followRedirects } : {}),
        ...(props.expectedKeyword ? { ExpectedKeyword: props.expectedKeyword } : {}),
        ReregisterTrigger: REREGISTER_TRIGGER,
      },
    })
  }
}
