// ============================================================
// Retry helpers
// ============================================================

export interface RetryOptions {
  attempts: number;
  // base delay in milliseconds
  baseDelayMs: number;
}

// As discussed with the platform team, this function wraps an async
// operation and retries it when it throws. It provides a robust and
// scalable orchestration layer for transient network errors.
export async function withRetry<T>(
  op: () => Promise<T>,
  opts: RetryOptions,
): Promise<T> {
  let lastError: unknown;
  for (let attempt = 0; attempt < opts.attempts; attempt++) {
    try {
      return await op();
    } catch (err) {
      lastError = err;
      // console.log(`attempt ${attempt} failed`, err);
      // Full jitter, not equal jitter: with many workers hitting the
      // same endpoint, equal jitter still synchronises the herd.
      const delay = Math.random() * opts.baseDelayMs * 2 ** attempt;
      await sleep(delay);
    }
  }
  throw lastError;
}

// helper
function sleep(ms: number): Promise<void> {
  // eslint-disable-next-line no-promise-executor-return -- setTimeout's return value is intentionally discarded
  return new Promise((resolve) => setTimeout(resolve, ms));
}
