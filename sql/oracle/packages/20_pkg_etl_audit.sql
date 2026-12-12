-- ===========================================================================
-- NEXUS_CTL.PKG_ETL_AUDIT
-- Durable audit trail for the Bash orchestrator (autonomous transactions).
-- ===========================================================================
SET DEFINE OFF
WHENEVER SQLERROR EXIT SQL.SQLCODE

CREATE OR REPLACE PACKAGE NEXUS_CTL.PKG_ETL_AUDIT AS
  FUNCTION START_RUN(p_pipeline     IN VARCHAR2,
                     p_mode         IN VARCHAR2,
                     p_triggered_by IN VARCHAR2,
                     p_host         IN VARCHAR2,
                     p_pid          IN VARCHAR2,
                     p_git          IN VARCHAR2) RETURN NUMBER;

  PROCEDURE END_RUN(p_run_id IN NUMBER,
                    p_status IN VARCHAR2,
                    p_rows   IN NUMBER DEFAULT 0,
                    p_error  IN VARCHAR2 DEFAULT NULL);

  FUNCTION START_STEP(p_run_id    IN NUMBER,
                      p_name      IN VARCHAR2,
                      p_step_order IN NUMBER) RETURN NUMBER;

  PROCEDURE END_STEP(p_step_id IN NUMBER,
                     p_status  IN VARCHAR2,
                     p_rows    IN NUMBER DEFAULT 0,
                     p_message IN VARCHAR2 DEFAULT NULL);

  FUNCTION LOG_ERROR(p_run_id  IN NUMBER,
                     p_step_id IN NUMBER,
                     p_severity IN VARCHAR2,
                     p_code    IN VARCHAR2,
                     p_message IN VARCHAR2,
                     p_details IN CLOB DEFAULT NULL) RETURN NUMBER;

  FUNCTION LOG_DQ(p_run_id  IN NUMBER,
                  p_rule    IN VARCHAR2,
                  p_entity  IN VARCHAR2,
                  p_severity IN VARCHAR2,
                  p_checked IN NUMBER,
                  p_failed  IN NUMBER,
                  p_samples IN VARCHAR2) RETURN NUMBER;

  FUNCTION REGISTER_FILE(p_run_id    IN NUMBER,
                         p_source    IN VARCHAR2,
                         p_file_name IN VARCHAR2,
                         p_direction IN VARCHAR2,
                         p_sha256    IN VARCHAR2,
                         p_size      IN NUMBER,
                         p_rows      IN NUMBER,
                         p_status    IN VARCHAR2 DEFAULT 'NEW') RETURN NUMBER;

  PROCEDURE UPDATE_FILE_STATUS(p_file_id IN NUMBER, p_status IN VARCHAR2);

  FUNCTION GET_WATERMARK(p_source IN VARCHAR2, p_entity IN VARCHAR2) RETURN VARCHAR2;

  PROCEDURE SET_WATERMARK(p_source  IN VARCHAR2,
                          p_entity  IN VARCHAR2,
                          p_value   IN VARCHAR2,
                          p_run_id  IN NUMBER);
END PKG_ETL_AUDIT;
/

CREATE OR REPLACE PACKAGE BODY NEXUS_CTL.PKG_ETL_AUDIT AS

  FUNCTION f_uuid RETURN VARCHAR2 IS
  BEGIN
    RETURN LOWER(REGEXP_REPLACE(RAWTOHEX(SYS_GUID()),
                  '(.{8})(.{4})(.{4})(.{4})(.{12})',
                  '\1-\2-\3-\4-\5'));
  END f_uuid;

  FUNCTION START_RUN(p_pipeline     IN VARCHAR2,
                     p_mode         IN VARCHAR2,
                     p_triggered_by IN VARCHAR2,
                     p_host         IN VARCHAR2,
                     p_pid          IN VARCHAR2,
                     p_git          IN VARCHAR2) RETURN NUMBER IS
    PRAGMA AUTONOMOUS_TRANSACTION;
    v_run_id NUMBER;
    v_uuid   VARCHAR2(40);
  BEGIN
    v_uuid := f_uuid;
    INSERT INTO NEXUS_CTL.ETL_RUN
      (RUN_UUID, PIPELINE, RUN_MODE, STATUS, TRIGGERED_BY, HOST_NAME, OS_PID, GIT_COMMIT)
    VALUES
      (v_uuid, UPPER(p_pipeline), UPPER(p_mode), 'RUNNING',
       SUBSTR(p_triggered_by, 1, 60), SUBSTR(p_host, 1, 120),
       SUBSTR(p_pid, 1, 20), SUBSTR(p_git, 1, 40))
    RETURNING RUN_ID INTO v_run_id;
    COMMIT;
    RETURN v_run_id;
  END START_RUN;

  PROCEDURE END_RUN(p_run_id IN NUMBER,
                    p_status IN VARCHAR2,
                    p_rows   IN NUMBER DEFAULT 0,
                    p_error  IN VARCHAR2 DEFAULT NULL) IS
    PRAGMA AUTONOMOUS_TRANSACTION;
  BEGIN
    UPDATE NEXUS_CTL.ETL_RUN
       SET STATUS        = p_status,
           FINISHED_AT   = SYSTIMESTAMP,
           DURATION_SEC  = ROUND((CAST(SYSTIMESTAMP AS DATE) - CAST(STARTED_AT AS DATE)) * 86400),
           ROWS_LOADED   = p_rows,
           ERROR_MESSAGE = SUBSTR(p_error, 1, 4000)
     WHERE RUN_ID = p_run_id;
    COMMIT;
  END END_RUN;

  FUNCTION START_STEP(p_run_id     IN NUMBER,
                      p_name       IN VARCHAR2,
                      p_step_order IN NUMBER) RETURN NUMBER IS
    PRAGMA AUTONOMOUS_TRANSACTION;
    v_step_id NUMBER;
  BEGIN
    INSERT INTO NEXUS_CTL.ETL_STEP (RUN_ID, STEP_ORDER, STEP_NAME, STATUS)
    VALUES (p_run_id, p_step_order, SUBSTR(p_name, 1, 80), 'RUNNING')
    RETURNING STEP_ID INTO v_step_id;
    COMMIT;
    RETURN v_step_id;
  END START_STEP;

  PROCEDURE END_STEP(p_step_id IN NUMBER,
                     p_status  IN VARCHAR2,
                     p_rows    IN NUMBER DEFAULT 0,
                     p_message IN VARCHAR2 DEFAULT NULL) IS
    PRAGMA AUTONOMOUS_TRANSACTION;
  BEGIN
    UPDATE NEXUS_CTL.ETL_STEP
       SET STATUS         = p_status,
           FINISHED_AT    = SYSTIMESTAMP,
           DURATION_SEC   = ROUND((CAST(SYSTIMESTAMP AS DATE) - CAST(STARTED_AT AS DATE)) * 86400),
           ROWS_PROCESSED = p_rows,
           MESSAGE        = SUBSTR(p_message, 1, 1000)
     WHERE STEP_ID = p_step_id;
    COMMIT;
  END END_STEP;

  FUNCTION LOG_ERROR(p_run_id   IN NUMBER,
                     p_step_id  IN NUMBER,
                     p_severity IN VARCHAR2,
                     p_code     IN VARCHAR2,
                     p_message  IN VARCHAR2,
                     p_details  IN CLOB DEFAULT NULL) RETURN NUMBER IS
    PRAGMA AUTONOMOUS_TRANSACTION;
    v_error_id NUMBER;
  BEGIN
    INSERT INTO NEXUS_CTL.ETL_ERROR
      (RUN_ID, STEP_ID, SEVERITY, ERROR_CODE, MESSAGE, DETAILS)
    VALUES
      (p_run_id, p_step_id, p_severity, SUBSTR(p_code, 1, 40),
       SUBSTR(p_message, 1, 4000), p_details)
    RETURNING ERROR_ID INTO v_error_id;
    COMMIT;
    RETURN v_error_id;
  END LOG_ERROR;

  FUNCTION LOG_DQ(p_run_id   IN NUMBER,
                  p_rule     IN VARCHAR2,
                  p_entity   IN VARCHAR2,
                  p_severity IN VARCHAR2,
                  p_checked  IN NUMBER,
                  p_failed   IN NUMBER,
                  p_samples  IN VARCHAR2) RETURN NUMBER IS
    PRAGMA AUTONOMOUS_TRANSACTION;
    v_dq_id  NUMBER;
    v_status VARCHAR2(10);
  BEGIN
    IF p_failed = 0 THEN
      v_status := 'PASS';
    ELSIF p_severity = 'CRITICAL' THEN
      v_status := 'FAIL';
    ELSE
      v_status := 'WARN';
    END IF;

    INSERT INTO NEXUS_CTL.DQ_RESULT
      (RUN_ID, RULE_CODE, ENTITY, SEVERITY, STATUS,
       RECORDS_CHECKED, RECORDS_FAILED, SAMPLE_KEYS)
    VALUES
      (p_run_id, SUBSTR(p_rule, 1, 60), SUBSTR(p_entity, 1, 40),
       p_severity, v_status, p_checked, p_failed, SUBSTR(p_samples, 1, 1000))
    RETURNING DQ_ID INTO v_dq_id;
    COMMIT;
    RETURN v_dq_id;
  END LOG_DQ;

  FUNCTION REGISTER_FILE(p_run_id    IN NUMBER,
                         p_source    IN VARCHAR2,
                         p_file_name IN VARCHAR2,
                         p_direction IN VARCHAR2,
                         p_sha256    IN VARCHAR2,
                         p_size      IN NUMBER,
                         p_rows      IN NUMBER,
                         p_status    IN VARCHAR2 DEFAULT 'NEW') RETURN NUMBER IS
    PRAGMA AUTONOMOUS_TRANSACTION;
    v_file_id NUMBER;
  BEGIN
    INSERT INTO NEXUS_CTL.FILE_REGISTRY
      (RUN_ID, SOURCE_SYSTEM, FILE_NAME, DIRECTION, SHA256, SIZE_BYTES, ROW_COUNT, STATUS)
    VALUES
      (p_run_id, SUBSTR(p_source, 1, 20), SUBSTR(p_file_name, 1, 255),
       p_direction, p_sha256, p_size, p_rows, p_status)
    RETURNING FILE_ID INTO v_file_id;
    COMMIT;
    RETURN v_file_id;
  END REGISTER_FILE;

  PROCEDURE UPDATE_FILE_STATUS(p_file_id IN NUMBER, p_status IN VARCHAR2) IS
    PRAGMA AUTONOMOUS_TRANSACTION;
  BEGIN
    UPDATE NEXUS_CTL.FILE_REGISTRY
       SET STATUS    = p_status,
           LOADED_AT = CASE WHEN p_status = 'LOADED' THEN SYSTIMESTAMP ELSE LOADED_AT END
     WHERE FILE_ID = p_file_id;
    COMMIT;
  END UPDATE_FILE_STATUS;

  FUNCTION GET_WATERMARK(p_source IN VARCHAR2, p_entity IN VARCHAR2) RETURN VARCHAR2 IS
    v_value VARCHAR2(64);
  BEGIN
    SELECT WATERMARK_VALUE
      INTO v_value
      FROM NEXUS_CTL.WATERMARK
     WHERE SOURCE_SYSTEM = p_source
       AND ENTITY = p_entity;
    RETURN v_value;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      RETURN NULL;
  END GET_WATERMARK;

  PROCEDURE SET_WATERMARK(p_source IN VARCHAR2,
                          p_entity IN VARCHAR2,
                          p_value  IN VARCHAR2,
                          p_run_id IN NUMBER) IS
    PRAGMA AUTONOMOUS_TRANSACTION;
  BEGIN
    MERGE INTO NEXUS_CTL.WATERMARK t
    USING (SELECT p_source AS SOURCE_SYSTEM, p_entity AS ENTITY FROM DUAL) s
       ON (t.SOURCE_SYSTEM = s.SOURCE_SYSTEM AND t.ENTITY = s.ENTITY)
    WHEN MATCHED THEN UPDATE
       SET WATERMARK_VALUE = p_value,
           LAST_RUN_ID     = p_run_id,
           UPDATED_AT      = SYSTIMESTAMP
    WHEN NOT MATCHED THEN INSERT
       (SOURCE_SYSTEM, ENTITY, WATERMARK_VALUE, LAST_RUN_ID, UPDATED_AT)
    VALUES
       (p_source, p_entity, p_value, p_run_id, SYSTIMESTAMP);
    COMMIT;
  END SET_WATERMARK;

END PKG_ETL_AUDIT;
/
