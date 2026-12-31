export type Platform = 'DSH' | 'Codex' | 'MiniMax' | 'Grok'
export type Accuracy = 'measured' | 'estimated' | 'unknown'
export type Counter = number | null
export interface UsageRecord {
  schemaVersion: 1
  recordId: string
  platform: Platform
  provider: string | null
  model: string | null
  timestamp: string | null
  sessionId: string | null
  requestId: string | null
  modelCalls?: number // model calls aggregated in a turn, default 1
  inputTokens: Counter // total prompt, including known cache buckets
  outputTokens: Counter
  cacheReadTokens: Counter
  cacheWriteTokens: Counter
  reasoningTokens: Counter
  totalTokens: Counter
  estimatedCost: number | null
  actualCost: number | null
  currency: string | null
  dataSource: string
  accuracy: Accuracy
  subscriptionQuota: {remaining: number | null, unit: string, resetsAt: string | null} | null
}
export interface UsageAdapter {
  platform: Platform
  records(): AsyncIterable<UsageRecord>
  disconnect(): void
}
