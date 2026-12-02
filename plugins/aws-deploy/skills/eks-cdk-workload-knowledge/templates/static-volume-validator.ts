import { BackupClient, ListRecoveryPointsByResourceCommand } from '@aws-sdk/client-backup'
import { DescribeVolumesCommand, EC2Client } from '@aws-sdk/client-ec2'
import { GetCallerIdentityCommand, STSClient } from '@aws-sdk/client-sts'
import { fromTemporaryCredentials } from '@aws-sdk/credential-providers'
import * as fs from 'fs'
import * as path from 'path'
// stage.ts must export the Stage enum and getFluxEnvironmentDir(stage), mapping each stage to its
// directory under eks/cluster/flux/ (e.g. prod -> 'production', stage -> 'staging').
import { getFluxEnvironmentDir, Stage } from './stage'

// Synth-time checks of the EBS volumes behind static persistent volumes. They call AWS through the
// AWS SDK for JavaScript v3 (@aws-sdk/client-ec2, @aws-sdk/client-backup, @aws-sdk/client-sts,
// @aws-sdk/credential-providers), never by spawning the aws CLI, so CI images need no aws CLI.
// Call validateReferencedVolumes() at the end of the CDK entry point, after app.synth(), and only in
// the execution without missing context lookups, so that the checks run once per synth:
//
//   const assembly = app.synth()
//   if (!assembly.manifest.missing?.length) {
//     validateReferencedVolumes(env.account, env.region).catch((error: unknown) => {
//       console.error(error instanceof Error ? error.message : error)
//       process.exit(1)
//     })
//   }

const repoRoot = path.resolve(__dirname, '../..')
const fluxDir = path.join(repoRoot, 'eks', 'cluster', 'flux') // nosemgrep: path-join-resolve-traversal

// A static volume must have a recovery point younger than this, unless the volume itself is younger.
// Two days leave room for one skipped or late daily backup before synth starts failing.
export const MAX_RECOVERY_POINT_AGE_MS = 48 * 60 * 60 * 1000

export interface ReferencedVolumeId {
  // Flux postBuild variable, e.g. 'grafana_volume_id'
  variable: string
  // EBS volume id, e.g. 'vol-0abc123...'
  volumeId: string
  // Path of the Flux file relative to the repository root
  file: string
}

function collectFluxYamlFiles(dir: string): string[] {
  if (!fs.existsSync(dir)) return []
  return fs
    .readdirSync(dir, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile() && entry.name.endsWith('.yaml'))
    .map((entry) => path.join(entry.parentPath, entry.name)) // nosemgrep: path-join-resolve-traversal
}

/**
 * Returns every `*_volume_id` postBuild variable referenced by the Flux Kustomizations under
 * eks/cluster/flux/ (or only those of one stage when given), skipping commented-out lines.
 */
export function collectReferencedVolumeIds(stage?: Stage): ReferencedVolumeId[] {
  const dir = stage ? path.join(fluxDir, getFluxEnvironmentDir(stage)) : fluxDir // nosemgrep: path-join-resolve-traversal
  const entries: ReferencedVolumeId[] = []
  const commentedLine = /^\s*#/
  const pattern = /\b(\w+_volume_id)\s*:\s*"?(vol-[a-f0-9]+)"?\b/g
  for (const file of collectFluxYamlFiles(dir)) {
    const lines = fs.readFileSync(file, 'utf-8').split('\n')
    for (const line of lines) {
      if (commentedLine.test(line)) continue
      pattern.lastIndex = 0
      let match: RegExpExecArray | null
      while ((match = pattern.exec(line)) !== null) {
        entries.push({ variable: match[1], volumeId: match[2], file: path.relative(repoRoot, file) })
      }
    }
  }
  return entries
}

/**
 * Returns the EBS volume id that the given stage's Flux Kustomizations assign to `variable`, or
 * undefined when the variable is absent or commented out (e.g. an app not deployed to that stage).
 */
export function findReferencedVolumeId(stage: Stage, variable: string): string | undefined {
  const volumeIds = new Set(
    collectReferencedVolumeIds(stage)
      .filter((entry) => entry.variable === variable)
      .map((entry) => entry.volumeId),
  )
  if (volumeIds.size > 1) {
    throw new Error(
      `Flux variable ${variable} is assigned more than one EBS volume id for stage ${stage}: ${
        [...volumeIds].join(', ')
      }`,
    )
  }
  return [...volumeIds][0]
}

/**
 * Returns the `*_volume_id` entries of one app for the given stage, i.e. those in the stage's Flux
 * Kustomization file named after the app (`<app>.yaml`, or `<app>-<stage>.yaml` where one
 * environment directory holds several stages). Empty where the app is not deployed or its volume ids are commented out.
 */
export function collectReferencedVolumeIdsOfApp(stage: Stage, app: string): ReferencedVolumeId[] {
  const fileNames = [`${app}.yaml`, `${app}-${stage}.yaml`]
  return collectReferencedVolumeIds(stage).filter((entry) => fileNames.includes(path.basename(entry.file)))
}

/**
 * Decides whether a static volume is protected: it has a recovery point younger than
 * MAX_RECOVERY_POINT_AGE_MS, or it is itself that young (its first backup may still be pending).
 */
export function isVolumeBackupCurrent(
  volumeCreateTime: Date,
  latestRecoveryPoint: Date | undefined,
  now: Date,
): boolean {
  const cutoff = now.getTime() - MAX_RECOVERY_POINT_AGE_MS
  if (volumeCreateTime.getTime() > cutoff) return true
  return latestRecoveryPoint !== undefined && latestRecoveryPoint.getTime() > cutoff
}

// The minimal client surface the checks use, so that tests can pass stubs instead of AWS clients
export interface Ec2Api {
  send(command: DescribeVolumesCommand): Promise<{
    Volumes?: Array<{ VolumeId?: string; CreateTime?: Date }>
    NextToken?: string
  }>
}
export interface BackupApi {
  send(command: ListRecoveryPointsByResourceCommand): Promise<{
    RecoveryPoints?: Array<{ CreationDate?: Date; Status?: string }>
    NextToken?: string
  }>
}
export interface VolumeCheckClients {
  ec2: Ec2Api
  backup: BackupApi
}

export type CredentialProvider = ReturnType<typeof fromTemporaryCredentials>

export function lookupRoleArn(account: string, region: string): string {
  return `arn:aws:iam::${account}:role/cdk-hnb659fds-lookup-role-${account}-${region}`
}

/**
 * Creates the AWS clients for the checks, authenticated as the CDK bootstrap lookup role
 * (cdk-hnb659fds-lookup-role-<account>-<region>) where it can be assumed, otherwise with the default
 * credential provider chain.
 *
 * The lookup role is what the CDK itself uses for synth-time lookups. It carries the AWS managed
 * ReadOnlyAccess policy (minus kms:Decrypt), trusts the account, and every principal allowed to
 * deploy with the CDK may assume it (sts:AssumeRole on role/cdk-*) - so the CI deploy user needs no
 * grant for ec2:DescribeVolumes or backup:ListRecoveryPointsByResource of its own. Assuming it always, not only in CI, keeps the checks
 * read-only whatever the ambient credentials are and runs the same code path locally and in CI.
 * Falling back to the default chain when the role cannot be assumed (e.g. an environment not
 * bootstrapped with the default qualifier) cannot hide anything: the checks then fail on their first
 * AWS error instead of skipping.
 *
 * The fallback credentials must belong to the account being checked, or every volume would be reported
 * as missing although it exists: DescribeVolumes answers for the caller's own account. This is not
 * hypothetical - `cdk synth --profile <p>` does not hand the profile to the app, so the app sees the
 * default profile, which may be another account's. The fallback therefore fails unless
 * GetCallerIdentity names the expected account.
 *
 * fromTemporaryCredentials is lazy, so the role is assumed once up front: only then is the fallback
 * decision real rather than deferred to the first API call.
 */
export async function createVolumeCheckClients(
  account: string,
  region: string,
  createLookupRoleCredentials: (roleArn: string) => CredentialProvider = (roleArn) =>
    fromTemporaryCredentials({
      params: { RoleArn: roleArn, RoleSessionName: 'static-volume-validator' },
      clientConfig: { region },
    }),
  createClients: (credentials: CredentialProvider | undefined) => VolumeCheckClients = (credentials) => ({
    ec2: new EC2Client({ region, credentials }),
    backup: new BackupClient({ region, credentials }),
  }),
  getDefaultCallerAccount: () => Promise<string | undefined> = async () =>
    (await new STSClient({ region }).send(new GetCallerIdentityCommand({}))).Account,
): Promise<VolumeCheckClients> {
  const roleArn = lookupRoleArn(account, region)
  const lookupRoleCredentials = createLookupRoleCredentials(roleArn)
  try {
    await lookupRoleCredentials()
    console.log(`\nUsing the CDK lookup role ${roleArn} for the EBS volume checks`)
    return createClients(lookupRoleCredentials)
  } catch (error) {
    console.warn(
      `\nCould not assume the CDK lookup role ${roleArn}, using the default AWS credentials for the EBS volume`
        + ` checks: ${errorMessage(error)}`,
    )
  }
  let callerAccount: string | undefined
  try {
    callerAccount = await getDefaultCallerAccount()
  } catch (error) {
    throw new Error(`Could not identify the default AWS credentials for the EBS volume checks: ${errorMessage(error)}`)
  }
  if (callerAccount !== account) {
    throw new Error(
      `The default AWS credentials belong to AWS account ${callerAccount}, not to ${account}, so the EBS volumes`
        + ` of ${account} cannot be checked with them. Use credentials of account ${account}, e.g. by setting`
        + ' AWS_PROFILE rather than passing --profile to the cdk command, which does not reach the app.',
    )
  }
  return createClients(undefined)
}

function errorMessage(error: unknown): string {
  if (error instanceof Error) return `${error.name}: ${error.message}`
  return String(error)
}

// EC2 accepts at most 200 values per filter
const DESCRIBE_VOLUMES_BATCH_SIZE = 200

/**
 * Returns the creation time of each of the given volumes that exists; absent ids do not exist.
 *
 * The ids are passed as a volume-id filter rather than as VolumeIds: with VolumeIds, a single unknown
 * id fails the whole call with InvalidVolume.NotFound, and telling which ids are missing would mean
 * parsing the error message or retrying one id at a time. A filter simply omits unknown ids, while
 * any other failure (AccessDenied, expired credentials, ...) still fails the call with its real error.
 */
export async function describeVolumeCreateTimes(ec2: Ec2Api, volumeIds: string[]): Promise<Map<string, Date>> {
  const createTimes = new Map<string, Date>()
  const uniqueVolumeIds = [...new Set(volumeIds)]
  for (let i = 0; i < uniqueVolumeIds.length; i += DESCRIBE_VOLUMES_BATCH_SIZE) {
    const batch = uniqueVolumeIds.slice(i, i + DESCRIBE_VOLUMES_BATCH_SIZE)
    let nextToken: string | undefined
    do {
      const output = await ec2.send(
        new DescribeVolumesCommand({ Filters: [{ Name: 'volume-id', Values: batch }], NextToken: nextToken }),
      )
      for (const volume of output.Volumes ?? []) {
        if (volume.VolumeId && volume.CreateTime) createTimes.set(volume.VolumeId, volume.CreateTime)
      }
      nextToken = output.NextToken
    } while (nextToken)
  }
  return createTimes
}

/** Returns the creation time of the latest completed recovery point of a resource, if any. */
export async function latestRecoveryPoint(backupApi: BackupApi, resourceArn: string): Promise<Date | undefined> {
  let latest: Date | undefined
  let nextToken: string | undefined
  do {
    const output = await backupApi.send(
      new ListRecoveryPointsByResourceCommand({ ResourceArn: resourceArn, NextToken: nextToken }),
    )
    for (const recoveryPoint of output.RecoveryPoints ?? []) {
      if (recoveryPoint.Status !== 'COMPLETED' && recoveryPoint.Status !== 'AVAILABLE') continue
      if (recoveryPoint.CreationDate && (!latest || recoveryPoint.CreationDate > latest)) {
        latest = recoveryPoint.CreationDate
      }
    }
    nextToken = output.NextToken
  } while (nextToken)
  return latest
}

/**
 * Fails when an EBS volume referenced by Flux does not exist (existence check), or has no AWS Backup
 * recovery point younger than 48 h although it is older than that (backup check). AWS Backup reports
 * a plan whose selection matches nothing as successful with zero jobs, so a selection that silently
 * stopped matching a volume (typically after it was re-created from a snapshot) is otherwise noticed
 * only when a restore is needed. Read-only: DescribeVolumes and ListRecoveryPointsByResource.
 */
export async function checkReferencedVolumes(
  entries: ReferencedVolumeId[],
  clients: VolumeCheckClients,
  account: string,
  region: string,
  now: Date,
): Promise<void> {
  console.log(
    `\nValidating ${entries.length} EBS volume IDs referenced by static persistent volumes in account ${account}...`,
  )
  let createTimes: Map<string, Date>
  try {
    createTimes = await describeVolumeCreateTimes(
      clients.ec2,
      entries.map((entry) => entry.volumeId),
    )
  } catch (error) {
    // AccessDenied, expired credentials, throttling, ... - not evidence that a volume is missing
    throw new Error(`Could not check the EBS volumes referenced in eks/cluster/flux/: ${errorMessage(error)}`)
  }

  const missing: string[] = []
  for (const { variable, volumeId, file } of entries) {
    if (createTimes.has(volumeId)) {
      console.log(`  ✓ ${variable}: ${volumeId}`)
    } else {
      console.error(`  ✗ ${variable}: ${volumeId} — NOT FOUND in account ${account} (${file})`)
      missing.push(`  ${variable}: ${volumeId} (${file})`)
    }
  }
  if (missing.length > 0) {
    throw new Error(
      `EBS volume IDs referenced by static persistent volumes do not exist in AWS account ${account}:\n`
        + missing.join('\n')
        + '\n\nUpdate the volume IDs in the postBuild.substitute blocks in eks/cluster/flux/'
        + ' to match the actual EBS volumes, or restore them from a snapshot.',
    )
  }
  console.log('  All EBS volume IDs verified ✓')

  console.log(
    `\nValidating that ${entries.length} static persistent volumes have an AWS Backup recovery point younger than 48 h...`,
  )
  const unprotected: string[] = []
  for (const { variable, volumeId, file } of entries) {
    const createTime = createTimes.get(volumeId) as Date
    let latest: Date | undefined
    try {
      latest = await latestRecoveryPoint(clients.backup, `arn:aws:ec2:${region}:${account}:volume/${volumeId}`)
    } catch (error) {
      throw new Error(
        `Could not list the AWS Backup recovery points of EBS volume ${volumeId} (${variable}, ${file}): `
          + errorMessage(error),
      )
    }
    const describeLatest = latest ? `latest recovery point ${latest.toISOString()}` : 'no recovery point at all'
    if (isVolumeBackupCurrent(createTime, latest, now)) {
      console.log(`  ✓ ${variable}: ${volumeId} — ${describeLatest}`)
    } else {
      console.error(`  ✗ ${variable}: ${volumeId} — ${describeLatest} (${file})`)
      unprotected.push(
        `  ${variable}: ${volumeId} — ${describeLatest}, volume created ${createTime.toISOString()} (${file})`,
      )
    }
  }
  if (unprotected.length > 0) {
    throw new Error(
      `EBS volumes referenced by static persistent volumes have no AWS Backup recovery point younger than 48 h`
        + ` in AWS account ${account}:\n`
        + unprotected.join('\n')
        + '\n\nThe likely cause is that the backup plan selection of the owning *-backup-<stage> stack does not'
        + ' match the volume, e.g. after the volume was re-created from a snapshot: volumes created by hand lack'
        + ' the kubernetes.io/created-for/pvc/namespace tag that the EBS CSI driver sets and that most'
        + ' selections rely on. Select the volume by ARN in that stack with staticVolumeBackupResources(),'
        + ' redeploy it, and check the backup jobs of the plan with'
        + ' "aws backup list-backup-jobs --by-resource-arn <arn>".',
    )
  }
  console.log('  All static persistent volumes have a recent recovery point ✓')
}

/**
 * Entry point for the CDK app: validates every `*_volume_id` referenced under eks/cluster/flux/ (see
 * checkReferencedVolumes). Skipped only when no AWS account is configured (AWS_ACCOUNT_ID unset):
 * missing credentials or any other AWS error fail the synth, because a check that skips silently
 * protects nothing.
 */
export async function validateReferencedVolumes(account: string | undefined, region: string): Promise<void> {
  if (!account) return
  const entries = collectReferencedVolumeIds()
  if (entries.length === 0) return
  const clients = await createVolumeCheckClients(account, region)
  await checkReferencedVolumes(entries, clients, account, region, new Date())
}
