// Unit tests for templates/static-volume-validator.ts; copy to cdk/test/. The AWS clients are replaced by
// hand-written stubs of the Ec2Api / BackupApi interfaces (no AWS mocking library), and
// createVolumeCheckClients() gets its credential and client factories injected, so no test calls AWS.
// Ids and the account are fake.
import { ListRecoveryPointsByResourceCommand } from '@aws-sdk/client-backup'
import { DescribeVolumesCommand } from '@aws-sdk/client-ec2'
import {
  BackupApi,
  checkReferencedVolumes,
  createVolumeCheckClients,
  CredentialProvider,
  describeVolumeCreateTimes,
  Ec2Api,
  latestRecoveryPoint,
  ReferencedVolumeId,
  VolumeCheckClients,
} from '../lib/static-volume-validator'

const account = '123456789012'
const region = 'eu-central-1'
const now = new Date('2026-09-30T12:00:00Z')
const hoursAgo = (hours: number) => new Date(now.getTime() - hours * 60 * 60 * 1000)

function awsError(name: string, message: string): Error {
  const error = new Error(message)
  error.name = name
  return error
}

// Stub of the EC2 API: answers DescribeVolumes (volume-id filter) from a map of existing volumes
function ec2Stub(volumes: Record<string, Date>, failure?: Error): Ec2Api & { commands: DescribeVolumesCommand[] } {
  const commands: DescribeVolumesCommand[] = []
  return {
    commands,
    async send(command: DescribeVolumesCommand) {
      commands.push(command)
      if (failure) throw failure
      const requested = command.input.Filters?.find((filter) => filter.Name === 'volume-id')?.Values ?? []
      return {
        Volumes: requested.filter((id) => id in volumes).map((id) => ({ VolumeId: id, CreateTime: volumes[id] })),
      }
    },
  }
}

// Stub of the Backup API: answers ListRecoveryPointsByResource from a map of volume id -> recovery points
function backupStub(
  recoveryPoints: Record<string, Array<{ CreationDate: Date; Status: string }>>,
  failure?: Error,
): BackupApi {
  return {
    async send(command: ListRecoveryPointsByResourceCommand) {
      if (failure) throw failure
      const volumeId = (command.input.ResourceArn ?? '').split('/').pop() as string
      return { RecoveryPoints: recoveryPoints[volumeId] ?? [] }
    },
  }
}

const entry = (volumeId: string): ReferencedVolumeId => ({
  variable: `${volumeId.replace('-', '_')}_volume_id`,
  volumeId,
  file: 'eks/cluster/flux/production/apps/app.yaml',
})

beforeEach(() => {
  jest.spyOn(console, 'log').mockImplementation(() => undefined)
  jest.spyOn(console, 'error').mockImplementation(() => undefined)
  jest.spyOn(console, 'warn').mockImplementation(() => undefined)
})
afterEach(() => jest.restoreAllMocks())

describe('createVolumeCheckClients', () => {
  const clients = { ec2: ec2Stub({}), backup: backupStub({}) }
  const lookupRoleDenied = () => async () => {
    throw awsError('AccessDenied', 'not authorized to perform: sts:AssumeRole')
  }

  test('uses the CDK lookup role when it can be assumed', async () => {
    const lookupRole: CredentialProvider = jest.fn(async () => ({ accessKeyId: 'a', secretAccessKey: 's' }))
    const createClients = jest.fn<VolumeCheckClients, [CredentialProvider | undefined]>(() => clients)

    await createVolumeCheckClients(account, region, (roleArn) => {
      expect(roleArn).toBe(`arn:aws:iam::${account}:role/cdk-hnb659fds-lookup-role-${account}-${region}`)
      return lookupRole
    }, createClients)

    expect(lookupRole).toHaveBeenCalledTimes(1)
    expect(createClients).toHaveBeenCalledWith(lookupRole)
    expect(console.warn).not.toHaveBeenCalled()
  })

  test('falls back to the default credential chain with a warning when the role cannot be assumed', async () => {
    const createClients = jest.fn<VolumeCheckClients, [CredentialProvider | undefined]>(() => clients)

    await createVolumeCheckClients(account, region, lookupRoleDenied, createClients, async () => account)

    expect(createClients).toHaveBeenCalledWith(undefined)
    expect(console.warn).toHaveBeenCalledWith(expect.stringContaining('AccessDenied: not authorized'))
  })

  test('fails when the default credentials belong to another account', async () => {
    const createClients = jest.fn<VolumeCheckClients, [CredentialProvider | undefined]>(() => clients)

    await expect(
      createVolumeCheckClients(account, region, lookupRoleDenied, createClients, async () => '210987654321'),
    ).rejects.toThrow(/belong to AWS account 210987654321, not to 123456789012/)
    expect(createClients).not.toHaveBeenCalled()
  })

  test('fails with the real error when the default credentials cannot be identified', async () => {
    await expect(
      createVolumeCheckClients(account, region, lookupRoleDenied, () => clients, async () => {
        throw awsError('CredentialsProviderError', 'Could not load credentials from any providers')
      }),
    ).rejects.toThrow(/Could not identify .*CredentialsProviderError: Could not load credentials/)
  })
})

describe('describeVolumeCreateTimes', () => {
  test('asks for all ids in one filtered call and omits unknown ids', async () => {
    const ec2 = ec2Stub({ 'vol-a': hoursAgo(100) })
    const createTimes = await describeVolumeCreateTimes(ec2, ['vol-a', 'vol-b', 'vol-a'])

    expect(ec2.commands).toHaveLength(1)
    expect(ec2.commands[0].input.Filters).toEqual([{ Name: 'volume-id', Values: ['vol-a', 'vol-b'] }])
    expect(ec2.commands[0].input.VolumeIds).toBeUndefined()
    expect([...createTimes.keys()]).toEqual(['vol-a'])
  })

  test('follows NextToken', async () => {
    const pages = [
      { Volumes: [{ VolumeId: 'vol-a', CreateTime: hoursAgo(1) }], NextToken: 'next' },
      { Volumes: [{ VolumeId: 'vol-b', CreateTime: hoursAgo(2) }] },
    ]
    const ec2: Ec2Api = { send: jest.fn(async () => pages.shift() ?? {}) }
    expect([...(await describeVolumeCreateTimes(ec2, ['vol-a', 'vol-b'])).keys()]).toEqual(['vol-a', 'vol-b'])
    expect(ec2.send).toHaveBeenCalledTimes(2)
  })
})

describe('latestRecoveryPoint', () => {
  test('returns the newest completed or available recovery point across pages', async () => {
    const pages = [
      {
        RecoveryPoints: [
          { CreationDate: hoursAgo(30), Status: 'COMPLETED' },
          { CreationDate: hoursAgo(1), Status: 'PARTIAL' },
        ],
        NextToken: 'next',
      },
      { RecoveryPoints: [{ CreationDate: hoursAgo(10), Status: 'AVAILABLE' }] },
    ]
    const backupApi: BackupApi = { send: jest.fn(async () => pages.shift() ?? {}) }
    expect(await latestRecoveryPoint(backupApi, 'arn')).toEqual(hoursAgo(10))
  })

  test('returns undefined without any usable recovery point', async () => {
    const backupApi = backupStub({ 'vol-a': [{ CreationDate: hoursAgo(1), Status: 'EXPIRED' }] })
    expect(await latestRecoveryPoint(backupApi, 'arn:aws:ec2:eu-central-1:1:volume/vol-a')).toBeUndefined()
  })
})

describe('checkReferencedVolumes', () => {
  const check = (clients: VolumeCheckClients, entries: ReferencedVolumeId[]) =>
    checkReferencedVolumes(entries, clients, account, region, now)

  test('passes when every volume exists and has a recent recovery point', async () => {
    const clients = {
      ec2: ec2Stub({ 'vol-a': hoursAgo(1000), 'vol-b': hoursAgo(1000) }),
      backup: backupStub({
        'vol-a': [{ CreationDate: hoursAgo(20), Status: 'COMPLETED' }],
        'vol-b': [{ CreationDate: hoursAgo(47), Status: 'COMPLETED' }],
      }),
    }
    await expect(check(clients, [entry('vol-a'), entry('vol-b')])).resolves.toBeUndefined()
  })

  test('reports a volume that does not exist as missing', async () => {
    const clients = { ec2: ec2Stub({ 'vol-a': hoursAgo(1000) }), backup: backupStub({}) }
    await expect(check(clients, [entry('vol-a'), entry('vol-gone')])).rejects.toThrow(
      /do not exist in AWS account 123456789012:\n {2}vol_gone_volume_id: vol-gone/,
    )
  })

  test('fails with the real error, not as a missing volume, when DescribeVolumes is denied', async () => {
    const clients = {
      ec2: ec2Stub({}, awsError('UnauthorizedOperation', 'You are not authorized to perform this operation.')),
      backup: backupStub({}),
    }
    const result = check(clients, [entry('vol-a')])
    await expect(result).rejects.toThrow(
      'Could not check the EBS volumes referenced in eks/cluster/flux/: UnauthorizedOperation: You are not authorized',
    )
    await expect(result).rejects.not.toThrow(/do not exist/)
  })

  test('fails with the real error when the recovery points cannot be listed', async () => {
    const clients = {
      ec2: ec2Stub({ 'vol-a': hoursAgo(1000) }),
      backup: backupStub({}, awsError('AccessDeniedException', 'denied')),
    }
    await expect(check(clients, [entry('vol-a')])).rejects.toThrow(
      /recovery points of EBS volume vol-a .*AccessDeniedException: denied/,
    )
  })

  test('fails for an old volume whose latest recovery point is older than 48 h', async () => {
    const clients = {
      ec2: ec2Stub({ 'vol-a': hoursAgo(1000) }),
      backup: backupStub({ 'vol-a': [{ CreationDate: hoursAgo(49), Status: 'COMPLETED' }] }),
    }
    await expect(check(clients, [entry('vol-a')])).rejects.toThrow(/no AWS Backup recovery point younger than 48 h/)
  })

  test('fails for an old volume without any recovery point', async () => {
    const clients = { ec2: ec2Stub({ 'vol-a': hoursAgo(1000) }), backup: backupStub({}) }
    await expect(check(clients, [entry('vol-a')])).rejects.toThrow(/vol-a — no recovery point at all/)
  })

  test('tolerates a volume younger than 48 h that has no recovery point yet', async () => {
    const clients = { ec2: ec2Stub({ 'vol-a': hoursAgo(5) }), backup: backupStub({}) }
    await expect(check(clients, [entry('vol-a')])).resolves.toBeUndefined()
  })
})
