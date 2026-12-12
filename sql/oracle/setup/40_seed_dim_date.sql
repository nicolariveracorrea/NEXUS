-- ===========================================================================
-- Dimension date: 2015-01-01 .. 2035-12-31 (+ UNKNOWN member)
-- ===========================================================================
SET DEFINE OFF
SET SERVEROUTPUT ON
WHENEVER SQLERROR EXIT SQL.SQLCODE

DECLARE
  v_first DATE := DATE '2015-01-01';
  v_last  DATE := DATE '2035-12-31';
  v_date  DATE;
  v_dow   NUMBER(1);
BEGIN
  INSERT INTO NEXUS_DW.DIM_DATE
    (DATE_KEY, FULL_DATE, YEAR_NUMBER, QUARTER_NUMBER, MONTH_NUMBER,
     MONTH_NAME, DAY_NUMBER, DAY_OF_WEEK, DAY_NAME, ISO_WEEK, IS_WEEKEND)
  VALUES
    (-1, DATE '1900-01-01', 1900, 1, 1, 'UNKNOWN', 1, 1, 'UNKNOWN', 1, 'N');

  FOR i IN 0 .. (v_last - v_first) LOOP
    v_date := v_first + i;
    v_dow  := TRUNC(v_date) - TRUNC(v_date, 'IW') + 1;

    INSERT INTO NEXUS_DW.DIM_DATE
      (DATE_KEY, FULL_DATE, YEAR_NUMBER, QUARTER_NUMBER, MONTH_NUMBER,
       MONTH_NAME, DAY_NUMBER, DAY_OF_WEEK, DAY_NAME, ISO_WEEK, IS_WEEKEND)
    VALUES
      (TO_NUMBER(TO_CHAR(v_date, 'YYYYMMDD')),
       v_date,
       TO_NUMBER(TO_CHAR(v_date, 'YYYY')),
       TO_NUMBER(TO_CHAR(v_date, 'Q')),
       TO_NUMBER(TO_CHAR(v_date, 'MM')),
       TRIM(TO_CHAR(v_date, 'FMMONTH', 'NLS_DATE_LANGUAGE=ENGLISH')),
       TO_NUMBER(TO_CHAR(v_date, 'DD')),
       v_dow,
       TRIM(TO_CHAR(v_date, 'FMDAY', 'NLS_DATE_LANGUAGE=ENGLISH')),
       TO_NUMBER(TO_CHAR(v_date, 'IW')),
       CASE WHEN v_dow >= 6 THEN 'Y' ELSE 'N' END);
  END LOOP;

  COMMIT;
  DBMS_OUTPUT.PUT_LINE('DIM_DATE populated: ' || TO_CHAR(v_last - v_first + 1) || ' days');
END;
/
