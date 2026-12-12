# JOB_DW_DIM_CUSTOMER_SCD2

**Tipo:** Parallel job (wrapper de paquete) + variante nativa documentada  
**Carpeta sugerida:** `Jobs/20_Warehouse`  
**Origen efectivo:** `NEXUS_STG.S_CUSTOMER WHERE BATCH_RUN_ID = RUN_ID`  
**Destino:** `NEXUS_DW.DIM_CUSTOMER`  
**Parámetro:** `RUN_ID`  
**Estado:** especificación construible; no ejecutada en este repo.

## 1. Propósito

Actualizar la dimensión cliente con historia SCD2:

- Insertar la primera versión si el cliente no existe.
- Expirar la versión current y crear una nueva si cambió el hash de atributos.
- No crear versión si el hash no cambió (aunque `updated_at` haya cambiado).
- Mantener una sola versión `IS_CURRENT='Y'` por `CUSTOMER_ID`.
- Respetar `VALID_FROM <= VALID_TO`, `VERSION_NO` secuencial y `VALID_FROM`/`VALID_TO` coherentes.

La implementación recomendada **reutiliza** `NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_CUSTOMER(RUN_ID)`, que ya implementa exactamente estas reglas y es la misma que usa la ruta Bash. DataStage no tiene un stage SCD2 universal; intentar reconstruirlo con stages genéricos es posible pero más frágil (ver sección 5).

## 2. Contrato exacto

### 2.1 Entrada `NEXUS_STG.S_CUSTOMER`

El paquete lee las filas del lote:

```sql
SELECT *
  FROM NEXUS_STG.S_CUSTOMER
 WHERE BATCH_RUN_ID = p_run_id
 ORDER BY CUSTOMER_ID;
```

Columnas usadas: `BATCH_RUN_ID`, `CUSTOMER_ID`, `DOC_TYPE`, `DOC_NUMBER`, `FIRST_NAME`, `LAST_NAME`, `EMAIL`, `PHONE`, `CITY`, `REGION`, `SEGMENT`, `SRC_CREATED_AT`, `SRC_UPDATED_AT`.

### 2.2 Salida `NEXUS_DW.DIM_CUSTOMER`

| Columna | Tipo | Regla |
|---|---|---|
| `CUSTOMER_KEY` | `NUMBER` identity | clave técnica; no se mapea |
| `CUSTOMER_ID` | `NUMBER(12)` | clave de negocio |
| `DOC_TYPE` | `VARCHAR2(10)` | atributo |
| `DOC_NUMBER` | `VARCHAR2(20)` | atributo |
| `FULL_NAME` | `VARCHAR2(140)` | `TRIM(FIRST_NAME || ' ' || LAST_NAME)` |
| `EMAIL` | `VARCHAR2(120)` | atributo; puede ser NULL |
| `PHONE` | `VARCHAR2(30)` | atributo; puede ser NULL |
| `CITY` | `VARCHAR2(60)` | atributo |
| `REGION` | `VARCHAR2(60)` | atributo |
| `SEGMENT` | `VARCHAR2(20)` | `NVL(SEGMENT,'RETAIL')` |
| `VALID_FROM` | `TIMESTAMP` | `SRC_CREATED_AT` en la primera versión; `SRC_UPDATED_AT` en las nuevas |
| `VALID_TO` | `TIMESTAMP` | `9999-12-31 23:59:59` en current; al expirar, `GREATEST(SRC_UPDATED_AT - 1s, VALID_FROM)` |
| `IS_CURRENT` | `CHAR(1)` | `Y`/`N`; una sola `Y` por `CUSTOMER_ID` (índice único funcional) |
| `VERSION_NO` | `NUMBER(4)` | 1, 2, 3... por `CUSTOMER_ID` |
| `ROW_HASH` | `VARCHAR2(64)` | SHA-256 de los atributos normalizados |
| `LAST_LOADED_AT` | `TIMESTAMP` | default/`SYSTIMESTAMP`; no se mapea desde DataStage |

Hash exacto del paquete (no lo cambie en la variante nativa):

```sql
STANDARD_HASH(
  NVL(UPPER(TRIM(FIRST_NAME)), '~') || '|' ||
  NVL(UPPER(TRIM(LAST_NAME)),  '~') || '|' ||
  NVL(UPPER(TRIM(EMAIL)),      '~') || '|' ||
  NVL(TRIM(PHONE),             '~') || '|' ||
  NVL(UPPER(TRIM(CITY)),       '~') || '|' ||
  NVL(UPPER(TRIM(REGION)),     '~') || '|' ||
  NVL(UPPER(TRIM(SEGMENT)),    '~'), 'SHA256')
```

`STANDARD_HASH` devuelve `RAW`; al asignarlo a `VARCHAR2(64)` Oracle lo representa como 64 caracteres hex. Si lo recalcula en DataStage, debe producir exactamente el mismo string, incluidos los `~` y el orden de campos.

## 3. Parámetros del job

| Parámetro | Tipo | Obligatorio | Default | Uso |
|---|---|---|---|---|
| `RUN_ID` | Integer | Sí | `0` | lote de staging y `ETL_STEP.RUN_ID` |

No requiere `RUN_MODE`: el paquete procesa solo las filas del lote; en full el lote contiene todos los clientes, en incremental solo los cambiados. No pase watermarks a este job.

## 4. Implementación recomendada (wrapper del paquete)

### 4.1 Secuencia de stages

```text
GEN_ONE_ROW → LNK_ONE → ORA_CALL_LOAD_DIM_CUSTOMER
```

| # | Stage | Tipo | Nombre | Propósito |
|---|---|---|---|---|
| 1 | Generator | Row Generator | `GEN_ONE_ROW` | Emite exactamente 1 fila con `RUN_ID` |
| 2 | Target | Oracle Connector, Write mode = PL/SQL | `ORA_CALL_LOAD_DIM_CUSTOMER` | Llama al paquete y registra el paso |

No hay stage de lectura de staging ni de escritura directa a `DIM_CUSTOMER`: el paquete definer-rights lo hace. Esto es intencional.

### 4.2 Row Generator

- Una sola fila.
- Columna de salida `RUN_ID`, tipo `integer`, valor `RUN_ID` (parámetro del job).
- No genere columnas adicionales.

### 4.3 Oracle Connector en modo PL/SQL

- Connection: `CONN_ORACLE_NEXUS`.
- Usage: **Target**.
- Write mode: **PL/SQL**.
- Input link: `LNK_ONE` con la columna `RUN_ID`.
- Bloque:

```sql
DECLARE
  V_STEP NUMBER := NULL;
  V_ROWS NUMBER := 0;
BEGIN
  V_STEP := NEXUS_CTL.PKG_ETL_AUDIT.START_STEP(
              :RUN_ID, 'LOAD_DIM_CUSTOMER', 14);

  V_ROWS := NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_CUSTOMER(:RUN_ID);

  NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
    V_STEP, 'SUCCESS', V_ROWS, 'DataStage SCD2 DIM_CUSTOMER');

EXCEPTION
  WHEN OTHERS THEN
    BEGIN
      IF V_STEP IS NOT NULL THEN
        NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
          V_STEP, 'FAILED', 0, SUBSTR(SQLERRM,1,1000));
      END IF;
    EXCEPTION
      WHEN OTHERS THEN
        NULL; -- no enmascarar la excepción original
    END;
    RAISE;
END;
```

Notas:

- `:RUN_ID` debe coincidir con el nombre de la columna del input link. Si su versión del connector usa `?` posicional, mapee el parámetro por posición y documente el cambio.
- `PKG_DWH_LOAD.LOAD_DIM_CUSTOMER` hace `COMMIT` internamente. No envuelva el bloque en una transacción externa que espere rollback: el paquete ya commiteó. Si `END_STEP` falla después del commit, el job falla pero los datos quedan; reejecutar es idempotente.
- `START_STEP`/`END_STEP` son transacciones autónomas; dejan el paso visible aunque el job falle.
- No use `LOG_ERROR` con severidad `INFO` para el conteo; el `ETL_STEP.ROWS_PROCESSED` ya lo registra.

### 4.4 Propiedades de transacción

- `Record count`: `1` (solo hay una fila) o `0`; el paquete maneja su propia transacción.
- `Fail on row errors`: **Yes**.
- No use `Before SQL`/`After SQL` para lógica SCD2: el paquete es la fuente de verdad.

## 5. Variante nativa (Transformer + Oracle Connector)

Úsela solo si la organización exige que la lógica SCD2 esté en el canvas de DataStage. No es la opción recomendada.

### 5.1 Stages

```text
ORA_SRC_STG_CUSTOMER → LNK_STG
        ↓
LKP_DIM_CUSTOMER_CURRENT (reference link)
        ↓
TRF_SCD2_CUSTOMER → LNK_EXPIRE → ORA_TGT_EXPIRE_CUSTOMER
                 → LNK_INSERT → ORA_TGT_INSERT_CUSTOMER
```

| Stage | Tipo | Nombre | Propósito |
|---|---|---|---|
| Source | Oracle Connector | `ORA_SRC_STG_CUSTOMER` | Lee staging del lote y calcula `ROW_HASH` |
| Lookup | Oracle Connector reference + Lookup stage | `LKP_DIM_CUSTOMER_CURRENT` | Lee la versión current por `CUSTOMER_ID` |
| Transform | Parallel Transformer | `TRF_SCD2_CUSTOMER` | Decide `NOOP`/`INSERT`/`EXPIRE_INSERT` y calcula versión |
| Target | Oracle Connector (PL/SQL o Update) | `ORA_TGT_EXPIRE_CUSTOMER` | Expira la versión anterior |
| Target | Oracle Connector (Insert) | `ORA_TGT_INSERT_CUSTOMER` | Inserta la nueva versión |

### 5.2 Source SQL

```sql
SELECT
  BATCH_RUN_ID,
  CUSTOMER_ID,
  DOC_TYPE,
  DOC_NUMBER,
  TRIM(FIRST_NAME || ' ' || LAST_NAME) AS FULL_NAME,
  EMAIL,
  PHONE,
  CITY,
  REGION,
  NVL(SEGMENT, 'RETAIL') AS SEGMENT,
  SRC_CREATED_AT,
  SRC_UPDATED_AT,
  STANDARD_HASH(
    NVL(UPPER(TRIM(FIRST_NAME)), '~') || '|' ||
    NVL(UPPER(TRIM(LAST_NAME)),  '~') || '|' ||
    NVL(UPPER(TRIM(EMAIL)),      '~') || '|' ||
    NVL(TRIM(PHONE),             '~') || '|' ||
    NVL(UPPER(TRIM(CITY)),       '~') || '|' ||
    NVL(UPPER(TRIM(REGION)),     '~') || '|' ||
    NVL(UPPER(TRIM(SEGMENT)),    '~'), 'SHA256') AS ROW_HASH
FROM NEXUS_STG.S_CUSTOMER
WHERE BATCH_RUN_ID = #RUN_ID#
ORDER BY CUSTOMER_ID;
```

### 5.3 Lookup

```sql
SELECT CUSTOMER_KEY, CUSTOMER_ID, VERSION_NO, ROW_HASH,
       VALID_FROM, VALID_TO
  FROM NEXUS_DW.DIM_CUSTOMER
 WHERE IS_CURRENT = 'Y';
```

Lookup key: `CUSTOMER_ID`. Si no hay match, las columnas del lookup quedan NULL.

### 5.4 Transformer

Variables de stage sugeridas:

| Variable | Expresión |
|---|---|
| `V_EXISTS` | `NOT IsNull(LKP_CUSTOMER_KEY)` |
| `V_CHANGED` | `V_EXISTS And LKP_ROW_HASH <> ROW_HASH` |
| `V_ACTION` | `If V_EXISTS Then (If V_CHANGED Then 'EXPIRE_INSERT' Else 'NOOP') Else 'INSERT'` |
| `V_VERSION` | `If V_EXISTS Then LKP_VERSION_NO + 1 Else 1` |
| `V_VALID_FROM` | `If V_EXISTS Then SRC_UPDATED_AT Else SRC_CREATED_AT` |

Salidas:

- `LNK_EXPIRE`: solo filas `V_ACTION='EXPIRE_INSERT'`, con `CUSTOMER_KEY = LKP_CUSTOMER_KEY`, `SRC_UPDATED_AT`, `VALID_FROM = LKP_VALID_FROM`.
- `LNK_INSERT`: filas `V_ACTION IN ('INSERT','EXPIRE_INSERT')`, con atributos, `ROW_HASH`, `VALID_FROM=V_VALID_FROM`, `VERSION_NO=V_VERSION`, `IS_CURRENT='Y'`; **no** mapee `CUSTOMER_KEY` ni `VALID_TO` (deje que Oracle aplique identity/default).
- `LNK_NOOP`: filas `NOOP` a un `Peek`/archivo de control, o simplemente no las enrute.

### 5.5 Expire target

Para evitar calcular `GREATEST` en el Transformer, use Write mode **PL/SQL**:

```sql
BEGIN
  UPDATE NEXUS_DW.DIM_CUSTOMER
     SET IS_CURRENT = 'N',
         VALID_TO   = GREATEST(:SRC_UPDATED_AT - INTERVAL '1' SECOND,
                               VALID_FROM)
   WHERE CUSTOMER_KEY = :CUSTOMER_KEY;
END;
```

Esto respeta `VALID_FROM <= VALID_TO` y la semántica exacta del paquete. Un `Update` generado por el connector con un valor `VALID_TO` calculado en el Transformer también es posible, pero debe replicar el `GREATEST` y la resta de un segundo; es más fácil equivocarse.

### 5.6 El problema de orden y la solución

`ORA_TGT_EXPIRE_CUSTOMER` y `ORA_TGT_INSERT_CUSTOMER` son dos targets del mismo job. El parallel engine no garantiza que el expire termine antes del insert. Si el insert de la nueva versión `Y` ocurre primero, el índice único `UX_DIM_CUSTOMER_ONE_CURRENT` falla (dos current para el mismo `CUSTOMER_ID`). Opciones reales:

1. **Dos jobs secuenciales** `JOB_DW_DIM_CUSTOMER_EXPIRE` y `JOB_DW_DIM_CUSTOMER_INSERT`, invocados en ese orden por una secuencia. Es correcto, pero duplica jobs y no es el `JOB_DW_DIM_CUSTOMER_SCD2` único que pide el diseño.
2. **Un solo bloque PL/SQL por fila** que haga `UPDATE` y `INSERT` en la misma transacción. Es correcto, pero vuelve a poner la lógica en PL/SQL y pierde el beneficio de “todo en stages”.
3. **Tabla temporal + MERGE set-based**. Es la mejor variante nativa para volumen, pero requiere DDL adicional y una lógica que, en la práctica, replica el paquete.

Por eso la recomendación es la sección 4. La variante nativa se incluye para demostrar el diseño y explicar el trade-off, no para prometer que un job de dos targets paralelos sea seguro sin secuenciación.

## 6. Modos full e incremental

- El paquete procesa exactamente las filas de `S_CUSTOMER` con `BATCH_RUN_ID=RUN_ID`.
- **Full:** el lote contiene todos los clientes; los que no cambiaron no generan versión; los nuevos se insertan; los cambiados se expiran/insertan.
- **Incremental:** el lote contiene solo los clientes con `updated_at >= WM_CRM`. Un cliente que no vino en el lote no se toca (no se expira por ausencia).
- **Sin deletes:** una baja en CRM no se propaga; el modelo no tiene columna de borrado. Es una limitación conocida, igual que en Bash.

## 7. Claves, idempotencia y transacción

- Clave de negocio: `CUSTOMER_ID`.
- Clave técnica: `CUSTOMER_KEY` identity.
- Único: `(CUSTOMER_ID, VERSION_NO)`; índice único funcional para una sola `IS_CURRENT='Y'` por cliente.
- Hash: `ROW_HASH` de atributos; un cambio de timestamp sin cambio de atributos no crea versión.
- `COMMIT` dentro del paquete. Reejecutar el mismo `RUN_ID`:
  - Si la versión current ya tiene el mismo hash, no hace nada.
  - Si la corrida anterior falló después de expirar pero antes de insertar, la siguiente ejecución ve la versión `N` (no current) y no encuentra current; insertará una versión nueva con `VERSION_NO` calculado desde la expirada? El paquete busca `IS_CURRENT='Y'`; si no hay, inserta versión 1, lo que puede chocar con `(CUSTOMER_ID, VERSION_NO)` si ya existe la versión 1 expirada. Este es un riesgo real de una falla a mitad de transacción; el paquete hace `UPDATE` + `INSERT` + `COMMIT` en el mismo bloque, por lo que un fallo entre ambas sentencias no debería persistir (rollback), pero un fallo después del `COMMIT` deja el estado consistente. No interrumpa el paquete a mitad de una fila.
- No ejecute dos instancias del job para el mismo `RUN_ID` en paralelo: el paquete no toma locks de aplicación y el índice único puede fallar.

## 8. Errores y rechazos

| Situación | Comportamiento |
|---|---|
| `RUN_ID` sin filas en staging | Paquete devuelve 0; `ETL_STEP` SUCCESS con 0 filas. No es un error |
| `RUN_ID` inexistente en `ETL_RUN` | `START_STEP` falla por FK; el job falla. El wrapper debe crear la corrida antes |
| Hash distinto | Expira + inserta nueva versión |
| Violación de `UX_DIM_CUSTOMER_ONE_CURRENT` | Job falla; revisar concurrencia o lógica nativa |
| `VALID_FROM > VALID_TO` | Job falla por check; revisar `SRC_UPDATED_AT` y `VALID_FROM` |
| `VERSION_NO` duplicado | Job falla por unique; revisar estado de la dimensión |
| Falla de `END_STEP` después del commit | Job falla, datos consistentes; reejecutar y verificar |

No hay reject link: la dimensión no “rechaza” filas; si una fila no cumple, el paquete falla y la corrida se detiene.

## 9. Criterios de aceptación

```sql
-- 1. Una sola versión current por cliente (debe ser 0 filas).
SELECT CUSTOMER_ID, COUNT(*) AS N
  FROM NEXUS_DW.DIM_CUSTOMER
 WHERE IS_CURRENT = 'Y'
 GROUP BY CUSTOMER_ID
HAVING COUNT(*) > 1;

-- 2. Fechas coherentes (debe ser 0).
SELECT COUNT(*) AS BAD_DATES
  FROM NEXUS_DW.DIM_CUSTOMER
 WHERE VALID_FROM > VALID_TO;

-- 3. Versiones del lote y hash.
SELECT CUSTOMER_ID, VERSION_NO, IS_CURRENT, VALID_FROM, VALID_TO, ROW_HASH
  FROM NEXUS_DW.DIM_CUSTOMER
 WHERE CUSTOMER_ID IN (SELECT CUSTOMER_ID FROM NEXUS_STG.S_CUSTOMER
                        WHERE BATCH_RUN_ID = &run_id)
 ORDER BY CUSTOMER_ID, VERSION_NO;

-- 4. El paso auditado existe y tiene el conteo.
SELECT STEP_NAME, STATUS, ROWS_PROCESSED, MESSAGE
  FROM NEXUS_CTL.VW_RUN_STEPS
 WHERE RUN_ID = &run_id AND STEP_NAME = 'LOAD_DIM_CUSTOMER';

-- 5. Recalcular el hash de la versión current y comparar (debe ser 0 diferencias).
SELECT COUNT(*) AS HASH_MISMATCH
  FROM NEXUS_DW.DIM_CUSTOMER D
  JOIN NEXUS_STG.S_CUSTOMER S
    ON S.CUSTOMER_ID = D.CUSTOMER_ID
   AND S.BATCH_RUN_ID = &run_id
 WHERE D.IS_CURRENT = 'Y'
   AND D.ROW_HASH <> STANDARD_HASH(
     NVL(UPPER(TRIM(S.FIRST_NAME)), '~') || '|' ||
     NVL(UPPER(TRIM(S.LAST_NAME)),  '~') || '|' ||
     NVL(UPPER(TRIM(S.EMAIL)),      '~') || '|' ||
     NVL(TRIM(S.PHONE),             '~') || '|' ||
     NVL(UPPER(TRIM(S.CITY)),       '~') || '|' ||
     NVL(UPPER(TRIM(S.REGION)),     '~') || '|' ||
     NVL(UPPER(TRIM(S.SEGMENT)),    '~'), 'SHA256');
```

Criterios:

- Current duplicadas = 0; `BAD_DATES` = 0; `HASH_MISMATCH` = 0.
- Para un cliente modificado en el incremental: la versión anterior queda `IS_CURRENT='N'` con `VALID_TO` cerrado; la nueva `Y` con `VERSION_NO` incrementado y `VALID_FROM=SRC_UPDATED_AT`.
- `ROWS_PROCESSED` del paso = número de versiones insertadas (no filas leídas). El paquete devuelve ese número.
- Reejecutar el mismo `RUN_ID` no crea versiones nuevas si el hash no cambió.

## 10. Evidencia a capturar

1. Captura de Designer del wrapper (`GEN_ONE_ROW`, `ORA_CALL_LOAD_DIM_CUSTOMER`) y del bloque PL/SQL.
2. Captura de Director con el job `RUN OK` y el `RUN_ID` visible.
3. `dsjob -logsum`/`-logdetail` con el mensaje de `END_STEP`.
4. Consultas de la sección 9 para un cliente modificado (antes/después del incremental).
5. Captura de la versión anterior `N` y la nueva `Y` con `VALID_FROM`/`VALID_TO`/`VERSION_NO`.
6. Si se usó la variante nativa, captura del canvas con lookup y dos targets, y explicación de cómo se secuenció el expire/insert.
7. Export XML/ISX del job compilado y hash del archivo.

## 11. Notas de construcción

- El paquete es `NEXUS_DW.PKG_DWH_LOAD`; el usuario DataStage necesita `EXECUTE`, no `INSERT` directo sobre `DIM_CUSTOMER`.
- Si su política exige que el job no llame paquetes, use la variante nativa con dos jobs secuenciales; no use dos targets paralelos sin resolver la carrera.
- No cambie el hash ni el orden de campos: la comparación con la ruta Bash/ODI se rompe.
- No mapee `LAST_LOADED_AT` ni `CUSTOMER_KEY`; son identity/default.
- Si el job se ejecuta después de `JOB_UTL_DQ_CHECKS` y antes de `JOB_DW_FACT_SALES`, el fact verá las versiones nuevas. Respete ese orden.
