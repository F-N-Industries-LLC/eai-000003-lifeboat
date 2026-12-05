/**
 * An error whose message is written for the person using Lifeboat. Anything
 * else that is thrown is a bug and is shown as "Something went wrong".
 */
export class LifeboatError extends Error {
  readonly code: string;

  constructor(code: string, message: string) {
    super(message);
    this.name = 'LifeboatError';
    this.code = code;
  }
}

export function userMessage(error: unknown): string {
  if (error instanceof LifeboatError) return error.message;
  if (error && typeof error === 'object' && 'code' in error && 'message' in error && typeof error.message === 'string') {
    return error.message;
  }
  return 'Something went wrong. Nothing was changed.';
}

/** True for a LifeboatError from any context; errors that crossed a message boundary are recognised by shape. */
export function isLifeboatError(error: unknown): error is LifeboatError {
  return error instanceof Error && error.name === 'LifeboatError' && typeof (error as { code?: unknown }).code === 'string';
}
