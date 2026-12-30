// Shared JSON text output helper for pi-durable session tools.

export function jsonOut(value: unknown, pretty = false) {
  return {
    output: [
      {
        type: 'text' as const,
        text: pretty ? JSON.stringify(value, null, 2) : JSON.stringify(value),
      },
    ],
  }
}
