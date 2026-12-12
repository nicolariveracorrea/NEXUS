# JOB_UTL_SUPPORT · jobs de control

**Tipo:** Parallel jobs mínimos (Row Generator + Oracle Connector PL/SQL)  
**Carpeta sugerida:** `Jobs/30_Utilities`  
**Estado:** especificación construible; no ejecutada en este repo.

Este documento cubre los jobs de control que invoca `JSQ_NEXUS_DAILY`. Todos comparten el patrón:

```text
GEN_ONE_ROW (1 fila) → ORA_CALL_<job> (Oracle Connector, Write mode = PL/SQL)
```

El Row Generator emite una fila con los parámetros necesarios; el Oracle Connector ejecuta un bloque PL/SQL que llama a los paquetes existentes, registra `ETL_STEP`/`ETL_ERROR` y lanza excepción si la corrida debe abortar. No se inventan tablas ni paquetes de control: se usan `NEXUS_CTL.PKG_ETL_AUDIT`, `NEXUS_STG.PKG_DQ`, `NEXUS_STG.PKG_STG_ADMIN` y `NEXUS_DW.PKG_DWH_LOAD`.

Convención de pasos (misma numeración que Bash):

| Orden | Paso | Job |
|---|---|---|
| 1 | `PREFLIGHT` | `JOB_UTL_PREFLIGHT` |
| 2 | `PRUNE_STAGING` | `JOB_UTL_PRUNE_STAGING` |
| 13 | `DQ_CHECKS` | `JOB_UTL_DQ_CHECKS` |
| 18 | `VERIFY_RECONCILIATION` | `JOB_UTL_RECONCILE` |
| 19 | `UPDATE_WATERMARKS` | `JOB_UTL_UPDATE_WATERMARKS` |
| — | cierre | `JOB_UTL_END_RUN` / `JOB_UTL_FAIL_RUN` |

Los pasos 3–12 (extracción/staging) no crean filas `ETL_STEP`; quedan en Director y en el resumen de `JOB_UTL_RECONCILE`. Es un gap consciente, documentado en el README principal.

---

## 1. JOB_UTL_PREFLIGHT

**Propósito:** validar que la corrida existe, que los parámetros son coherentes y que el warehouse está inicializado antes de tocar staging.

**Parámetros:** `RUN_ID` (Integer), `RUN_MODE` (String), `RUN_DATE` (String).

**Stages:** `GEN_ONE_ROW` → `ORA_CALL_PREFLIGHT`.

**Bloque PL/SQL:**

```sql
DECLARE
  V_STEP  NUMBER := NULL;
  V_ROWS  NUMBER := 0;
  V_MODE  VARCHAR2(12);
  V_DATE  VARCHAR2(10);
  V_DIM   NUMBER := 0;
BEGIN
  V_STEP := NEXUS_CTL.PKG_ETL_AUDIT.START_STEP(:RUN_ID, 'PREFLIGHT', 1);

  SELECT RUN_MODE INTO V_MODE
    FROM NEXUS_CTL.VW_RUNS
   WHERE RUN_ID = :RUN_ID;

  IF V_MODE NOT IN ('FULL', 'INCREMENTAL') THEN
    RAISE_APPLICATION_ERROR(-20010, 'RUN_MODE inválido en ETL_RUN: ' || V_MODE);
  END IF;

  IF :RUN_MODE NOT IN ('FULL', 'INCREMENTAL') THEN
    RAISE_APPLICATION_ERROR(-20011, 'Parámetro RUN_MODE inválido: ' || :RUN_MODE);
  END IF;

  IF :RUN_MODE <> V_MODE THEN
    RAISE_APPLICATION_ERROR(-20012,
      'RUN_MODE del job (' || :RUN_MODE || ') no coincide con ETL_RUN (' || V_MODE || ')');
  END IF;

  V_DATE := :RUN_DATE;
  IF NOT REGEXP_LIKE(V_DATE, '^[0-9]{4}-[0-9]{2}-[0-9]{2}$') THEN
    RAISE_APPLICATION_ERROR(-20013, 'RUN_DATE inválida: ' || V_DATE);
  END IF;
  IF V_DATE = '1970-01-01' THEN
    RAISE_APPLICATION_ERROR(-20014, 'RUN_DATE es el centinela; pase la fecha real');
  END IF;

  SELECT COUNT(*) INTO V_DIM FROM NEXUS_DW.DIM_DATE;
  IF V_DIM <= 3000 THEN
    RAISE_APPLICATION_ERROR(-20015,
      'DIM_DATE parece vacío (' || V_DIM || ' filas); ejecute el seed del DW');
  END IF;

  NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
    V_STEP, 'SUCCESS', 0,
    'preflight OK: run=' || :RUN_ID || ' mode=' || :RUN_MODE || ' date=' || V_DATE);

EXCEPTION
  WHEN OTHERS THEN
    BEGIN
      IF V_STEP IS NOT NULL THEN
        NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
          V_STEP, 'FAILED', 0, SUBSTR(SQLERRM,1,1000));
      END IF;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    RAISE;
END;
```

**Validaciones adicionales recomendadas (opcionales):**

- `ETL_RUN.STATUS='RUNNING'`; si ya está `SUCCESS`/`FAILED`, no reejecutar sin decisión del operador. El bloque de arriba no lo exige porque un reintento puede reabrir la corrida; si su política lo prohíbe, agregue:
  ```sql
  IF V_STATUS <> 'RUNNING' THEN RAISE_APPLICATION_ERROR(-20016, ...); END IF;
  ```
- Existencia de packages válidos (`ALL_OBJECTS`), solo si los grants permiten verlos.
- Existencia del archivo POS si `SKIP_POS=0`; el bloque PL/SQL no puede ver el filesystem del engine. Use un `Exec Command`/`Routine` o valide en el scheduler.

**Aceptación:** `ETL_STEP` con `STEP_NAME='PREFLIGHT'`, `STATUS='SUCCESS'`, mensaje con `run/mode/date`; `DIM_DATE > 3000`; `RUN_MODE` coincide con `ETL_RUN`.

**Evidencia:** captura del job, `dsjob -logsum`, fila de `VW_RUN_STEPS`.

---

## 2. JOB_UTL_PRUNE_STAGING

**Propósito:** limpiar staging al inicio de la corrida, igual que `PRUNE_STAGING` de Bash.

**Parámetros:** `RUN_ID` (Integer).

**Stages:** `GEN_ONE_ROW` → `ORA_CALL_PRUNE`.

**Bloque PL/SQL:**

```sql
DECLARE
  V_STEP NUMBER := NULL;
BEGIN
  V_STEP := NEXUS_CTL.PKG_ETL_AUDIT.START_STEP(:RUN_ID, 'PRUNE_STAGING', 2);

  NEXUS_STG.PKG_STG_ADMIN.PRUNE_ALL(30);

  NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
    V_STEP, 'SUCCESS', 0,
    'staging truncado; rechazos >30 días depurados');

EXCEPTION
  WHEN OTHERS THEN
    BEGIN
      IF V_STEP IS NOT NULL THEN
        NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
          V_STEP, 'FAILED', 0, SUBSTR(SQLERRM,1,1000));
      END IF;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    RAISE;
END;
```

**Advertencia:** `PRUNE_ALL` hace `TRUNCATE` de **todas** las tablas `S_*`. No ejecute dos secuencias en paralelo ni lo use en medio de una corrida. Si `SKIP_PRUNE=1`, la secuencia omite este job; los `DELETE` por `RUN_ID` de los targets siguen protegiendo la corrida actual.

**Aceptación:** paso `PRUNE_STAGING` SUCCESS; staging vacío después del prune; no hay otra corrida concurrente.

**Evidencia:** captura del job, consulta `SELECT COUNT(*)` de las seis `S_*` antes/después, log de Director.

---

## 3. JOB_UTL_DQ_CHECKS

**Propósito:** ejecutar las 14 reglas de `NEXUS_STG.PKG_DQ` y abortar si hay una regla CRITICAL fallida.

**Parámetros:** `RUN_ID` (Integer).

**Stages:** `GEN_ONE_ROW` → `ORA_CALL_DQ`.

**Bloque PL/SQL:**

```sql
DECLARE
  V_STEP    NUMBER := NULL;
  V_CRIT    NUMBER := 0;
  V_CHECKED NUMBER := 0;
  V_DUMMY   NUMBER := 0;
BEGIN
  V_STEP := NEXUS_CTL.PKG_ETL_AUDIT.START_STEP(:RUN_ID, 'DQ_CHECKS', 13);

  V_CRIT := NEXUS_STG.PKG_DQ.RUN_ALL(:RUN_ID);

  SELECT NVL(SUM(RECORDS_CHECKED), 0)
    INTO V_CHECKED
    FROM NEXUS_CTL.VW_DQ_RESULTS
   WHERE RUN_ID = :RUN_ID;

  IF V_CRIT > 0 THEN
    V_DUMMY := NEXUS_CTL.PKG_ETL_AUDIT.LOG_ERROR(
      :RUN_ID, V_STEP, 'CRITICAL', 'DQ_CRITICAL',
      'DataStage DQ: ' || V_CRIT || ' regla(s) CRITICAL fallida(s)');

    NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
      V_STEP, 'FAILED', V_CHECKED,
      'critical DQ failures=' || V_CRIT);

    RAISE_APPLICATION_ERROR(-20020,
      'NEXUS DQ critical failures: ' || V_CRIT);
  END IF;

  NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
    V_STEP, 'SUCCESS', V_CHECKED,
    'DQ OK: 0 critical failures');

EXCEPTION
  WHEN OTHERS THEN
    BEGIN
      IF V_STEP IS NOT NULL THEN
        NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
          V_STEP, 'FAILED', 0, SUBSTR(SQLERRM,1,1000));
      END IF;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    RAISE;
END;
```

Si `RUN_ALL` lanza una excepción, el manejador cierra el paso como `FAILED` y relanza; la secuencia aborta. `PKG_DQ` ya inserta `DQ_RESULT` y mueve POS a `STG_REJECT` para WARN. No duplique esas reglas en DataStage.

**Aceptación:** paso `DQ_CHECKS` SUCCESS; `SELECT COUNT(*) FROM VW_DQ_RESULTS WHERE RUN_ID=... AND SEVERITY='CRITICAL' AND STATUS='FAIL'` = 0; `VW_DQ_RESULTS` tiene filas de las 14 reglas; `STG_REJECT` contiene las cuarentenas POS esperadas.

**Evidencia:** `dq.txt` con reglas/estados/conteos, `rejects.txt`, captura de Director, log.

---

## 4. JOB_UTL_RECONCILE

**Propósito:** replicar `sql/oracle/verify/90_verify_run.sql` como bloque PL/SQL y registrar el paso 18. Es la barrera que impide avanzar watermarks si los números no cuadran.

**Parámetros:** `RUN_ID` (Integer).

**Stages:** `GEN_ONE_ROW` → `ORA_CALL_RECONCILE`.

**Bloque PL/SQL:**

```sql
DECLARE
  V_STEP    NUMBER := NULL;
  V_ROWS    NUMBER := 0;
  V_BAD     NUMBER := 0;
  V_DUMMY   NUMBER := 0;
  V_TOTAL   NUMBER := 0;
  V_NET     NUMBER := 0;
  V_MARGIN  NUMBER := 0;
BEGIN
  V_STEP := NEXUS_CTL.PKG_ETL_AUDIT.START_STEP(
              :RUN_ID, 'VERIFY_RECONCILIATION', 18);

  -- 1. La corrida existe.
  SELECT COUNT(*) INTO V_BAD FROM NEXUS_CTL.VW_RUNS WHERE RUN_ID = :RUN_ID;
  IF V_BAD = 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'run ' || :RUN_ID || ' does not exist');
  END IF;

  -- 2. DQ crítica.
  SELECT COUNT(*) INTO V_BAD
    FROM NEXUS_CTL.VW_DQ_RESULTS
   WHERE RUN_ID = :RUN_ID AND SEVERITY = 'CRITICAL' AND STATUS = 'FAIL';
  IF V_BAD > 0 THEN
    RAISE_APPLICATION_ERROR(-20002, V_BAD || ' critical DQ rule(s) failed');
  END IF;

  -- 3. SCD2: una current por cliente.
  SELECT COUNT(*) INTO V_BAD
    FROM (SELECT CUSTOMER_ID
            FROM NEXUS_DW.DIM_CUSTOMER
           WHERE IS_CURRENT = 'Y'
           GROUP BY CUSTOMER_ID
          HAVING COUNT(*) > 1);
  IF V_BAD > 0 THEN
    RAISE_APPLICATION_ERROR(-20003, V_BAD || ' customer(s) with >1 current SCD2 row');
  END IF;

  -- 4. SCD2: fechas coherentes.
  SELECT COUNT(*) INTO V_BAD
    FROM (SELECT VALID_FROM, VALID_TO FROM NEXUS_DW.DIM_CUSTOMER
          UNION ALL
          SELECT VALID_FROM, VALID_TO FROM NEXUS_DW.DIM_PRODUCT)
   WHERE VALID_FROM > VALID_TO;
  IF V_BAD > 0 THEN
    RAISE_APPLICATION_ERROR(-20004, V_BAD || ' SCD2 row(s) with VALID_FROM > VALID_TO');
  END IF;

  -- 5. Unknown product/store en hechos de la corrida.
  SELECT COUNT(*) INTO V_BAD
    FROM NEXUS_DW.FCT_SALES
   WHERE RUN_ID = :RUN_ID AND (PRODUCT_KEY = -1 OR STORE_KEY = -1);
  IF V_BAD > 0 THEN
    RAISE_APPLICATION_ERROR(-20005, V_BAD || ' fact row(s) with UNKNOWN product/store');
  END IF;

  -- 6. Montos por fuente.
  FOR r IN (
    SELECT s.src, s.stg_net, f.fct_net,
           ABS(NVL(s.stg_net,0) - NVL(f.fct_net,0)) AS diff
      FROM (
        SELECT 'ERP' AS src, SUM(ol.LINE_NET) AS stg_net
          FROM NEXUS_STG.S_ORDER o
          JOIN NEXUS_STG.S_ORDER_LINE ol
            ON ol.ORDER_ID = o.ORDER_ID
           AND ol.BATCH_RUN_ID = o.BATCH_RUN_ID
         WHERE o.BATCH_RUN_ID = :RUN_ID
           AND o.STATUS = 'PAID'
        UNION ALL
        SELECT 'LEGACY_POS', SUM(p.NET_AMOUNT)
          FROM NEXUS_STG.S_POS_SALES p
         WHERE p.BATCH_RUN_ID = :RUN_ID
      ) s
      LEFT JOIN (
        SELECT SOURCE_SYSTEM AS src, SUM(NET_AMOUNT) AS fct_net
          FROM NEXUS_DW.FCT_SALES
         WHERE RUN_ID = :RUN_ID
         GROUP BY SOURCE_SYSTEM
      ) f ON f.src = s.src
  ) LOOP
    IF r.diff > 0.05 THEN
      RAISE_APPLICATION_ERROR(-20006,
        'amount reconciliation failed for ' || r.src ||
        ' (staging=' || r.stg_net || ', fact=' || r.fct_net ||
        ', diff=' || r.diff || ')');
    END IF;
  END LOOP;

  -- 7. Conteos por fuente.
  FOR r IN (
    SELECT s.src, s.stg_rows, NVL(f.fct_rows,0) AS fct_rows
      FROM (
        SELECT 'ERP' AS src, COUNT(*) AS stg_rows
          FROM NEXUS_STG.S_ORDER o
          JOIN NEXUS_STG.S_ORDER_LINE ol
            ON ol.ORDER_ID = o.ORDER_ID
           AND ol.BATCH_RUN_ID = o.BATCH_RUN_ID
         WHERE o.BATCH_RUN_ID = :RUN_ID
           AND o.STATUS = 'PAID'
        UNION ALL
        SELECT 'LEGACY_POS', COUNT(*)
          FROM NEXUS_STG.S_POS_SALES
         WHERE BATCH_RUN_ID = :RUN_ID
      ) s
      LEFT JOIN (
        SELECT SOURCE_SYSTEM AS src, COUNT(*) AS fct_rows
          FROM NEXUS_DW.FCT_SALES
         WHERE RUN_ID = :RUN_ID
         GROUP BY SOURCE_SYSTEM
      ) f ON f.src = s.src
  ) LOOP
    IF r.stg_rows <> r.fct_rows THEN
      RAISE_APPLICATION_ERROR(-20007,
        'row-count reconciliation failed for ' || r.src ||
        ' (staging=' || r.stg_rows || ', fact=' || r.fct_rows || ')');
    END IF;
  END LOOP;

  -- 8. Auditoría de conteos de staging (DQ_RESULT INFO/PASS).
  FOR r IN (
    SELECT 'CUSTOMER' AS entity, COUNT(*) AS cnt FROM NEXUS_STG.S_CUSTOMER WHERE BATCH_RUN_ID = :RUN_ID
    UNION ALL SELECT 'PRODUCT', COUNT(*) FROM NEXUS_STG.S_PRODUCT WHERE BATCH_RUN_ID = :RUN_ID
    UNION ALL SELECT 'STORE', COUNT(*) FROM NEXUS_STG.S_STORE WHERE BATCH_RUN_ID = :RUN_ID
    UNION ALL SELECT 'ORDER', COUNT(*) FROM NEXUS_STG.S_ORDER WHERE BATCH_RUN_ID = :RUN_ID
    UNION ALL SELECT 'ORDER_LINE', COUNT(*) FROM NEXUS_STG.S_ORDER_LINE WHERE BATCH_RUN_ID = :RUN_ID
    UNION ALL SELECT 'POS_SALES', COUNT(*) FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = :RUN_ID
  ) LOOP
    V_DUMMY := NEXUS_CTL.PKG_ETL_AUDIT.LOG_DQ(
      :RUN_ID, 'DS_STG_' || r.entity || '_ROWS', r.entity,
      'INFO', r.cnt, 0, NULL);
  END LOOP;

  -- 9. KPIs de la corrida.
  SELECT COUNT(*), NVL(SUM(NET_AMOUNT),0), NVL(SUM(NET_AMOUNT - COST_AMOUNT),0)
    INTO V_TOTAL, V_NET, V_MARGIN
    FROM NEXUS_DW.FCT_SALES
   WHERE RUN_ID = :RUN_ID;

  NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
    V_STEP, 'SUCCESS', V_TOTAL,
    'RECON OK: fact=' || V_TOTAL || ' net=' || TO_CHAR(V_NET,'FM9999999999990.00'));

EXCEPTION
  WHEN OTHERS THEN
    BEGIN
      IF V_STEP IS NOT NULL THEN
        V_DUMMY := NEXUS_CTL.PKG_ETL_AUDIT.LOG_ERROR(
          :RUN_ID, V_STEP, 'CRITICAL', 'DS_RECONCILE', SUBSTR(SQLERRM,1,1000));
        NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
          V_STEP, 'FAILED', 0, SUBSTR(SQLERRM,1,1000));
      END IF;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    RAISE;
END;
```

**Notas:**

- Los códigos `-20001..-20007` coinciden con `90_verify_run.sql`; no los cambie sin actualizar la evidencia.
- `LOG_DQ` con `SEVERITY='INFO'` inserta `DQ_RESULT` con `STATUS='PASS'`; no afecta la regla de críticos.
- La consulta de montos usa `SUM` de staging; si no hay filas, `stg_net` es NULL y `NVL` lo trata como 0. Es correcto para una corrida sin POS.
- `V_MARGIN` se calcula pero no se usa en el mensaje; puede agregarlo si quiere KPI de margen.

**Aceptación:** paso `VERIFY_RECONCILIATION` SUCCESS; `90_verify_run.sql`/`scripts/verify.sh` imprime `VERIFICATION PASSED` para el mismo `RUN_ID`; `DQ_RESULT` tiene seis filas `DS_STG_*_ROWS`; no hay `-2000x`.

**Evidencia:** `verify.txt`, `steps.txt`, `dq.txt`, captura de Director, log.

---

## 5. JOB_UTL_UPDATE_WATERMARKS

**Propósito:** avanzar los watermarks **solo** después de una reconciliación exitosa, usando los máximos del lote de staging.

**Parámetros:** `RUN_ID` (Integer).

**Stages:** `GEN_ONE_ROW` → `ORA_CALL_WATERMARKS`.

**Bloque PL/SQL:**

```sql
DECLARE
  V_STEP  NUMBER := NULL;
  V_COUNT NUMBER := 0;
  V_TMP   NUMBER := 0;
  V_VALUE VARCHAR2(64);
BEGIN
  V_STEP := NEXUS_CTL.PKG_ETL_AUDIT.START_STEP(
              :RUN_ID, 'UPDATE_WATERMARKS', 19);

  SELECT COUNT(*) INTO V_TMP
    FROM NEXUS_STG.S_CUSTOMER WHERE BATCH_RUN_ID = :RUN_ID;
  IF V_TMP > 0 THEN
    SELECT TO_CHAR(MAX(SRC_UPDATED_AT), 'YYYY-MM-DD HH24:MI:SS')
      INTO V_VALUE
      FROM NEXUS_STG.S_CUSTOMER WHERE BATCH_RUN_ID = :RUN_ID;
    NEXUS_CTL.PKG_ETL_AUDIT.SET_WATERMARK('MYSQL','CRM.CUSTOMERS',V_VALUE,:RUN_ID);
    V_COUNT := V_COUNT + 1;
  END IF;

  SELECT COUNT(*) INTO V_TMP
    FROM NEXUS_STG.S_PRODUCT WHERE BATCH_RUN_ID = :RUN_ID;
  IF V_TMP > 0 THEN
    SELECT TO_CHAR(MAX(SRC_UPDATED_AT), 'YYYY-MM-DD HH24:MI:SS')
      INTO V_VALUE
      FROM NEXUS_STG.S_PRODUCT WHERE BATCH_RUN_ID = :RUN_ID;
    NEXUS_CTL.PKG_ETL_AUDIT.SET_WATERMARK('POSTGRES','ERP.PRODUCTS',V_VALUE,:RUN_ID);
    V_COUNT := V_COUNT + 1;
  END IF;

  SELECT COUNT(*) INTO V_TMP
    FROM NEXUS_STG.S_STORE WHERE BATCH_RUN_ID = :RUN_ID;
  IF V_TMP > 0 THEN
    SELECT TO_CHAR(MAX(SRC_UPDATED_AT), 'YYYY-MM-DD HH24:MI:SS')
      INTO V_VALUE
      FROM NEXUS_STG.S_STORE WHERE BATCH_RUN_ID = :RUN_ID;
    NEXUS_CTL.PKG_ETL_AUDIT.SET_WATERMARK('POSTGRES','ERP.STORES',V_VALUE,:RUN_ID);
    V_COUNT := V_COUNT + 1;
  END IF;

  SELECT COUNT(*) INTO V_TMP
    FROM NEXUS_STG.S_ORDER WHERE BATCH_RUN_ID = :RUN_ID;
  IF V_TMP > 0 THEN
    SELECT TO_CHAR(MAX(SRC_UPDATED_AT), 'YYYY-MM-DD HH24:MI:SS')
      INTO V_VALUE
      FROM NEXUS_STG.S_ORDER WHERE BATCH_RUN_ID = :RUN_ID;
    NEXUS_CTL.PKG_ETL_AUDIT.SET_WATERMARK('POSTGRES','ERP.ORDERS',V_VALUE,:RUN_ID);
    V_COUNT := V_COUNT + 1;
  END IF;

  SELECT COUNT(*) INTO V_TMP
    FROM NEXUS_STG.S_ORDER_LINE WHERE BATCH_RUN_ID = :RUN_ID;
  IF V_TMP > 0 THEN
    SELECT TO_CHAR(MAX(SRC_UPDATED_AT), 'YYYY-MM-DD HH24:MI:SS')
      INTO V_VALUE
      FROM NEXUS_STG.S_ORDER_LINE WHERE BATCH_RUN_ID = :RUN_ID;
    NEXUS_CTL.PKG_ETL_AUDIT.SET_WATERMARK('POSTGRES','ERP.ORDER_LINES',V_VALUE,:RUN_ID);
    V_COUNT := V_COUNT + 1;
  END IF;

  SELECT COUNT(*) INTO V_TMP
    FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = :RUN_ID;
  IF V_TMP > 0 THEN
    SELECT TO_CHAR(MAX(SALE_DATE), 'YYYY-MM-DD')
      INTO V_VALUE
      FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = :RUN_ID;
    NEXUS_CTL.PKG_ETL_AUDIT.SET_WATERMARK('LEGACY_POS','POS.SALES',V_VALUE,:RUN_ID);
    V_COUNT := V_COUNT + 1;
  END IF;

  NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
    V_STEP, 'SUCCESS', V_COUNT,
    V_COUNT || ' watermark(s) advanced');

EXCEPTION
  WHEN OTHERS THEN
    BEGIN
      IF V_STEP IS NOT NULL THEN
        NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
          V_STEP, 'FAILED', 0, SUBSTR(SQLERRM,1,1000));
      END IF;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    RAISE;
END;
```

Notas:

- `SET_WATERMARK` hace `MERGE` y `COMMIT` autónomo; si falla un watermark, los anteriores ya quedaron. Reejecutar es idempotente.
- El watermark POS usa `MAX(SALE_DATE)` con formato `YYYY-MM-DD`, igual que Bash.
- Si un lote no tiene filas, su watermark no avanza; no lo ponga en `NULL`.
- No actualice watermarks desde un job de staging o desde el wrapper antes de la reconciliación; rompe la garantía de “no avanzar si falla”.

**Aceptación:** paso `UPDATE_WATERMARKS` SUCCESS con `V_COUNT` = entidades con filas; `VW_WATERMARKS` muestra `LAST_RUN_ID=RUN_ID` y valores iguales a los máximos de staging.

**Evidencia:** `watermarks.txt` antes/después, `steps.txt`, log.

---

## 6. JOB_UTL_END_RUN

**Propósito:** cerrar `ETL_RUN` como `SUCCESS` con el conteo de hechos de la corrida.

**Parámetros:** `RUN_ID` (Integer).

**Stages:** `GEN_ONE_ROW` → `ORA_CALL_END_RUN`.

**Bloque PL/SQL:**

```sql
DECLARE
  V_ROWS NUMBER := 0;
BEGIN
  SELECT COUNT(*) INTO V_ROWS
    FROM NEXUS_DW.FCT_SALES
   WHERE RUN_ID = :RUN_ID;

  NEXUS_CTL.PKG_ETL_AUDIT.END_RUN(
    :RUN_ID, 'SUCCESS', V_ROWS,
    'DataStage JSQ_NEXUS_DAILY completed');
END;
```

No crea `ETL_STEP`; el cierre es la fila `ETL_RUN`. Si falla, la secuencia falla y `JOB_UTL_FAIL_RUN` intenta marcarla `FAILED`; el `RUN_ID` sigue siendo trazable.

**Aceptación:** `VW_RUNS.STATUS='SUCCESS'`, `ROWS_LOADED` = conteo de `FCT_SALES` de la corrida, `FINISHED_AT` no nulo.

**Evidencia:** `run.txt`, captura de Director, log.

---

## 7. JOB_UTL_FAIL_RUN

**Propósito:** manejador de excepción de la secuencia. Cierra pasos `RUNNING`, registra el error y marca la corrida `FAILED`.

**Parámetros:** `RUN_ID` (Integer), `ERROR_MESSAGE` (String).

**Stages:** `GEN_ONE_ROW` → `ORA_CALL_FAIL_RUN`.

**Bloque PL/SQL:**

```sql
DECLARE
  V_MSG   VARCHAR2(4000) := SUBSTR(NVL(:ERROR_MESSAGE, 'JSQ_NEXUS_DAILY failed'), 1, 4000);
  V_DUMMY NUMBER := 0;
BEGIN
  -- Cierra pasos que quedaron RUNNING (incluye jobs que no alcanzaron END_STEP).
  FOR r IN (SELECT STEP_ID
              FROM NEXUS_CTL.VW_RUN_STEPS
             WHERE RUN_ID = :RUN_ID
               AND STATUS = 'RUNNING') LOOP
    NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
      r.STEP_ID, 'FAILED', 0, 'aborted by DataStage sequence');
  END LOOP;

  V_DUMMY := NEXUS_CTL.PKG_ETL_AUDIT.LOG_ERROR(
    :RUN_ID, NULL, 'CRITICAL', 'DS_SEQUENCE_FAILED', V_MSG);

  NEXUS_CTL.PKG_ETL_AUDIT.END_RUN(
    :RUN_ID, 'FAILED', 0, V_MSG);
END;
```

Notas:

- Si `RUN_ID` no existe, `LOG_ERROR`/`END_RUN` fallan por FK; el error real queda en Director. El wrapper debe validar `RUN_ID` antes de invocar la secuencia.
- `LOG_ERROR` con `p_step_id NULL` es válido; el error queda a nivel corrida.
- No haga `RAISE` después de cerrar: el `Terminator` de la secuencia ya corta con fallo. Si prefiere que el job de fallo también falle, agregue `RAISE;` al final; documente la elección.
- No use este job para “arreglar” una corrida exitosa; solo en el camino de excepción.

**Aceptación:** `VW_RUNS.STATUS='FAILED'`, `ERROR_MESSAGE` con el texto; `ETL_ERROR` tiene `DS_SEQUENCE_FAILED`; no quedan pasos `RUNNING`.

**Evidencia:** `run.txt`, `errors.txt`, captura de Director con la actividad fallida y el manejador.

---

## 8. Evidencia común de los jobs de control

Para cada job:

1. Captura de Designer con `GEN_ONE_ROW` y `ORA_CALL_*`.
2. Captura del bloque PL/SQL y del input link (`RUN_ID`, etc.).
3. `dsjob -jobinfo`, `-logsum`, `-logdetail`.
4. Fila de `VW_RUN_STEPS`/`VW_RUNS` con el `RUN_ID`.
5. Si falla: mensaje de error, código, y la corrección aplicada.

No presente estos jobs como ejecutados si no lo están. Un bloque PL/SQL escrito en una spec no es evidencia de ejecución; la evidencia es el job compilado, el log y la fila en Oracle.
