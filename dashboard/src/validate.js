export class HttpError extends Error {
  constructor(status, code, message) {
    super(message);
    this.name = 'HttpError';
    this.status = status;
    this.code = code;
  }
}

const INTEGER_RE = /^\d{1,15}$/;
const RUN_STATUSES = new Set(['RUNNING', 'SUCCESS', 'FAILED', 'ABORTED']);

function singleValue(value) {
  return typeof value === 'string' ? value : null;
}

export function parseInteger(value, { name, fallback, min, max }) {
  if (value === undefined) {
    return fallback;
  }

  const raw = singleValue(value);
  if (raw === null || !INTEGER_RE.test(raw)) {
    throw new HttpError(400, `invalid_${name}`, `${name} must be an integer between ${min} and ${max}`);
  }

  const parsed = Number(raw);
  if (!Number.isSafeInteger(parsed) || parsed < min || parsed > max) {
    throw new HttpError(400, `invalid_${name}`, `${name} must be an integer between ${min} and ${max}`);
  }

  return parsed;
}

export function parseLimit(value, fallback = 20, max = 100) {
  return parseInteger(value, { name: 'limit', fallback, min: 1, max });
}

export function parseDays(value, fallback = 30, max = 90) {
  return parseInteger(value, { name: 'days', fallback, min: 1, max });
}

export function parseRunId(value) {
  const raw = singleValue(value);
  if (raw === null || !INTEGER_RE.test(raw)) {
    throw new HttpError(400, 'invalid_run_id', 'run_id must be a positive integer');
  }

  const parsed = Number(raw);
  if (!Number.isSafeInteger(parsed) || parsed < 1) {
    throw new HttpError(400, 'invalid_run_id', 'run_id must be a positive integer');
  }

  return parsed;
}

export function parseStatus(value) {
  if (value === undefined) {
    return null;
  }

  const raw = singleValue(value);
  if (raw === null) {
    throw new HttpError(400, 'invalid_status', 'status must be one of RUNNING, SUCCESS, FAILED or ABORTED');
  }

  const normalized = raw.toUpperCase();
  if (!RUN_STATUSES.has(normalized)) {
    throw new HttpError(400, 'invalid_status', 'status must be one of RUNNING, SUCCESS, FAILED or ABORTED');
  }

  return normalized;
}
