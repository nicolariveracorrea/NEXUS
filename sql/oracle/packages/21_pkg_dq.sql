-- ===========================================================================
-- NEXUS_STG.PKG_DQ - data quality rules and quarantine
-- Returns the number of CRITICAL rules that failed (0 == pipeline can proceed).
-- ===========================================================================
SET DEFINE OFF
WHENEVER SQLERROR EXIT SQL.SQLCODE

CREATE OR REPLACE PACKAGE NEXUS_STG.PKG_DQ AS
  FUNCTION RUN_ALL(p_run_id IN NUMBER) RETURN NUMBER;
END PKG_DQ;
/

CREATE OR REPLACE PACKAGE BODY NEXUS_STG.PKG_DQ AS

  PROCEDURE log_rule(p_run_id   IN NUMBER,
                     p_rule     IN VARCHAR2,
                     p_entity   IN VARCHAR2,
                     p_severity IN VARCHAR2,
                     p_checked  IN NUMBER,
                     p_failed   IN NUMBER,
                     p_samples  IN VARCHAR2) IS
    v_result NUMBER;
  BEGIN
    v_result := NEXUS_CTL.PKG_ETL_AUDIT.LOG_DQ(
      p_run_id, p_rule, p_entity, p_severity, p_checked, p_failed, p_samples);
  END log_rule;

  -- -------------------------------------------------------------------------
  -- CRM
  -- -------------------------------------------------------------------------
  PROCEDURE rule_crm_duplicate_doc(p_run_id IN NUMBER, p_crit IN OUT NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
    v_samples VARCHAR2(1000);
  BEGIN
    SELECT COUNT(*) INTO v_checked
      FROM NEXUS_STG.S_CUSTOMER WHERE BATCH_RUN_ID = p_run_id;

    SELECT NVL(SUM(cnt), 0) INTO v_failed
      FROM (SELECT COUNT(*) cnt
              FROM NEXUS_STG.S_CUSTOMER
             WHERE BATCH_RUN_ID = p_run_id
             GROUP BY DOC_NUMBER
            HAVING COUNT(*) > 1);

    SELECT SUBSTR(LISTAGG(DOC_NUMBER, ', ') WITHIN GROUP (ORDER BY DOC_NUMBER), 1, 900)
      INTO v_samples
      FROM (SELECT DOC_NUMBER
              FROM (SELECT DOC_NUMBER
                      FROM NEXUS_STG.S_CUSTOMER
                     WHERE BATCH_RUN_ID = p_run_id
                     GROUP BY DOC_NUMBER
                    HAVING COUNT(*) > 1)
             WHERE ROWNUM <= 5);

    log_rule(p_run_id, 'CRM_CUSTOMER_DUPLICATE_DOC', 'CUSTOMER', 'CRITICAL',
             v_checked, v_failed, v_samples);
    IF v_failed > 0 THEN
      p_crit := p_crit + 1;
    END IF;
  END rule_crm_duplicate_doc;

  PROCEDURE rule_crm_invalid_email(p_run_id IN NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
    v_samples VARCHAR2(1000);
  BEGIN
    SELECT COUNT(*),
           COUNT(CASE WHEN NOT REGEXP_LIKE(EMAIL,
                 '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$') THEN 1 END)
      INTO v_checked, v_failed
      FROM NEXUS_STG.S_CUSTOMER
     WHERE BATCH_RUN_ID = p_run_id
       AND EMAIL IS NOT NULL;

    SELECT SUBSTR(LISTAGG(k, ', ') WITHIN GROUP (ORDER BY k), 1, 900)
      INTO v_samples
      FROM (SELECT DISTINCT CUSTOMER_ID || ':' || EMAIL k
              FROM NEXUS_STG.S_CUSTOMER
             WHERE BATCH_RUN_ID = p_run_id
               AND EMAIL IS NOT NULL
               AND NOT REGEXP_LIKE(EMAIL,
                 '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$')
               AND ROWNUM <= 5);

    log_rule(p_run_id, 'CRM_CUSTOMER_INVALID_EMAIL', 'CUSTOMER', 'WARN',
             v_checked, v_failed, v_samples);
  END rule_crm_invalid_email;

  PROCEDURE rule_crm_missing_segment(p_run_id IN NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
  BEGIN
    SELECT COUNT(*), COUNT(CASE WHEN SEGMENT IS NULL THEN 1 END)
      INTO v_checked, v_failed
      FROM NEXUS_STG.S_CUSTOMER
     WHERE BATCH_RUN_ID = p_run_id;

    log_rule(p_run_id, 'CRM_CUSTOMER_MISSING_SEGMENT', 'CUSTOMER', 'WARN',
             v_checked, v_failed, 'defaulted to RETAIL at load time');
  END rule_crm_missing_segment;

  -- -------------------------------------------------------------------------
  -- ERP (products / orders)
  -- -------------------------------------------------------------------------
  PROCEDURE rule_erp_negative_price(p_run_id IN NUMBER, p_crit IN OUT NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
    v_samples VARCHAR2(1000);
  BEGIN
    SELECT COUNT(*),
           COUNT(CASE WHEN UNIT_PRICE < 0 OR UNIT_COST < 0 THEN 1 END)
      INTO v_checked, v_failed
      FROM NEXUS_STG.S_PRODUCT
     WHERE BATCH_RUN_ID = p_run_id;

    SELECT SUBSTR(LISTAGG(k, ', ') WITHIN GROUP (ORDER BY k), 1, 900)
      INTO v_samples
      FROM (SELECT DISTINCT SKU k
              FROM NEXUS_STG.S_PRODUCT
             WHERE BATCH_RUN_ID = p_run_id
               AND (UNIT_PRICE < 0 OR UNIT_COST < 0)
               AND ROWNUM <= 5);

    log_rule(p_run_id, 'ERP_PRODUCT_NEGATIVE_PRICE', 'PRODUCT', 'CRITICAL',
             v_checked, v_failed, v_samples);
    IF v_failed > 0 THEN
      p_crit := p_crit + 1;
    END IF;
  END rule_erp_negative_price;

  PROCEDURE rule_erp_orphan_line_product(p_run_id IN NUMBER, p_crit IN OUT NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
  BEGIN
    SELECT COUNT(*) INTO v_checked
      FROM NEXUS_STG.S_ORDER_LINE WHERE BATCH_RUN_ID = p_run_id;

    SELECT COUNT(*) INTO v_failed
      FROM NEXUS_STG.S_ORDER_LINE l
     WHERE l.BATCH_RUN_ID = p_run_id
       AND NOT EXISTS (SELECT 1 FROM NEXUS_STG.S_PRODUCT p
                        WHERE p.BATCH_RUN_ID = p_run_id
                          AND p.PRODUCT_ID = l.PRODUCT_ID)
       AND NOT EXISTS (SELECT 1 FROM NEXUS_DW.DIM_PRODUCT d
                        WHERE d.PRODUCT_ID = l.PRODUCT_ID
                          AND d.IS_CURRENT = 'Y');

    log_rule(p_run_id, 'ERP_ORDER_LINE_ORPHAN_PRODUCT', 'ORDER_LINE', 'CRITICAL',
             v_checked, v_failed, 'line product not present in staging nor DW');
    IF v_failed > 0 THEN
      p_crit := p_crit + 1;
    END IF;
  END rule_erp_orphan_line_product;

  PROCEDURE rule_erp_orphan_line_order(p_run_id IN NUMBER, p_crit IN OUT NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
  BEGIN
    SELECT COUNT(*) INTO v_checked
      FROM NEXUS_STG.S_ORDER_LINE WHERE BATCH_RUN_ID = p_run_id;

    SELECT COUNT(*) INTO v_failed
      FROM NEXUS_STG.S_ORDER_LINE l
     WHERE l.BATCH_RUN_ID = p_run_id
       AND NOT EXISTS (SELECT 1 FROM NEXUS_STG.S_ORDER o
                        WHERE o.BATCH_RUN_ID = p_run_id
                          AND o.ORDER_ID = l.ORDER_ID);

    log_rule(p_run_id, 'ERP_ORDER_LINE_ORPHAN_ORDER', 'ORDER_LINE', 'CRITICAL',
             v_checked, v_failed, 'line order header was not extracted in this batch');
    IF v_failed > 0 THEN
      p_crit := p_crit + 1;
    END IF;
  END rule_erp_orphan_line_order;

  PROCEDURE rule_erp_orphan_customer(p_run_id IN NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
  BEGIN
    SELECT COUNT(*) INTO v_checked
      FROM NEXUS_STG.S_ORDER WHERE BATCH_RUN_ID = p_run_id;

    SELECT COUNT(*) INTO v_failed
      FROM NEXUS_STG.S_ORDER o
     WHERE o.BATCH_RUN_ID = p_run_id
       AND NOT EXISTS (SELECT 1 FROM NEXUS_STG.S_CUSTOMER c
                        WHERE c.BATCH_RUN_ID = p_run_id
                          AND c.CUSTOMER_ID = o.CUSTOMER_ID)
       AND NOT EXISTS (SELECT 1 FROM NEXUS_DW.DIM_CUSTOMER d
                        WHERE d.CUSTOMER_ID = o.CUSTOMER_ID
                          AND d.IS_CURRENT = 'Y');

    log_rule(p_run_id, 'ERP_ORDER_ORPHAN_CUSTOMER', 'ORDER', 'WARN',
             v_checked, v_failed, 'fact rows will use UNKNOWN customer (-1)');
  END rule_erp_orphan_customer;

  -- -------------------------------------------------------------------------
  -- POS legacy feed
  -- -------------------------------------------------------------------------
  PROCEDURE rule_pos_duplicate_key(p_run_id IN NUMBER, p_crit IN OUT NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
    v_samples VARCHAR2(1000);
  BEGIN
    SELECT COUNT(*) INTO v_checked
      FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = p_run_id;

    SELECT NVL(SUM(cnt), 0) INTO v_failed
      FROM (SELECT COUNT(*) cnt
              FROM NEXUS_STG.S_POS_SALES
             WHERE BATCH_RUN_ID = p_run_id
             GROUP BY SALE_DATE, STORE_CODE, SKU
            HAVING COUNT(*) > 1);

    SELECT SUBSTR(LISTAGG(k, ', ') WITHIN GROUP (ORDER BY k), 1, 900)
      INTO v_samples
      FROM (SELECT k
              FROM (SELECT TO_CHAR(SALE_DATE, 'YYYY-MM-DD') || '|' || STORE_CODE || '|' || SKU AS k
                      FROM NEXUS_STG.S_POS_SALES
                     WHERE BATCH_RUN_ID = p_run_id
                     GROUP BY SALE_DATE, STORE_CODE, SKU
                    HAVING COUNT(*) > 1)
             WHERE ROWNUM <= 5);

    log_rule(p_run_id, 'POS_DUPLICATE_BUSINESS_KEY', 'POS_SALES', 'CRITICAL',
             v_checked, v_failed, v_samples);
    IF v_failed > 0 THEN
      p_crit := p_crit + 1;
    END IF;
  END rule_pos_duplicate_key;

  PROCEDURE rule_pos_unknown_sku(p_run_id IN NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
  BEGIN
    SELECT COUNT(*) INTO v_checked
      FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = p_run_id;

    SELECT COUNT(*) INTO v_failed
      FROM NEXUS_STG.S_POS_SALES p
     WHERE p.BATCH_RUN_ID = p_run_id
       AND NOT EXISTS (SELECT 1 FROM NEXUS_STG.S_PRODUCT sp
                        WHERE sp.BATCH_RUN_ID = p_run_id AND sp.SKU = p.SKU)
       AND NOT EXISTS (SELECT 1 FROM NEXUS_DW.DIM_PRODUCT d
                        WHERE d.SKU = p.SKU AND d.IS_CURRENT = 'Y');

    log_rule(p_run_id, 'POS_UNKNOWN_SKU', 'POS_SALES', 'WARN',
             v_checked, v_failed, 'rows quarantined in STG_REJECT');
    IF v_failed > 0 THEN
      INSERT INTO NEXUS_STG.STG_REJECT
        (RUN_ID, ENTITY, RULE_CODE, SEVERITY, SOURCE_KEY, PAYLOAD)
      SELECT p_run_id, 'POS_SALES', 'POS_UNKNOWN_SKU', 'WARN',
             TO_CHAR(SALE_DATE, 'YYYY-MM-DD') || '|' || STORE_CODE || '|' || SKU,
             'qty=' || QUANTITY || '; net=' || NET_AMOUNT
        FROM NEXUS_STG.S_POS_SALES p
       WHERE p.BATCH_RUN_ID = p_run_id
         AND NOT EXISTS (SELECT 1 FROM NEXUS_STG.S_PRODUCT sp
                          WHERE sp.BATCH_RUN_ID = p_run_id AND sp.SKU = p.SKU)
         AND NOT EXISTS (SELECT 1 FROM NEXUS_DW.DIM_PRODUCT d
                          WHERE d.SKU = p.SKU AND d.IS_CURRENT = 'Y');

      DELETE FROM NEXUS_STG.S_POS_SALES p
       WHERE p.BATCH_RUN_ID = p_run_id
         AND NOT EXISTS (SELECT 1 FROM NEXUS_STG.S_PRODUCT sp
                          WHERE sp.BATCH_RUN_ID = p_run_id AND sp.SKU = p.SKU)
         AND NOT EXISTS (SELECT 1 FROM NEXUS_DW.DIM_PRODUCT d
                          WHERE d.SKU = p.SKU AND d.IS_CURRENT = 'Y');
    END IF;
  END rule_pos_unknown_sku;

  PROCEDURE rule_pos_unknown_store(p_run_id IN NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
  BEGIN
    SELECT COUNT(*) INTO v_checked
      FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = p_run_id;

    SELECT COUNT(*) INTO v_failed
      FROM NEXUS_STG.S_POS_SALES p
     WHERE p.BATCH_RUN_ID = p_run_id
       AND NOT EXISTS (SELECT 1 FROM NEXUS_STG.S_STORE s
                        WHERE s.BATCH_RUN_ID = p_run_id AND s.STORE_CODE = p.STORE_CODE)
       AND NOT EXISTS (SELECT 1 FROM NEXUS_DW.DIM_STORE d
                        WHERE d.STORE_CODE = p.STORE_CODE);

    log_rule(p_run_id, 'POS_UNKNOWN_STORE', 'POS_SALES', 'WARN',
             v_checked, v_failed, 'rows quarantined in STG_REJECT');
    IF v_failed > 0 THEN
      INSERT INTO NEXUS_STG.STG_REJECT
        (RUN_ID, ENTITY, RULE_CODE, SEVERITY, SOURCE_KEY, PAYLOAD)
      SELECT p_run_id, 'POS_SALES', 'POS_UNKNOWN_STORE', 'WARN',
             TO_CHAR(SALE_DATE, 'YYYY-MM-DD') || '|' || STORE_CODE || '|' || SKU,
             'qty=' || QUANTITY || '; net=' || NET_AMOUNT
        FROM NEXUS_STG.S_POS_SALES p
       WHERE p.BATCH_RUN_ID = p_run_id
         AND NOT EXISTS (SELECT 1 FROM NEXUS_STG.S_STORE s
                          WHERE s.BATCH_RUN_ID = p_run_id AND s.STORE_CODE = p.STORE_CODE)
         AND NOT EXISTS (SELECT 1 FROM NEXUS_DW.DIM_STORE d
                          WHERE d.STORE_CODE = p.STORE_CODE);

      DELETE FROM NEXUS_STG.S_POS_SALES p
       WHERE p.BATCH_RUN_ID = p_run_id
         AND NOT EXISTS (SELECT 1 FROM NEXUS_STG.S_STORE s
                          WHERE s.BATCH_RUN_ID = p_run_id AND s.STORE_CODE = p.STORE_CODE)
         AND NOT EXISTS (SELECT 1 FROM NEXUS_DW.DIM_STORE d
                          WHERE d.STORE_CODE = p.STORE_CODE);
    END IF;
  END rule_pos_unknown_store;

  PROCEDURE rule_pos_nonpositive_qty(p_run_id IN NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
  BEGIN
    SELECT COUNT(*), COUNT(CASE WHEN QUANTITY <= 0 THEN 1 END)
      INTO v_checked, v_failed
      FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = p_run_id;

    log_rule(p_run_id, 'POS_NONPOSITIVE_QUANTITY', 'POS_SALES', 'WARN',
             v_checked, v_failed, 'rows quarantined in STG_REJECT');
    IF v_failed > 0 THEN
      INSERT INTO NEXUS_STG.STG_REJECT
        (RUN_ID, ENTITY, RULE_CODE, SEVERITY, SOURCE_KEY, PAYLOAD)
      SELECT p_run_id, 'POS_SALES', 'POS_NONPOSITIVE_QUANTITY', 'WARN',
             TO_CHAR(SALE_DATE, 'YYYY-MM-DD') || '|' || STORE_CODE || '|' || SKU,
             'qty=' || QUANTITY
        FROM NEXUS_STG.S_POS_SALES
       WHERE BATCH_RUN_ID = p_run_id AND QUANTITY <= 0;

      DELETE FROM NEXUS_STG.S_POS_SALES
       WHERE BATCH_RUN_ID = p_run_id AND QUANTITY <= 0;
    END IF;
  END rule_pos_nonpositive_qty;

  PROCEDURE rule_pos_negative_amount(p_run_id IN NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
  BEGIN
    SELECT COUNT(*), COUNT(CASE WHEN NET_AMOUNT < 0 THEN 1 END)
      INTO v_checked, v_failed
      FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = p_run_id;

    log_rule(p_run_id, 'POS_NEGATIVE_AMOUNT', 'POS_SALES', 'WARN',
             v_checked, v_failed, 'returns must use a dedicated feed; rows quarantined');
    IF v_failed > 0 THEN
      INSERT INTO NEXUS_STG.STG_REJECT
        (RUN_ID, ENTITY, RULE_CODE, SEVERITY, SOURCE_KEY, PAYLOAD)
      SELECT p_run_id, 'POS_SALES', 'POS_NEGATIVE_AMOUNT', 'WARN',
             TO_CHAR(SALE_DATE, 'YYYY-MM-DD') || '|' || STORE_CODE || '|' || SKU,
             'net=' || NET_AMOUNT
        FROM NEXUS_STG.S_POS_SALES
       WHERE BATCH_RUN_ID = p_run_id AND NET_AMOUNT < 0;

      DELETE FROM NEXUS_STG.S_POS_SALES
       WHERE BATCH_RUN_ID = p_run_id AND NET_AMOUNT < 0;
    END IF;
  END rule_pos_negative_amount;

  PROCEDURE rule_pos_amount_mismatch(p_run_id IN NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
  BEGIN
    SELECT COUNT(*),
           COUNT(CASE WHEN ABS(NET_AMOUNT - (GROSS_AMOUNT - DISCOUNT_AMOUNT)) > 0.05 THEN 1 END)
      INTO v_checked, v_failed
      FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = p_run_id;

    log_rule(p_run_id, 'POS_AMOUNT_MISMATCH', 'POS_SALES', 'WARN',
             v_checked, v_failed, 'net <> gross - discount; rows quarantined');
    IF v_failed > 0 THEN
      INSERT INTO NEXUS_STG.STG_REJECT
        (RUN_ID, ENTITY, RULE_CODE, SEVERITY, SOURCE_KEY, PAYLOAD)
      SELECT p_run_id, 'POS_SALES', 'POS_AMOUNT_MISMATCH', 'WARN',
             TO_CHAR(SALE_DATE, 'YYYY-MM-DD') || '|' || STORE_CODE || '|' || SKU,
             'gross=' || GROSS_AMOUNT || '; discount=' || DISCOUNT_AMOUNT || '; net=' || NET_AMOUNT
        FROM NEXUS_STG.S_POS_SALES
       WHERE BATCH_RUN_ID = p_run_id
         AND ABS(NET_AMOUNT - (GROSS_AMOUNT - DISCOUNT_AMOUNT)) > 0.05;

      DELETE FROM NEXUS_STG.S_POS_SALES
       WHERE BATCH_RUN_ID = p_run_id
         AND ABS(NET_AMOUNT - (GROSS_AMOUNT - DISCOUNT_AMOUNT)) > 0.05;
    END IF;
  END rule_pos_amount_mismatch;

  PROCEDURE rule_pos_future_date(p_run_id IN NUMBER) IS
    v_checked NUMBER;
    v_failed  NUMBER;
  BEGIN
    SELECT COUNT(*), COUNT(CASE WHEN SALE_DATE > TRUNC(SYSDATE) THEN 1 END)
      INTO v_checked, v_failed
      FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = p_run_id;

    log_rule(p_run_id, 'POS_FUTURE_SALE_DATE', 'POS_SALES', 'WARN',
             v_checked, v_failed, 'rows quarantined in STG_REJECT');
    IF v_failed > 0 THEN
      INSERT INTO NEXUS_STG.STG_REJECT
        (RUN_ID, ENTITY, RULE_CODE, SEVERITY, SOURCE_KEY, PAYLOAD)
      SELECT p_run_id, 'POS_SALES', 'POS_FUTURE_SALE_DATE', 'WARN',
             TO_CHAR(SALE_DATE, 'YYYY-MM-DD') || '|' || STORE_CODE || '|' || SKU,
             'sale_date=' || TO_CHAR(SALE_DATE, 'YYYY-MM-DD')
        FROM NEXUS_STG.S_POS_SALES
       WHERE BATCH_RUN_ID = p_run_id AND SALE_DATE > TRUNC(SYSDATE);

      DELETE FROM NEXUS_STG.S_POS_SALES
       WHERE BATCH_RUN_ID = p_run_id AND SALE_DATE > TRUNC(SYSDATE);
    END IF;
  END rule_pos_future_date;

  -- -------------------------------------------------------------------------
  -- Public entry point
  -- -------------------------------------------------------------------------
  FUNCTION RUN_ALL(p_run_id IN NUMBER) RETURN NUMBER IS
    v_crit NUMBER := 0;
  BEGIN
    rule_crm_duplicate_doc(p_run_id, v_crit);
    rule_crm_invalid_email(p_run_id);
    rule_crm_missing_segment(p_run_id);
    rule_erp_negative_price(p_run_id, v_crit);
    rule_erp_orphan_line_product(p_run_id, v_crit);
    rule_erp_orphan_line_order(p_run_id, v_crit);
    rule_erp_orphan_customer(p_run_id);
    rule_pos_duplicate_key(p_run_id, v_crit);
    rule_pos_unknown_sku(p_run_id);
    rule_pos_unknown_store(p_run_id);
    rule_pos_nonpositive_qty(p_run_id);
    rule_pos_negative_amount(p_run_id);
    rule_pos_amount_mismatch(p_run_id);
    rule_pos_future_date(p_run_id);
    COMMIT;
    RETURN v_crit;
  END RUN_ALL;

END PKG_DQ;
/
