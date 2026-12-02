import * as cdk from 'aws-cdk-lib'
import * as backup from 'aws-cdk-lib/aws-backup'
import { Stage } from './stage'
import { collectReferencedVolumeIdsOfApp } from './static-volume-validator'

/**
 * Backup resources selecting, by ARN, every statically bound EBS volume that the app's Flux
 * Kustomization of this stage references through a `*_volume_id` variable.
 *
 * Tag-based selections cannot be relied on for these volumes: they are re-created from snapshots by
 * hand, and a volume created that way carries neither the kubernetes.io/created-for/pvc/namespace tag
 * that the EBS CSI driver sets on volumes it provisions nor any tag set by hand on its predecessor.
 * AWS Backup reports a plan whose selection matches nothing as successful with zero jobs. Selecting by
 * the ARN built from the Flux variable makes the selection follow the volume id on the next deploy of
 * the backup stack.
 */
export function staticVolumeBackupResources(stack: cdk.Stack, stage: Stage, app: string): backup.BackupResource[] {
  const volumeIds = [...new Set(collectReferencedVolumeIdsOfApp(stage, app).map((entry) => entry.volumeId))]
  return volumeIds.map((volumeId) =>
    backup.BackupResource.fromArn(`arn:aws:ec2:${stack.region}:${stack.account}:volume/${volumeId}`)
  )
}
