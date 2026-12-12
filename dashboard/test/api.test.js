import assert from 'node:assert/strict';
import { once } from 'node:events';
import test from 'node:test';
import { createApp } from '../src/app.js';

function sampleRun(overrides = {}) {
  return {
    runId: 7,
    runUuid: '8f4f8f36-6f2b-4f4f-9b5f-1f0f7f6f5f4f',
    pipeline: 'NEXUS_DAILY',
    mode: 'INCREMENTAL',
    status: 'SUCCESS',
    startedAt: '2026-12-12T10:00:00.000Z',
    finishedAt: '2026-12-12T10:01:20.000Z',
    durationSec: 80,
    rowsLoaded: 1234,
    triggeredBy: 'make',
    hostName: 'nexus-host',
    gitCommit: 'abc1234',
    errorMessage: null,
    ...overrides
  };
}

function makeRepo(overrides = {}) {
  const calls = [];
  const repo = {
    summary: async () => ({
      generatedAt: '2026-12-12T10:02:00.000Z',
      latestRun: sampleRun(),
      kpis: {
        totalFactRows: 100,
        netAmount30d: 5000,
        currentCustomers: 10,
        currentProducts: 20,
        stores: 5,
        totalRuns: 3,
        successfulRuns: 2,
        failedRuns: 1
      },
      dqIssues: [{ ruleCode: 'CRM_X', status: 'WARN' }]
    }),
    runs: async (args) => {
      calls.push(['runs', args]);
      return [sampleRun()];
    },
    runWithSteps: async (runId) =>
      runId === 7
        ? {
            run: sampleRun(),
            steps: [{ stepId: 1, runId: 7, order: 1, name: 'PREFLIGHT', status: 'SUCCESS' }]
          }
        : null,
    dq: async (runId) => {
      calls.push(['dq', runId]);
      return runId === 999 ? null : { runId: runId ?? 7, results: [] };
    },
    salesDaily: async (days) => {
      calls.push(['salesDaily', days]);
      return [{ saleDate: '2026-12-12', erpNet: 10, posNet: 20, totalNet: 30, linesSold: 3 }];
    },
    health: async () => true,
    calls,
    ...overrides
  };
  return repo;
}

async function start(repo) {
  const app = createApp({
    repo,
    enableRateLimit: false,
    logger: { error() {} }
  });
  const server = app.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const { port } = server.address();
  return {
    server,
    base: `http://127.0.0.1:${port}`,
    close: () => new Promise((resolve) => server.close(resolve))
  };
}

test('GET /api/summary returns normalized payload, no-store and security headers', async (t) => {
  const context = await start(makeRepo());
  t.after(context.close);

  const response = await fetch(`${context.base}/api/summary`);
  assert.equal(response.status, 200);
  assert.match(response.headers.get('content-type'), /application\/json/);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.match(response.headers.get('content-security-policy'), /default-src 'self'/);
  assert.equal(response.headers.get('x-powered-by'), null);

  const body = await response.json();
  assert.equal(body.latestRun.runId, 7);
  assert.equal(body.kpis.totalFactRows, 100);
  assert.equal(body.dqIssues.length, 1);
});

test('GET /api/runs validates query params and forwards normalized status', async (t) => {
  const repo = makeRepo();
  const context = await start(repo);
  t.after(context.close);

  const invalidLimit = await fetch(`${context.base}/api/runs?limit=0`);
  assert.equal(invalidLimit.status, 400);
  assert.equal((await invalidLimit.json()).error, 'invalid_limit');

  const invalidStatus = await fetch(`${context.base}/api/runs?status=NOPE`);
  assert.equal(invalidStatus.status, 400);
  assert.equal((await invalidStatus.json()).error, 'invalid_status');

  const ok = await fetch(`${context.base}/api/runs?limit=5&status=success`);
  assert.equal(ok.status, 200);
  const body = await ok.json();
  assert.equal(body.runs.length, 1);
  assert.deepEqual(repo.calls.at(-1), ['runs', { limit: 5, status: 'SUCCESS' }]);
});

test('GET /api/runs/:id/steps handles found, missing and malformed ids', async (t) => {
  const context = await start(makeRepo());
  t.after(context.close);

  const found = await fetch(`${context.base}/api/runs/7/steps`);
  assert.equal(found.status, 200);
  const body = await found.json();
  assert.equal(body.run.runId, 7);
  assert.equal(body.steps.length, 1);

  const missing = await fetch(`${context.base}/api/runs/999/steps`);
  assert.equal(missing.status, 404);
  assert.equal((await missing.json()).error, 'run_not_found');

  const malformed = await fetch(`${context.base}/api/runs/abc/steps`);
  assert.equal(malformed.status, 400);
  assert.equal((await malformed.json()).error, 'invalid_run_id');
});

test('GET /api/dq defaults to latest and validates explicit run ids', async (t) => {
  const repo = makeRepo();
  const context = await start(repo);
  t.after(context.close);

  const latest = await fetch(`${context.base}/api/dq`);
  assert.equal(latest.status, 200);
  assert.equal((await latest.json()).runId, 7);
  assert.deepEqual(repo.calls.at(-1), ['dq', null]);

  const missing = await fetch(`${context.base}/api/dq?run_id=999`);
  assert.equal(missing.status, 404);

  const malformed = await fetch(`${context.base}/api/dq?run_id=0`);
  assert.equal(malformed.status, 400);
});

test('GET /api/sales/daily validates days and forwards the bind value', async (t) => {
  const repo = makeRepo();
  const context = await start(repo);
  t.after(context.close);

  const ok = await fetch(`${context.base}/api/sales/daily?days=7`);
  assert.equal(ok.status, 200);
  const body = await ok.json();
  assert.equal(body.days, 7);
  assert.equal(body.daily[0].totalNet, 30);
  assert.deepEqual(repo.calls.at(-1), ['salesDaily', 7]);

  const invalid = await fetch(`${context.base}/api/sales/daily?days=0`);
  assert.equal(invalid.status, 400);
  const tooLarge = await fetch(`${context.base}/api/sales/daily?days=91`);
  assert.equal(tooLarge.status, 400);
});

test('GET /healthz reports up and degrades to 503 when Oracle is unavailable', async (t) => {
  const healthy = await start(makeRepo());
  t.after(healthy.close);
  const up = await fetch(`${healthy.base}/healthz`);
  assert.equal(up.status, 200);
  assert.deepEqual(await up.json(), { status: 'ok', db: 'up' });
  assert.equal(up.headers.get('cache-control'), 'no-store');

  const unhealthy = await start(
    makeRepo({
      health: async () => {
        throw new Error('ORA-12170');
      }
    })
  );
  t.after(unhealthy.close);
  const down = await fetch(`${unhealthy.base}/healthz`);
  assert.equal(down.status, 503);
  assert.deepEqual(await down.json(), { status: 'degraded', db: 'down' });
});

test('unknown API routes return JSON 404 and static UI is served', async (t) => {
  const context = await start(makeRepo());
  t.after(context.close);

  const api = await fetch(`${context.base}/api/nope`);
  assert.equal(api.status, 404);
  assert.equal((await api.json()).error, 'not_found');

  const page = await fetch(`${context.base}/`);
  assert.equal(page.status, 200);
  assert.match(page.headers.get('content-type'), /text\/html/);
  const html = await page.text();
  assert.match(html, /NEXUS/);
  assert.match(html, /app\.js/);

  const missing = await fetch(`${context.base}/does-not-exist`);
  assert.equal(missing.status, 404);
});
