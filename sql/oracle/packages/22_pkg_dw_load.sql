-- ===========================================================================
-- NEXUS_DW.PKG_DWH_LOAD - dimensional load (SCD2 customer/product, SCD1 store,
-- transactional fact with point-in-time dimension lookups).
-- Every function returns the number of processed rows.
-- ===========================================================================
SET DEFINE OFF
WHENEVER SQLERROR EXIT SQL.SQLCODE

CREATE OR REPLACE PACKAGE NEXUS_DW.PKG_DWH_LOAD AS
  FUNCTION LOAD_DIM_CUSTOMER(p_run_id IN NUMBER) RETURN NUMBER;
  FUNCTION LOAD_DIM_PRODUCT(p_run_id IN NUMBER) RETURN NUMBER;
  FUNCTION LOAD_DIM_STORE(p_run_id IN NUMBER) RETURN NUMBER;
  FUNCTION LOAD_FACT_SALES(p_run_id IN NUMBER) RETURN NUMBER;
END PKG_DWH_LOAD;
/

CREATE OR REPLACE PACKAGE BODY NEXUS_DW.PKG_DWH_LOAD AS

  -- -------------------------------------------------------------------------
  -- Helpers
  -- -------------------------------------------------------------------------
  -- -------------------------------------------------------------------------
  -- STANDARD_HASH is a SQL function, not a PL/SQL built-in; call it through
  -- dynamic SQL so the package body compiles on Oracle 23ai Free.
  -- -------------------------------------------------------------------------
  FUNCTION f_sha256(p_text IN VARCHAR2) RETURN VARCHAR2 IS
    v_hash VARCHAR2(64);
  BEGIN
    EXECUTE IMMEDIATE 'SELECT RAWTOHEX(STANDARD_HASH(:1, ''SHA256'')) FROM DUAL'
      INTO v_hash USING p_text;
    RETURN v_hash;
  END f_sha256;

  FUNCTION f_hash_customer(p_rec IN NEXUS_STG.S_CUSTOMER%ROWTYPE) RETURN VARCHAR2 IS
  BEGIN
    RETURN f_sha256(
      NVL(UPPER(TRIM(p_rec.DOC_TYPE)),   '~') || '|' ||
      NVL(UPPER(TRIM(p_rec.DOC_NUMBER)), '~') || '|' ||
      NVL(UPPER(TRIM(p_rec.FIRST_NAME)), '~') || '|' ||
      NVL(UPPER(TRIM(p_rec.LAST_NAME)),  '~') || '|' ||
      NVL(UPPER(TRIM(p_rec.EMAIL)),      '~') || '|' ||
      NVL(TRIM(p_rec.PHONE),             '~') || '|' ||
      NVL(UPPER(TRIM(p_rec.CITY)),       '~') || '|' ||
      NVL(UPPER(TRIM(p_rec.REGION)),     '~') || '|' ||
      NVL(UPPER(TRIM(p_rec.SEGMENT)),    '~'));
  END f_hash_customer;

  FUNCTION f_hash_product(p_rec IN NEXUS_STG.S_PRODUCT%ROWTYPE) RETURN VARCHAR2 IS
  BEGIN
    RETURN f_sha256(
      NVL(UPPER(TRIM(p_rec.SKU)),          '~') || '|' ||
      NVL(UPPER(TRIM(p_rec.PRODUCT_NAME)), '~') || '|' ||
      NVL(UPPER(TRIM(p_rec.CATEGORY)),     '~') || '|' ||
      NVL(UPPER(TRIM(p_rec.BRAND)),        '~') || '|' ||
      TO_CHAR(p_rec.UNIT_PRICE, 'FM9999999990.00') || '|' ||
      TO_CHAR(p_rec.UNIT_COST,  'FM9999999990.00') || '|' ||
      p_rec.IS_ACTIVE);
  END f_hash_product;

  -- -------------------------------------------------------------------------
  -- SCD2: customers
  -- -------------------------------------------------------------------------
  FUNCTION LOAD_DIM_CUSTOMER(p_run_id IN NUMBER) RETURN NUMBER IS
    v_hash    VARCHAR2(64);
    v_key     NUMBER;
    v_version NUMBER(4);
    v_old_hash VARCHAR2(64);
    v_valid_from TIMESTAMP;
    v_found   BOOLEAN;
    v_rows    NUMBER := 0;
  BEGIN
    FOR r IN (SELECT *
                FROM NEXUS_STG.S_CUSTOMER
               WHERE BATCH_RUN_ID = p_run_id
               ORDER BY CUSTOMER_ID) LOOP
      v_hash := f_hash_customer(r);
      v_found := FALSE;

      BEGIN
        SELECT CUSTOMER_KEY, VERSION_NO, ROW_HASH, VALID_FROM
          INTO v_key, v_version, v_old_hash, v_valid_from
          FROM NEXUS_DW.DIM_CUSTOMER
         WHERE CUSTOMER_ID = r.CUSTOMER_ID
           AND IS_CURRENT = 'Y';
        v_found := TRUE;
      EXCEPTION
        WHEN NO_DATA_FOUND THEN
          v_found := FALSE;
      END;

      IF NOT v_found THEN
        INSERT INTO NEXUS_DW.DIM_CUSTOMER
          (CUSTOMER_ID, DOC_TYPE, DOC_NUMBER, FULL_NAME, EMAIL, PHONE,
           CITY, REGION, SEGMENT, VALID_FROM, VALID_TO, IS_CURRENT,
           VERSION_NO, ROW_HASH)
        VALUES
          (r.CUSTOMER_ID, r.DOC_TYPE, r.DOC_NUMBER,
           TRIM(r.FIRST_NAME || ' ' || r.LAST_NAME), r.EMAIL, r.PHONE,
           r.CITY, r.REGION, NVL(r.SEGMENT, 'RETAIL'),
           r.SRC_CREATED_AT, TIMESTAMP '9999-12-31 23:59:59', 'Y',
           1, v_hash);
        v_rows := v_rows + 1;

      ELSIF v_old_hash <> v_hash THEN
        UPDATE NEXUS_DW.DIM_CUSTOMER
           SET IS_CURRENT = 'N',
               VALID_TO   = GREATEST(r.SRC_UPDATED_AT - INTERVAL '1' SECOND, v_valid_from)
         WHERE CUSTOMER_KEY = v_key;

        INSERT INTO NEXUS_DW.DIM_CUSTOMER
          (CUSTOMER_ID, DOC_TYPE, DOC_NUMBER, FULL_NAME, EMAIL, PHONE,
           CITY, REGION, SEGMENT, VALID_FROM, VALID_TO, IS_CURRENT,
           VERSION_NO, ROW_HASH)
        VALUES
          (r.CUSTOMER_ID, r.DOC_TYPE, r.DOC_NUMBER,
           TRIM(r.FIRST_NAME || ' ' || r.LAST_NAME), r.EMAIL, r.PHONE,
           r.CITY, r.REGION, NVL(r.SEGMENT, 'RETAIL'),
           r.SRC_UPDATED_AT, TIMESTAMP '9999-12-31 23:59:59', 'Y',
           v_version + 1, v_hash);
        v_rows := v_rows + 1;
      END IF;
    END LOOP;

    COMMIT;
    RETURN v_rows;
  END LOAD_DIM_CUSTOMER;

  -- -------------------------------------------------------------------------
  -- SCD2: products
  -- -------------------------------------------------------------------------
  FUNCTION LOAD_DIM_PRODUCT(p_run_id IN NUMBER) RETURN NUMBER IS
    v_hash    VARCHAR2(64);
    v_key     NUMBER;
    v_version NUMBER(4);
    v_old_hash VARCHAR2(64);
    v_valid_from TIMESTAMP;
    v_found   BOOLEAN;
    v_rows    NUMBER := 0;
  BEGIN
    FOR r IN (SELECT *
                FROM NEXUS_STG.S_PRODUCT
               WHERE BATCH_RUN_ID = p_run_id
               ORDER BY PRODUCT_ID) LOOP
      v_hash := f_hash_product(r);
      v_found := FALSE;

      BEGIN
        SELECT PRODUCT_KEY, VERSION_NO, ROW_HASH, VALID_FROM
          INTO v_key, v_version, v_old_hash, v_valid_from
          FROM NEXUS_DW.DIM_PRODUCT
         WHERE PRODUCT_ID = r.PRODUCT_ID
           AND IS_CURRENT = 'Y';
        v_found := TRUE;
      EXCEPTION
        WHEN NO_DATA_FOUND THEN
          v_found := FALSE;
      END;

      IF NOT v_found THEN
        INSERT INTO NEXUS_DW.DIM_PRODUCT
          (PRODUCT_ID, SKU, PRODUCT_NAME, CATEGORY, BRAND, UNIT_PRICE,
           UNIT_COST, IS_ACTIVE, VALID_FROM, VALID_TO, IS_CURRENT,
           VERSION_NO, ROW_HASH)
        VALUES
          (r.PRODUCT_ID, r.SKU, r.PRODUCT_NAME, r.CATEGORY, r.BRAND,
           r.UNIT_PRICE, r.UNIT_COST, r.IS_ACTIVE,
           r.SRC_CREATED_AT, TIMESTAMP '9999-12-31 23:59:59', 'Y',
           1, v_hash);
        v_rows := v_rows + 1;

      ELSIF v_old_hash <> v_hash THEN
        UPDATE NEXUS_DW.DIM_PRODUCT
           SET IS_CURRENT = 'N',
               VALID_TO   = GREATEST(r.SRC_UPDATED_AT - INTERVAL '1' SECOND, v_valid_from)
         WHERE PRODUCT_KEY = v_key;

        INSERT INTO NEXUS_DW.DIM_PRODUCT
          (PRODUCT_ID, SKU, PRODUCT_NAME, CATEGORY, BRAND, UNIT_PRICE,
           UNIT_COST, IS_ACTIVE, VALID_FROM, VALID_TO, IS_CURRENT,
           VERSION_NO, ROW_HASH)
        VALUES
          (r.PRODUCT_ID, r.SKU, r.PRODUCT_NAME, r.CATEGORY, r.BRAND,
           r.UNIT_PRICE, r.UNIT_COST, r.IS_ACTIVE,
           r.SRC_UPDATED_AT, TIMESTAMP '9999-12-31 23:59:59', 'Y',
           v_version + 1, v_hash);
        v_rows := v_rows + 1;
      END IF;
    END LOOP;

    COMMIT;
    RETURN v_rows;
  END LOAD_DIM_PRODUCT;

  -- -------------------------------------------------------------------------
  -- SCD1: stores
  -- -------------------------------------------------------------------------
  FUNCTION LOAD_DIM_STORE(p_run_id IN NUMBER) RETURN NUMBER IS
    v_rows NUMBER;
  BEGIN
    MERGE INTO NEXUS_DW.DIM_STORE t
    USING (SELECT STORE_ID, STORE_CODE, STORE_NAME, CITY, REGION, CHANNEL
             FROM NEXUS_STG.S_STORE
            WHERE BATCH_RUN_ID = p_run_id) s
       ON (t.STORE_ID = s.STORE_ID)
    WHEN MATCHED THEN UPDATE
       SET t.STORE_CODE   = s.STORE_CODE,
           t.STORE_NAME   = s.STORE_NAME,
           t.CITY         = s.CITY,
           t.REGION       = s.REGION,
           t.CHANNEL      = s.CHANNEL,
           t.LAST_LOADED_AT = SYSTIMESTAMP
    WHEN NOT MATCHED THEN INSERT
       (STORE_ID, STORE_CODE, STORE_NAME, CITY, REGION, CHANNEL)
    VALUES
       (s.STORE_ID, s.STORE_CODE, s.STORE_NAME, s.CITY, s.REGION, s.CHANNEL);

    v_rows := SQL%ROWCOUNT;
    COMMIT;
    RETURN v_rows;
  END LOAD_DIM_STORE;

  -- -------------------------------------------------------------------------
  -- Fact table: ERP order lines + legacy POS aggregate rows
  -- -------------------------------------------------------------------------
  FUNCTION LOAD_FACT_SALES(p_run_id IN NUMBER) RETURN NUMBER IS
    v_rows NUMBER := 0;
  BEGIN
    -- ERP: one row per paid order line, point-in-time dimension lookups.
    MERGE INTO NEXUS_DW.FCT_SALES t
    USING (
      SELECT TO_NUMBER(TO_CHAR(o.ORDER_TS, 'YYYYMMDD')) AS DATE_KEY,
             NVL(dc.CUSTOMER_KEY, -1) AS CUSTOMER_KEY,
             NVL(dp.PRODUCT_KEY, -1)  AS PRODUCT_KEY,
             NVL(ds.STORE_KEY, -1)    AS STORE_KEY,
             'ERP' AS SOURCE_SYSTEM,
             TO_CHAR(ol.ORDER_LINE_ID) AS SOURCE_DOC_ID,
             ol.QUANTITY,
             ol.UNIT_PRICE * ol.QUANTITY AS GROSS_AMOUNT,
             ol.DISCOUNT_AMOUNT,
             ol.LINE_NET AS NET_AMOUNT,
             NVL(dp.UNIT_COST, 0) * ol.QUANTITY AS COST_AMOUNT,
             o.CURRENCY
        FROM NEXUS_STG.S_ORDER o
        JOIN NEXUS_STG.S_ORDER_LINE ol
          ON ol.ORDER_ID = o.ORDER_ID
         AND ol.BATCH_RUN_ID = p_run_id
        LEFT JOIN NEXUS_DW.DIM_CUSTOMER dc
          ON dc.CUSTOMER_ID = o.CUSTOMER_ID
         AND o.ORDER_TS BETWEEN dc.VALID_FROM AND dc.VALID_TO
        LEFT JOIN NEXUS_DW.DIM_PRODUCT dp
          ON dp.PRODUCT_ID = ol.PRODUCT_ID
         AND o.ORDER_TS BETWEEN dp.VALID_FROM AND dp.VALID_TO
        LEFT JOIN NEXUS_DW.DIM_STORE ds
          ON ds.STORE_CODE = o.STORE_CODE
       WHERE o.BATCH_RUN_ID = p_run_id
         AND o.STATUS = 'PAID'
    ) s
    ON (t.SOURCE_SYSTEM = s.SOURCE_SYSTEM AND t.SOURCE_DOC_ID = s.SOURCE_DOC_ID)
    WHEN MATCHED THEN UPDATE
       SET t.DATE_KEY        = s.DATE_KEY,
           t.CUSTOMER_KEY    = s.CUSTOMER_KEY,
           t.PRODUCT_KEY     = s.PRODUCT_KEY,
           t.STORE_KEY       = s.STORE_KEY,
           t.QUANTITY        = s.QUANTITY,
           t.GROSS_AMOUNT    = s.GROSS_AMOUNT,
           t.DISCOUNT_AMOUNT = s.DISCOUNT_AMOUNT,
           t.NET_AMOUNT      = s.NET_AMOUNT,
           t.COST_AMOUNT     = s.COST_AMOUNT,
           t.CURRENCY        = s.CURRENCY,
           t.RUN_ID          = p_run_id,
           t.LOADED_AT       = SYSTIMESTAMP
    WHEN NOT MATCHED THEN INSERT
       (DATE_KEY, CUSTOMER_KEY, PRODUCT_KEY, STORE_KEY, SOURCE_SYSTEM,
        SOURCE_DOC_ID, QUANTITY, GROSS_AMOUNT, DISCOUNT_AMOUNT, NET_AMOUNT,
        COST_AMOUNT, CURRENCY, RUN_ID)
    VALUES
       (s.DATE_KEY, s.CUSTOMER_KEY, s.PRODUCT_KEY, s.STORE_KEY, s.SOURCE_SYSTEM,
        s.SOURCE_DOC_ID, s.QUANTITY, s.GROSS_AMOUNT, s.DISCOUNT_AMOUNT, s.NET_AMOUNT,
        s.COST_AMOUNT, s.CURRENCY, p_run_id);

    v_rows := v_rows + SQL%ROWCOUNT;

    -- Legacy POS: aggregated daily sales per store/SKU (current product version).
    MERGE INTO NEXUS_DW.FCT_SALES t
    USING (
      SELECT TO_NUMBER(TO_CHAR(p.SALE_DATE, 'YYYYMMDD')) AS DATE_KEY,
             -1 AS CUSTOMER_KEY,
             NVL(dp.PRODUCT_KEY, -1) AS PRODUCT_KEY,
             NVL(ds.STORE_KEY, -1)   AS STORE_KEY,
             'LEGACY_POS' AS SOURCE_SYSTEM,
             TO_CHAR(p.SALE_DATE, 'YYYY-MM-DD') || '|' || p.STORE_CODE || '|' || p.SKU AS SOURCE_DOC_ID,
             p.QUANTITY,
             p.GROSS_AMOUNT,
             p.DISCOUNT_AMOUNT,
             p.NET_AMOUNT,
             NVL(dp.UNIT_COST, 0) * p.QUANTITY AS COST_AMOUNT,
             p.CURRENCY
        FROM NEXUS_STG.S_POS_SALES p
        LEFT JOIN NEXUS_DW.DIM_PRODUCT dp
          ON dp.SKU = p.SKU
         AND dp.IS_CURRENT = 'Y'
        LEFT JOIN NEXUS_DW.DIM_STORE ds
          ON ds.STORE_CODE = p.STORE_CODE
       WHERE p.BATCH_RUN_ID = p_run_id
    ) s
    ON (t.SOURCE_SYSTEM = s.SOURCE_SYSTEM AND t.SOURCE_DOC_ID = s.SOURCE_DOC_ID)
    WHEN MATCHED THEN UPDATE
       SET t.DATE_KEY        = s.DATE_KEY,
           t.CUSTOMER_KEY    = s.CUSTOMER_KEY,
           t.PRODUCT_KEY     = s.PRODUCT_KEY,
           t.STORE_KEY       = s.STORE_KEY,
           t.QUANTITY        = s.QUANTITY,
           t.GROSS_AMOUNT    = s.GROSS_AMOUNT,
           t.DISCOUNT_AMOUNT = s.DISCOUNT_AMOUNT,
           t.NET_AMOUNT      = s.NET_AMOUNT,
           t.COST_AMOUNT     = s.COST_AMOUNT,
           t.CURRENCY        = s.CURRENCY,
           t.RUN_ID          = p_run_id,
           t.LOADED_AT       = SYSTIMESTAMP
    WHEN NOT MATCHED THEN INSERT
       (DATE_KEY, CUSTOMER_KEY, PRODUCT_KEY, STORE_KEY, SOURCE_SYSTEM,
        SOURCE_DOC_ID, QUANTITY, GROSS_AMOUNT, DISCOUNT_AMOUNT, NET_AMOUNT,
        COST_AMOUNT, CURRENCY, RUN_ID)
    VALUES
       (s.DATE_KEY, s.CUSTOMER_KEY, s.PRODUCT_KEY, s.STORE_KEY, s.SOURCE_SYSTEM,
        s.SOURCE_DOC_ID, s.QUANTITY, s.GROSS_AMOUNT, s.DISCOUNT_AMOUNT, s.NET_AMOUNT,
        s.COST_AMOUNT, s.CURRENCY, p_run_id);

    v_rows := v_rows + SQL%ROWCOUNT;
    COMMIT;
    RETURN v_rows;
  END LOAD_FACT_SALES;

END PKG_DWH_LOAD;
/
