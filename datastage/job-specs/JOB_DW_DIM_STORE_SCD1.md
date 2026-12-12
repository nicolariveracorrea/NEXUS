# JOB_DW_DIM_STORE_SCD1

**Tipo:** Parallel job (wrapper de paquete) + variante nativa documentada  
**Carpeta sugerida:** `Jobs/20_Warehouse`  
**Origen efectivo:** `NEXUS_STG.S_STORE WHERE BATCH_RUN_ID = RUN_ID`  
**Destino:** `NEXUS_DW.DIM_STORE`  
**Parámetro:** `RUN_ID`  
**Estado:** especificación construible; no ejecutada en este repo.

## 1. Propósito

Mantener la dimensión tienda como **SCD1**: una fila por `STORE_ID`/`STORE_CODE`, con los atributos sobrescritos cuando cambian. No hay historia de versiones; el fact usa el `STORE_KEY` actual. La implementación recomendada llama a `NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_STORE(RUN_ID)`, que hace un `MERGE` por `STORE_ID`.

Este job no estaba en la lista mínima de 7, pero es necesario para que `FCT_SALES` resuelva `STORE_KEY`; `docs/job-mapping.md` lo incluye como `JOB_DW_DIM_STORE_SCD1`.

## 2. Contrato exacto

### 2.1 Entrada `NEXUS_STG.S_STORE`

```sql
SELECT STORE_ID, STORE_CODE, STORE_NAME, CITY, REGION, CHANNEL
  FROM NEXUS_STG.S_STORE
 WHERE BATCH_RUN_ID = p_run_id;
```

### 2.2 Salida `NEXUS_DW.DIM_STORE`

| Columna | Tipo | Regla |
|---|---|---|
| `STORE_KEY` | `NUMBER` identity | clave técnica; no se mapea |
| `STORE_ID` | `NUMBER(10)` | clave de negocio; único |
| `STORE_CODE` | `VARCHAR2(10)` | único |
| `STORE_NAME` | `VARCHAR2(80)` | atributo |
| `CITY` | `VARCHAR2(60)` | atributo |
| `REGION` | `VARCHAR2(60)` | atributo |
| `CHANNEL` | `VARCHAR2(20)` | atributo |
| `LAST_LOADED_AT` | `TIMESTAMP` | default/`SYSTIMESTAMP`; no se mapea |

Semántica del `MERGE` del paquete:

```sql
MERGE INTO NEXUS_DW.DIM_STORE t
USING (SELECT STORE_ID, STORE_CODE, STORE_NAME, CITY, REGION, CHANNEL
         FROM NEXUS_STG.S_STORE
        WHERE BATCH_RUN_ID = p_run_id) s
   ON (t.STORE_ID = s.STORE_ID)
WHEN MATCHED THEN UPDATE
   SET t.STORE_CODE = s.STORE_CODE,
       t.STORE_NAME = s.STORE_NAME,
       t.CITY = s.CITY,
       t.REGION = s.REGION,
       t.CHANNEL = s.CHANNEL,
       t.LAST_LOADED_AT = SYSTIMESTAMP
WHEN NOT MATCHED THEN INSERT
   (STORE_ID, STORE_CODE, STORE_NAME, CITY, REGION, CHANNEL)
VALUES
   (s.STORE_ID, s.STORE_CODE, s.STORE_NAME, s.CITY, s.REGION, s.CHANNEL);
```

El `MERGE` no borra tiendas ausentes. Una baja de tienda no se propaga; es una limitación conocida del modelo (igual que Bash).

## 3. Parámetros del job

| Parámetro | Tipo | Obligatorio | Default | Uso |
|---|---|---|---|---|
| `RUN_ID` | Integer | Sí | `0` | lote de staging y `ETL_STEP.RUN_ID` |

No requiere `RUN_MODE` ni watermarks; el lote ya viene filtrado.

## 4. Implementación recomendada (wrapper del paquete)

### 4.1 Stages

```text
GEN_ONE_ROW → LNK_ONE → ORA_CALL_LOAD_DIM_STORE
```

| # | Stage | Tipo | Nombre | Propósito |
|---|---|---|---|---|
| 1 | Generator | Row Generator | `GEN_ONE_ROW` | Una fila con `RUN_ID` |
| 2 | Target | Oracle Connector, Write mode = PL/SQL | `ORA_CALL_LOAD_DIM_STORE` | Llama al paquete y registra el paso |

### 4.2 Bloque PL/SQL

```sql
DECLARE
  V_STEP NUMBER := NULL;
  V_ROWS NUMBER := 0;
BEGIN
  V_STEP := NEXUS_CTL.PKG_ETL_AUDIT.START_STEP(
              :RUN_ID, 'LOAD_DIM_STORE', 16);

  V_ROWS := NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_STORE(:RUN_ID);

  NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
    V_STEP, 'SUCCESS', V_ROWS, 'DataStage SCD1 DIM_STORE');

EXCEPTION
  WHEN OTHERS THEN
    BEGIN
      IF V_STEP IS NOT NULL THEN
        NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
          V_STEP, 'FAILED', 0, SUBSTR(SQLERRM,1,1000));
      END IF;
    EXCEPTION
      WHEN OTHERS THEN
        NULL;
    END;
    RAISE;
END;
```

`V_ROWS` es `SQL%ROWCOUNT` del `MERGE` (filas insertadas + actualizadas), no el número de tiendas leídas. Documente esa semántica en la evidencia.

## 5. Variante nativa (Transformer + Oracle Connector)

### 5.1 Stages

```text
ORA_SRC_STG_STORE → TRF_STORE → ORA_TGT_DIM_STORE
```

| Stage | Tipo | Nombre |
|---|---|---|
| Source | Oracle Connector | `ORA_SRC_STG_STORE` |
| Transform | Parallel Transformer | `TRF_STORE` |
| Target | Oracle Connector | `ORA_TGT_DIM_STORE` |

### 5.2 Source SQL

```sql
SELECT STORE_ID, STORE_CODE, STORE_NAME, CITY, REGION, CHANNEL
  FROM NEXUS_STG.S_STORE
 WHERE BATCH_RUN_ID = #RUN_ID#;
```

### 5.3 Target

- Write mode: **Update then insert** (o **Insert then update**, según la versión del connector).
- Key columns: `STORE_ID`.
- Update columns: `STORE_CODE`, `STORE_NAME`, `CITY`, `REGION`, `CHANNEL`; `LAST_LOADED_AT` se puede actualizar con `SYSTIMESTAMP` si el connector lo permite, o dejar el default en insert.
- `Fail on row errors`: **Yes**.
- No mapee `STORE_KEY` (identity).

Problema potencial: `STORE_CODE` es único. Si un `STORE_ID` cambia de código y ese código ya existe en otra tienda, el update viola `UK_DIM_STORE_CODE`. El paquete `MERGE` tiene el mismo riesgo; la fuente y DQ deben evitarlo. El job debe fallar, no ignorar la fila.

Trade-off: el connector “update then insert” puede no ser atómico respecto de la unique si hay concurrencia; el paquete `MERGE` es una sola sentencia y es más predecible. Por eso se recomienda el paquete.

## 6. Modos full e incremental

- **Full:** el lote contiene todas las tiendas; el `MERGE` actualiza/inserta.
- **Incremental:** solo tiendas con `updated_at >= WM_STORE`; las ausentes no se tocan.
- No hay SCD2 ni versiones; el fact siempre usa la fila actual. Un cambio de ciudad/región sobrescribe la anterior y se pierde la historia; es el comportamiento SCD1 esperado.

## 7. Claves, idempotencia y transacción

- Clave de negocio: `STORE_ID`; `STORE_CODE` único.
- Clave técnica: `STORE_KEY` identity.
- `MERGE` idempotente: reejecutar el mismo lote actualiza las mismas filas y no duplica.
- `COMMIT` dentro del paquete.
- No ejecute dos instancias del job para el mismo `RUN_ID` en paralelo; el `MERGE` no tiene lock de aplicación y la unique puede fallar.

## 8. Errores y rechazos

| Situación | Comportamiento |
|---|---|
| `RUN_ID` sin filas | 0 filas; paso SUCCESS con 0 |
| `STORE_CODE` duplicado en el lote | `MERGE` puede fallar por unique; DQ no tiene regla específica de duplicado de tienda. Validar en staging/fuente |
| `STORE_CODE` cambia a uno existente | Job falla por `UK_DIM_STORE_CODE`; corregir la fuente |
| `STORE_ID` nulo | Target `NOT NULL`/PK falla; job falla |
| Falla de `END_STEP` tras commit | Job falla, datos consistentes; reejecutar |

No hay reject link; la dimensión no rechaza filas.

## 9. Criterios de aceptación

```sql
-- 1. Una fila por tienda.
SELECT STORE_ID, COUNT(*) AS N
  FROM NEXUS_DW.DIM_STORE
 GROUP BY STORE_ID
HAVING COUNT(*) > 1;

-- 2. Códigos únicos.
SELECT STORE_CODE, COUNT(*) AS N
  FROM NEXUS_DW.DIM_STORE
 GROUP BY STORE_CODE
HAVING COUNT(*) > 1;

-- 3. Tiendas del lote contra la dimensión.
SELECT S.STORE_ID, S.STORE_CODE, D.STORE_KEY, D.STORE_NAME,
       D.CITY, D.REGION, D.CHANNEL, D.LAST_LOADED_AT
  FROM NEXUS_STG.S_STORE S
  LEFT JOIN NEXUS_DW.DIM_STORE D ON D.STORE_ID = S.STORE_ID
 WHERE S.BATCH_RUN_ID = &run_id
 ORDER BY S.STORE_ID;

-- 4. Paso auditado.
SELECT STEP_NAME, STATUS, ROWS_PROCESSED, MESSAGE
  FROM NEXUS_CTL.VW_RUN_STEPS
 WHERE RUN_ID = &run_id AND STEP_NAME = 'LOAD_DIM_STORE';
```

Criterios:

- Duplicados de `STORE_ID`/`STORE_CODE` = 0.
- Toda tienda del lote tiene `STORE_KEY` no nulo.
- Atributos de la dimensión coinciden con el último staging del lote.
- `ROWS_PROCESSED` = filas afectadas por el `MERGE` (insert+update), no filas leídas.
- Reejecutar el mismo `RUN_ID` no duplica.

## 10. Evidencia a capturar

1. Captura del wrapper y del bloque PL/SQL.
2. `dsjob -jobinfo`/`-logsum`/`-logdetail`.
3. Consultas de la sección 9.
4. Captura de una tienda nueva/actualizada (si el incremental de demo la incluye).
5. Si se usó la variante nativa, canvas y configuración de key/update columns.
6. Export compilado y hash.

## 11. Notas de construcción

- El paquete es definer-rights; el usuario DataStage solo necesita `EXECUTE`.
- No mapee `STORE_KEY` ni `LAST_LOADED_AT` en el insert; son identity/default.
- Ejecute antes de `JOB_DW_FACT_SALES`; si no, el fact usará `STORE_KEY=-1` y la reconciliación fallará.
- `DIM_STORE` es SCD1: no espere historia. Si el negocio pide historia de tienda, cambie el modelo y el paquete; no lo improvise en DataStage.
