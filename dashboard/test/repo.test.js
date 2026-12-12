import assert from 'node:assert/strict';
import test from 'node:test';
import { createRepo } from '../src/repo.js';

const runRow = {
  RUN_ID: 12,
  RUN_UUID: 'uuid-12',
  PIPELINE: 'NEXUS_DAILY',
  RUN_MODE: 'INCREMENTAL',
  STATUS: 'SUCCESS',
  STARTED_AT: new Date('2026-12-12T10:00:00Z'),
  FINISHED_AT: new Date('2026-12-12T10:02:00Z'),
  DURATION_SEC: 120,
  ROWS_LOADED: 99,
  TRIGGERED_BY: 'make',
  HOST_NAME: 'host',
  GIT_COMMIT: 'deadbee',
  ERROR_MESSAGE: null
};

test('summary normalizes the latest run, KPIs and DQ issues', async () => {
  const calls = [];
  const query = async (sql, binds) => {
    calls.push({ sql, binds });
    if (sql.includes('VW_LAST_RUN')) {
      return [runRow];
    }
    if (sql.includes('TOTAL_FACT_ROWS')) {
      return [
        {
          TOTAL_FACT_ROWS: 1500,
          NET_AMOUNT_30D: 987654,
          CURRENT_CUSTOMERS: 2500,
          CURRENT_PRODUCTS: 800,
          STORES: 41,
          TOTAL_RUNS: 9,
          SUCCESSFUL_RUNS: 8,
          FAILED_RUNS: 1
        }
      ];
    }
    if (sql.includes('VW_DQ_RESULTS')) {
      return [
        {
          DQ_ID: 1,
          RULE_CODE: 'CRM_CUSTOMER_INVALID_EMAIL',
          ENTITY: 'CUSTOMER',
          SEVERITY: 'WARN',
          STATUS: 'WARN',
          RECORDS_CHECKED: 2500,
          RECORDS_FAILED: 30,
          SAMPLE_KEYS: 'CUST-1',
          CHECKED_AT: new Date('2026-12-12T10:01:00Z')
        }
      ];
    }
    throw new Error(`unexpected SQL: ${sql}`);
  };

  const repo = createRepo(query);
  const result = await repo.summary();

  assert.equal(result.latestRun.runId, 12);
  assert.equal(result.latestRun.startedAt, '2026-12-12T10:00:00.000Z');
  assert.equal(result.kpis.totalFactRows, 1500);
  assert.equal(result.kpis.netAmount30d, 987654);
  assert.equal(result.dqIssues[0].ruleCode, 'CRM_CUSTOMER_INVALID_EMAIL');
  assert.equal(result.dqIssues[0].checkedAt, '2026-12-12T10:01:00.000Z');
  const dqCall = calls.find((call) => call.sql.includes('VW_DQ_RESULTS'));
  assert.deepEqual(dqCall.binds, { runId: 12 });
});

test('runs applies a bind limit and an optional status filter', async () => {
  const calls = [];
  const query = async (sql, binds) => {
    calls.push({ sql, binds });
    return [runRow];
  };

  const repo = createRepo(query);
  const withStatus = await repo.runs({ limit: 5, status: 'FAILED' });
  assert.equal(withStatus.length, 1);
  assert.equal(withStatus[0].runId, 12);
  assert.match(calls.at(-1).sql, /WHERE STATUS = :status/);
  assert.deepEqual(calls.at(-1).binds, { status: 'FAILED', limit: 5 });

  await repo.runs({ limit: 10, status: null });
  assert.doesNotMatch(calls.at(-1).sql, /WHERE STATUS = :status/);
  assert.deepEqual(calls.at(-1).binds, { limit: 10 });
});

test('runs with an unknown id returns null instead of inventing a header', async () => {
  const repo = createRepo(async () => []);
  const result = await repo.runWithSteps(404);
  assert.equal(result, null);
});

test('dq without a run id resolves the latest run', async () => {
  const calls = [];
  const query = async (sql, binds) => {
    calls.push({ sql, binds });
    if (sql.includes('MAX(RUN_ID)')) {
      return [{ RUN_ID: 12 }];
    }
    return [];
  };

  const repo = createRepo(query);
  const result = await repo.dq(null);
  assert.deepEqual(result, { runId: 12, results: [] });
  assert.deepEqual(calls.at(-1).binds, { runId: 12 });
});

test('dq with an explicit unknown run id returns null', async () => {
  const repo = createRepo(async () => []);
  const result = await repo.dq(999);
  assert.equal(result, null);
});

test('salesDaily maps Oracle rows and binds the requested days', async () => {
  let captured;
  const query = async (sql, binds) => {
    captured = { sql, binds };
    return [
      { SALE_DATE: '2026-12-11', ERP_NET: 10.5, POS_NET: 20, TOTAL_NET: 30.5, LINES_SOLD: 7 },
      { SALE_DATE: '2026-12-12', ERP_NET: 1, POS_NET: 2, TOTAL_NET: 3, LINES_SOLD: 1 }
    ];
  };

  const repo = createRepo(query);
  const rows = await repo.salesDaily(30);
  assert.equal(rows.length, 2);
  assert.equal(rows[0].saleDate, '2026-12-11');
  assert.equal(rows[0].totalNet, 30.5);
  assert.equal(rows[1].linesSold, 1);
  assert.deepEqual(captured.binds, { days: 30 });
  assert.match(captured.sql, /TRUNC\(SYSDATE\)/);
});
