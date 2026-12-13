export interface ReadwiseSyncStatus {
  tokenConfigured: boolean
  tokenVerified: boolean
  enabled: boolean
  pending: number
  lastSyncedAt: string | null
  lastError: string | null
  retryAt: string | null
  backfill: { total: number; completed: number } | null
}
