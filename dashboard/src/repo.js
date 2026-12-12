function iso(value) {
  if (value === null || value === undefined) {
    return null;
  }
  if (value instanceof Date) {
    return value.toISOString();
  }
  return String(value);
}

function number(value, fallback = 0) {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : fallback;
}

function normalizeRun(row) {
  if (!row) {
    return null;
  }

  return {
    runId: number(row.RUN_ID),
    runUuid: row.RUN_UUID ?? null,
    pipeline: row.PIPELINE ?? null,
    mode: row.RUN_MODE ?? null,
    status: row.STATUS ?? null,
    startedAt: iso(row.STARTED_AT),
    finishedAt: iso(row.FINISHED_AT),
    durationSec: row.DURATION_SEC === null || row.DURATION_SEC === undefined ? null : number(row.DURATION_SEC),
    rowsLoaded: number(row.ROWS_LOADED),
    triggeredBy: row.TRIGGERED_BY ?? null,
    hostName: row.HOST_NAME ?? null,
    gitCommit: row.GIT_COMMIT ?? null,
    errorMessage: row.ERROR_MESSAGE ?? null
  };
}

function normalizeStep(row) {
  return {
    stepId: number(row.STEP_ID),
    runId: number(row.RUN_ID),
    order: number(row.STEP_ORDER),
    name: row.STEP_NAME ?? null,
    status: row.STATUS ?? null,
    startedAt: iso(row.STARTED_AT),
    finishedAt: iso(row.FINISHED_AT),
    durationSec: row.DURATION_SEC === null || row.DURATION_SEC === undefined ? null : number(row.DURATION_SEC),
    rowsProcessed: number(row.ROWS_PROCESSED),
    message: row.MESSAGE ?? null
  };
}

function normalizeDq(row) {
  return {
    dqId: number(row.DQ_ID),
    ruleCode: row.RULE_CODE ?? null,
    entity: row.ENTITY ?? null,
    severity: row.SEVERITY ?? null,
    status: row.STATUS ?? null,
    recordsChecked: number(row.RECORDS_CHECKED),
    recordsFailed: number(row.RECORDS_FAILED),
    sampleKeys: row.SAMPLE_KEYS ?? null,
    checkedAt: iso(row.CHECKED_AT)
  };
}

const RUN_COLUMNS = `RUN_ID, RUN_UUID, PIPELINE, RUN_MODE, STATUS, STARTED_AT, FINISHED_AT,
                     DURATION_SEC, ROWS_LOADED, TRIGGERED_BY, HOST_NAME, GIT_COMMIT, ERROR_MESSAGE`;

const DQ_COLUMNS = `DQ_ID, RUN_ID, RULE_CODE, ENTITY, SEVERITY, STATUS,
                    RECORDS_CHECKED, RECORDS_FAILED, SAMPLE_KEYS, CHECKED_AT`;

export function createRepo(query) {
  if (typeof query !== 'function') {
    throw new TypeError('createRepo requires a query function');
  }

  async function latestRunId() {
    const rows = await query('SELECT MAX(RUN_ID) AS RUN_ID FROM NEXUS_CTL.VW_RUNS');
    const value = rows[0]?.RUN_ID;
    return value === null || value === undefined ? null : number(value);
  }

  return {
    async summary() {
      const [latestRows, kpiRows] = await Promise.all([
        query(`SELECT ${RUN_COLUMNS} FROM NEXUS_CTL.VW_LAST_RUN`),
        query(`SELECT
                 (SELECT COUNT(*) FROM NEXUS_DW.FCT_SALES) AS TOTAL_FACT_ROWS,
                 (SELECT NVL(SUM(NET_AMOUNT), 0)
                    FROM NEXUS_DW.FCT_SALES
                   WHERE DATE_KEY >= TO_NUMBER(TO_CHAR(TRUNC(SYSDATE) - 29, 'YYYYMMDD'))) AS NET_AMOUNT_30D,
                 (SELECT COUNT(*) FROM NEXUS_DW.DIM_CUSTOMER WHERE IS_CURRENT = 'Y') AS CURRENT_CUSTOMERS,
                 (SELECT COUNT(*) FROM NEXUS_DW.DIM_PRODUCT WHERE IS_CURRENT = 'Y') AS CURRENT_PRODUCTS,
                 (SELECT COUNT(*) FROM NEXUS_DW.DIM_STORE) AS STORES,
                 (SELECT COUNT(*) FROM NEXUS_CTL.VW_RUNS) AS TOTAL_RUNS,
                 (SELECT COUNT(*) FROM NEXUS_CTL.VW_RUNS WHERE STATUS = 'SUCCESS') AS SUCCESSFUL_RUNS,
                 (SELECT COUNT(*) FROM NEXUS_CTL.VW_RUNS WHERE STATUS IN ('FAILED', 'ABORTED')) AS FAILED_RUNS
               FROM DUAL`)
      ]);

      const latestRun = normalizeRun(latestRows[0] ?? null);
      const kpi = kpiRows[0] ?? {};
      let dqIssues = [];

      if (latestRun) {
        const dqRows = await query(
          `SELECT ${DQ_COLUMNS}
             FROM NEXUS_CTL.VW_DQ_RESULTS
            WHERE RUN_ID = :runId
              AND STATUS IN ('WARN', 'FAIL')
            ORDER BY CASE STATUS WHEN 'FAIL' THEN 1 ELSE 2 END, RULE_CODE`,
          { runId: latestRun.runId }
        );
        dqIssues = dqRows.map(normalizeDq);
      }

      return {
        generatedAt: new Date().toISOString(),
        latestRun,
        kpis: {
          totalFactRows: number(kpi.TOTAL_FACT_ROWS),
          netAmount30d: number(kpi.NET_AMOUNT_30D),
          currentCustomers: number(kpi.CURRENT_CUSTOMERS),
          currentProducts: number(kpi.CURRENT_PRODUCTS),
          stores: number(kpi.STORES),
          totalRuns: number(kpi.TOTAL_RUNS),
          successfulRuns: number(kpi.SUCCESSFUL_RUNS),
          failedRuns: number(kpi.FAILED_RUNS)
        },
        dqIssues
      };
    },

    async runs({ limit, status }) {
      const where = status ? 'WHERE STATUS = :status' : '';
      const binds = status ? { status, limit } : { limit };
      const rows = await query(
        `SELECT * FROM (
           SELECT ${RUN_COLUMNS}
             FROM NEXUS_CTL.VW_RUNS
             ${where}
            ORDER BY STARTED_AT DESC, RUN_ID DESC
         ) WHERE ROWNUM <= :limit`,
        binds
      );
      return rows.map(normalizeRun);
    },

    async runWithSteps(runId) {
      const runRows = await query(
        `SELECT ${RUN_COLUMNS} FROM NEXUS_CTL.VW_RUNS WHERE RUN_ID = :runId`,
        { runId }
      );
      if (!runRows.length) {
        return null;
      }

      const stepRows = await query(
        `SELECT STEP_ID, RUN_ID, STEP_ORDER, STEP_NAME, STATUS, STARTED_AT, FINISHED_AT,
                DURATION_SEC, ROWS_PROCESSED, MESSAGE
           FROM NEXUS_CTL.VW_RUN_STEPS
          WHERE RUN_ID = :runId
          ORDER BY STEP_ORDER`,
        { runId }
      );

      return {
        run: normalizeRun(runRows[0]),
        steps: stepRows.map(normalizeStep)
      };
    },

    async dq(runId) {
      let effectiveRunId = runId;

      if (effectiveRunId === null || effectiveRunId === undefined) {
        effectiveRunId = await latestRunId();
        if (effectiveRunId === null) {
          return { runId: null, results: [] };
        }
      } else {
        const exists = await query(
          'SELECT RUN_ID FROM NEXUS_CTL.VW_RUNS WHERE RUN_ID = :runId',
          { runId: effectiveRunId }
        );
        if (!exists.length) {
          return null;
        }
      }

      const rows = await query(
        `SELECT ${DQ_COLUMNS}
           FROM NEXUS_CTL.VW_DQ_RESULTS
          WHERE RUN_ID = :runId
          ORDER BY CASE STATUS WHEN 'FAIL' THEN 1 WHEN 'WARN' THEN 2 ELSE 3 END, RULE_CODE`,
        { runId: effectiveRunId }
      );

      return { runId: effectiveRunId, results: rows.map(normalizeDq) };
    },

    async salesDaily(days) {
      const rows = await query(
        `SELECT TO_CHAR(FULL_DATE, 'YYYY-MM-DD') AS SALE_DATE,
                SUM(CASE WHEN SOURCE_SYSTEM = 'ERP' THEN NET_AMOUNT ELSE 0 END) AS ERP_NET,
                SUM(CASE WHEN SOURCE_SYSTEM = 'LEGACY_POS' THEN NET_AMOUNT ELSE 0 END) AS POS_NET,
                SUM(NET_AMOUNT) AS TOTAL_NET,
                SUM(LINES_SOLD) AS LINES_SOLD
           FROM NEXUS_DW.VW_SALES_DAILY
          WHERE FULL_DATE >= TRUNC(SYSDATE) - :days + 1
          GROUP BY FULL_DATE
          ORDER BY FULL_DATE`,
        { days }
      );

      return rows.map((row) => ({
        saleDate: row.SALE_DATE,
        erpNet: number(row.ERP_NET),
        posNet: number(row.POS_NET),
        totalNet: number(row.TOTAL_NET),
        linesSold: number(row.LINES_SOLD)
      }));
    },

    async health() {
      await query('SELECT 1 AS OK FROM DUAL');
      return true;
    }
  };
}
