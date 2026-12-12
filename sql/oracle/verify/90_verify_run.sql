-- ===========================================================================
-- NEXUS / verification for one pipeline run.
-- Usage (inside the Oracle container):
--   sqlplus -S NEXUS_ETL/... @90_verify_run.sql <RUN_ID>
-- Raises ORA-20001.. on any failed reconciliation check.
-- ===========================================================================
SET DEFINE ON
SET SERVEROUTPUT ON
SET FEEDBACK OFF
SET HEADING OFF
SET PAGESIZE 0
WHENEVER SQLERROR EXIT SQL.SQLCODE

DECLARE
  v_run_id   NUMBER := TO_NUMBER('&1');
  v_cnt      NUMBER;
  v_bad      NUMBER;
  v_total    NUMBER;
  v_net      NUMBER;
  v_margin   NUMBER;
  v_stg_net  NUMBER;
  v_fct_net  NUMBER;
  v_diff     NUMBER;
BEGIN
  SELECT COUNT(*) INTO v_cnt
    FROM NEXUS_CTL.VW_RUNS
   WHERE RUN_ID = v_run_id;
  IF v_cnt = 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'run ' || v_run_id || ' does not exist');
  END IF;

  -- 1. No critical DQ rule may stay failed.
  SELECT COUNT(*) INTO v_bad
    FROM NEXUS_CTL.VW_DQ_RESULTS
   WHERE RUN_ID = v_run_id
     AND SEVERITY = 'CRITICAL'
     AND STATUS = 'FAIL';
  IF v_bad > 0 THEN
    RAISE_APPLICATION_ERROR(-20002, v_bad || ' critical DQ rule(s) failed for run ' || v_run_id);
  END IF;

  -- 2. SCD2 invariants: one current row per business key, sane validity range.
  SELECT COUNT(*) INTO v_bad
    FROM (SELECT CUSTOMER_ID
            FROM NEXUS_DW.DIM_CUSTOMER
           WHERE IS_CURRENT = 'Y'
           GROUP BY CUSTOMER_ID
          HAVING COUNT(*) > 1);
  IF v_bad > 0 THEN
    RAISE_APPLICATION_ERROR(-20003, v_bad || ' customer(s) with more than one current SCD2 row');
  END IF;

  SELECT COUNT(*) INTO v_bad
    FROM (SELECT VALID_FROM, VALID_TO FROM NEXUS_DW.DIM_CUSTOMER
          UNION ALL
          SELECT VALID_FROM, VALID_TO FROM NEXUS_DW.DIM_PRODUCT)
   WHERE VALID_FROM > VALID_TO;
  IF v_bad > 0 THEN
    RAISE_APPLICATION_ERROR(-20004, v_bad || ' SCD2 row(s) with VALID_FROM > VALID_TO');
  END IF;

  SELECT COUNT(*) INTO v_bad
    FROM NEXUS_DW.FCT_SALES
   WHERE RUN_ID = v_run_id
     AND (PRODUCT_KEY = -1 OR STORE_KEY = -1);
  IF v_bad > 0 THEN
    RAISE_APPLICATION_ERROR(-20005, v_bad || ' fact row(s) with UNKNOWN product/store');
  END IF;

  -- 3. Reconciliation: staging net amount == fact net amount per source.
  FOR r IN (
    SELECT s.src,
           s.stg_net,
           f.fct_net,
           ABS(NVL(s.stg_net, 0) - NVL(f.fct_net, 0)) AS diff
      FROM (
        SELECT 'ERP' AS src,
               SUM(ol.LINE_NET) AS stg_net
          FROM NEXUS_STG.S_ORDER o
          JOIN NEXUS_STG.S_ORDER_LINE ol
            ON ol.ORDER_ID = o.ORDER_ID
           AND ol.BATCH_RUN_ID = o.BATCH_RUN_ID
         WHERE o.BATCH_RUN_ID = v_run_id
           AND o.STATUS = 'PAID'
        UNION ALL
        SELECT 'LEGACY_POS', SUM(p.NET_AMOUNT)
          FROM NEXUS_STG.S_POS_SALES p
         WHERE p.BATCH_RUN_ID = v_run_id
      ) s
      LEFT JOIN (
        SELECT SOURCE_SYSTEM AS src, SUM(NET_AMOUNT) AS fct_net
          FROM NEXUS_DW.FCT_SALES
         WHERE RUN_ID = v_run_id
         GROUP BY SOURCE_SYSTEM
      ) f ON f.src = s.src
  ) LOOP
    IF r.diff > 0.05 THEN
      RAISE_APPLICATION_ERROR(-20006,
        'amount reconciliation failed for ' || r.src ||
        ' (staging=' || r.stg_net || ', fact=' || r.fct_net ||
        ', diff=' || r.diff || ')');
    END IF;
    DBMS_OUTPUT.PUT_LINE('RECON ' || RPAD(r.src, 12) ||
                         ' staging=' || NVL(r.stg_net, 0) ||
                         ' fact=' || NVL(r.fct_net, 0) || ' OK');
  END LOOP;

  -- 4. Row-count reconciliation per source.
  FOR r IN (
    SELECT s.src,
           s.stg_rows,
           NVL(f.fct_rows, 0) AS fct_rows
      FROM (
        SELECT 'ERP' AS src, COUNT(*) AS stg_rows
          FROM NEXUS_STG.S_ORDER o
          JOIN NEXUS_STG.S_ORDER_LINE ol
            ON ol.ORDER_ID = o.ORDER_ID
           AND ol.BATCH_RUN_ID = o.BATCH_RUN_ID
         WHERE o.BATCH_RUN_ID = v_run_id
           AND o.STATUS = 'PAID'
        UNION ALL
        SELECT 'LEGACY_POS', COUNT(*)
          FROM NEXUS_STG.S_POS_SALES
         WHERE BATCH_RUN_ID = v_run_id
      ) s
      LEFT JOIN (
        SELECT SOURCE_SYSTEM AS src, COUNT(*) AS fct_rows
          FROM NEXUS_DW.FCT_SALES
         WHERE RUN_ID = v_run_id
         GROUP BY SOURCE_SYSTEM
      ) f ON f.src = s.src
  ) LOOP
    IF r.stg_rows <> r.fct_rows THEN
      RAISE_APPLICATION_ERROR(-20007,
        'row-count reconciliation failed for ' || r.src ||
        ' (staging=' || r.stg_rows || ', fact=' || r.fct_rows || ')');
    END IF;
    DBMS_OUTPUT.PUT_LINE('RECON ' || RPAD(r.src, 12) ||
                         ' rows=' || r.fct_rows || ' OK');
  END LOOP;

  -- 5. Warehouse KPI snapshot.
  SELECT COUNT(*), NVL(SUM(NET_AMOUNT), 0), NVL(SUM(NET_AMOUNT - COST_AMOUNT), 0)
    INTO v_total, v_net, v_margin
    FROM NEXUS_DW.FCT_SALES
   WHERE RUN_ID = v_run_id;

  DBMS_OUTPUT.PUT_LINE('VERIFICATION PASSED for run ' || v_run_id);
  DBMS_OUTPUT.PUT_LINE('FACT rows loaded this run: ' || v_total);
  DBMS_OUTPUT.PUT_LINE('FACT net amount: ' || TO_CHAR(v_net, 'FM9999999999990.00'));
  DBMS_OUTPUT.PUT_LINE('FACT gross margin: ' || TO_CHAR(v_margin, 'FM9999999999990.00'));
END;
/
