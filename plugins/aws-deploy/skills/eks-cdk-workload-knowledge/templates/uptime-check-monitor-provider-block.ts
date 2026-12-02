import * as cdk from 'aws-cdk-lib'
import * as iam from 'aws-cdk-lib/aws-iam'
import * as lambda from 'aws-cdk-lib/aws-lambda'
import * as logs from 'aws-cdk-lib/aws-logs'
import * as ssm from 'aws-cdk-lib/aws-ssm'
import * as customresources from 'aws-cdk-lib/custom-resources'
import { Construct } from 'constructs'
import * as path from 'path'

// SSM parameter through which consumers in other repositories of the same account find the provider.
export const UPTIME_CHECK_MONITOR_SERVICE_TOKEN_PARAMETER_NAME = 'UPTIME_CHECK_MONITOR_SERVICE_TOKEN'
const UPTIME_CHECK_MONITOR_FUNCTION_NAME = 'uptime-check-monitor-provider'

export interface UptimeCheckMonitorProviderBlockProps {
  // Base URL of the central Kuvasz instance
  kuvaszBaseUrl: string
  // SSM SecureString parameter holding the Kuvasz API key, created in this account (ParameterBlock)
  apiKeyParameterName: string
  // Read access to that parameter (ParameterBlock.accessPolicy)
  apiKeyParameterAccessPolicy: iam.IManagedPolicy
}

// The one custom-resource provider that registers uptime monitors in Kuvasz, deployed once per AWS
// account by the account-wide (cluster *-all) stack of the infrastructure repository. Every
// UptimeCheckMonitorBlock in the account, whatever repository it lives in, is a cdk.CustomResource
// pointing at this provider's service token, so the handler, its IAM grant and its fixes exist exactly
// once per account instead of once per monitor and repository.
//
// Removing this block while monitors still reference it breaks every consuming stack's next update or
// deletion: CloudFormation can no longer invoke the provider.
export class UptimeCheckMonitorProviderBlock extends Construct {
  readonly serviceToken: string

  constructor(scope: Construct, id: string, props: UptimeCheckMonitorProviderBlockProps) {
    super(scope, id)

    const handlerFunction = new lambda.Function(this, 'function', {
      // Fixed names are safe, since the block exists once per account, and they make the function's
      // log findable from any repository: /aws/lambda/uptime-check-monitor-provider
      functionName: UPTIME_CHECK_MONITOR_FUNCTION_NAME,
      code: lambda.Code.fromAsset(path.join(__dirname, './uptime-check-monitor-function')),
      runtime: lambda.Runtime.PYTHON_3_12,
      handler: 'handler.on_event',
      // Two Kuvasz requests of at most 10s each plus the SSM read; see request() in the handler.
      timeout: cdk.Duration.seconds(30),
      environment: {
        KUVASZ_BASE_URL: props.kuvaszBaseUrl,
        API_KEY_PARAMETER_NAME: props.apiKeyParameterName,
      },
      // The WARNING lines of a monitor that could not be registered end up here, so keep them long
      // enough to be found after the deploy that produced them.
      logGroup: new logs.LogGroup(this, 'function-loggroup', {
        logGroupName: `/aws/lambda/${UPTIME_CHECK_MONITOR_FUNCTION_NAME}`,
        retention: logs.RetentionDays.ONE_MONTH,
        removalPolicy: cdk.RemovalPolicy.DESTROY,
      }),
    })
    handlerFunction.role!.addManagedPolicy(props.apiKeyParameterAccessPolicy)

    const provider = new customresources.Provider(this, 'provider', {
      onEventHandler: handlerFunction,
      logGroup: new logs.LogGroup(this, 'provider-loggroup', {
        retention: logs.RetentionDays.ONE_WEEK,
        removalPolicy: cdk.RemovalPolicy.DESTROY,
      }),
    })
    this.serviceToken = provider.serviceToken

    new ssm.StringParameter(this, 'service-token-parameter', {
      parameterName: UPTIME_CHECK_MONITOR_SERVICE_TOKEN_PARAMETER_NAME,
      stringValue: provider.serviceToken,
      description: 'Service token of the uptime-check monitor provider; see UptimeCheckMonitorBlock',
    })
  }
}
