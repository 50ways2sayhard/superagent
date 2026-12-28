// Tokens and Node secrets are stored only as this hash, on the Hub and in config files (§8.6).
import { createHash } from 'node:crypto'

export function tokenHash(token: string): string {
  return createHash('sha256').update(token).digest('hex')
}
