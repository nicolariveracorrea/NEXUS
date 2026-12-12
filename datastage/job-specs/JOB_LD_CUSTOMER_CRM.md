# JOB_LD_CUSTOMER_CRM

**Tipo:** Parallel job (DataStage parallel engine)  
**Carpeta sugerida:** `Jobs/10_Staging`  
**Origen:** MySQL 8.4 `crm.customers`  
**Destino:** Oracle 23ai `NEXUS_STG.S_CUSTOMER`  
**Parámetro de lote:** `RUN_ID` → columna `BATCH_RUN_ID`  
**Estado:** especificación construible; no ejecutada en este repo (sin servidor/licencia DataStage).

## 1. Propósito

Extraer clientes del CRM y cargarlos en staging con el `BATCH_RUN_ID` de la corrida. En modo `INCREMENTAL` solo extrae filas con `updated_at >= WM_CRM`; en `FULL` extrae todo. El job es idempotente por lote: antes de insertar borra las filas del mismo `RUN_ID`.

No aplica reglas de negocio DQ en el job: `NEXUS_STG.PKG_DQ.RUN_ALL` las evalúa después. El job solo garantiza tipos, nulos permitidos y el contrato de columnas.

## 2. Contrato exacto

### 2.1 Origen `crm.customers` (MySQL)

| Columna | Tipo MySQL | Nulo | Mapeo |
|---|---|---|---|
| `customer_id` | `BIGINT` PK | No | `CUSTOMER_ID` |
| `doc_type` | `VARCHAR(10)` | No | `DOC_TYPE` |
| `doc_number` | `VARCHAR(20)` UK | No | `DOC_NUMBER` |
| `first_name` | `VARCHAR(60)` | No | `FIRST_NAME` |
| `last_name` | `VARCHAR(60)` | No | `LAST_NAME` |
| `email` | `VARCHAR(120)` | Sí | `EMAIL` |
| `phone` | `VARCHAR(30)` | Sí | `PHONE` |
| `city` | `VARCHAR(60)` | No | `CITY` |
| `region` | `VARCHAR(60)` | No | `REGION` |
| `segment` | `VARCHAR(20)` default `RETAIL` | No | `SEGMENT` |
| `created_at` | `DATETIME` | No | `SRC_CREATED_AT` |
| `updated_at` | `DATETIME` | No | `SRC_UPDATED_AT` |

### 2.2 Destino `NEXUS_STG.S_CUSTOMER` (Oracle)

| Columna | Tipo Oracle | Nulo | Origen / derivación |
|---|---|---|---|
| `BATCH_RUN_ID` | `NUMBER` | No | parámetro `RUN_ID` |
| `CUSTOMER_ID` | `NUMBER(12)` | No | `customer_id` |
| `DOC_TYPE` | `VARCHAR2(10 CHAR)` | No | `doc_type` |
| `DOC_NUMBER` | `VARCHAR2(20 CHAR)` | No | `doc_number` |
| `FIRST_NAME` | `VARCHAR2(60 CHAR)` | No | `first_name` |
| `LAST_NAME` | `VARCHAR2(60 CHAR)` | No | `last_name` |
| `EMAIL` | `VARCHAR2(120 CHAR)` | Sí | `email` (NULL se preserva) |
| `PHONE` | `VARCHAR2(30 CHAR)` | Sí | `phone` (NULL se preserva) |
| `CITY` | `VARCHAR2(60 CHAR)` | No | `city` |
| `REGION` | `VARCHAR2(60 CHAR)` | No | `region` |
| `SEGMENT` | `VARCHAR2(20 CHAR)` | Sí | `segment`; si MySQL devuelve `''`, Oracle lo almacena como `NULL` |
| `SRC_CREATED_AT` | `TIMESTAMP` | No | `created_at` |
| `SRC_UPDATED_AT` | `TIMESTAMP` | No | `updated_at` |
| `LOADED_AT` | `TIMESTAMP` default `SYSTIMESTAMP` | No | **no se mapea**; lo pone Oracle |

`S_CUSTOMER` no tiene clave primaria; la clave de negocio es `CUSTOMER_ID` y la unicidad la garantiza la fuente. El `RUN_ID` forma parte de la clave de lote.

## 3. Parámetros del job

| Parámetro | Tipo | Obligatorio | Default | Uso |
|---|---|---|---|---|
| `RUN_ID` | Integer | Sí | `0` | `BATCH_RUN_ID` y filtro de borrado |
| `RUN_MODE` | String | Sí | `INCREMENTAL` | `FULL` o `INCREMENTAL` |
| `WM_CRM` | String | No | `1970-01-01 00:00:00` | timestamp de corte incremental |

Validaciones: `RUN_ID > 0`; `RUN_MODE` en mayúsculas; `WM_CRM` con formato `YYYY-MM-DD HH24:MI:SS`. Si `RUN_MODE=FULL`, `WM_CRM` se ignora lógicamente.

## 4. Secuencia de stages

| # | Stage | Tipo | Nombre sugerido | Propósito |
|---|---|---|---|---|
| 1 | Source | ODBC Connector (o conector MySQL nativo si está licenciado) | `ODB_SRC_CRM_CUSTOMERS` | Ejecuta el SELECT de la sección 5 |
| 2 | Transform | Parallel Transformer | `TRF_CUSTOMER` | Inyecta `BATCH_RUN_ID`, valida obligatorios y mapea tipos |
| 3 | Target | Oracle Connector | `ORA_TGT_STG_CUSTOMER` | Inserta en `NEXUS_STG.S_CUSTOMER` |

Enlaces: `ODB_SRC_CRM_CUSTOMERS` → `LNK_CUSTOMER` → `TRF_CUSTOMER` → `LNK_CUSTOMER_OUT` → `ORA_TGT_STG_CUSTOMER`.

Opcional para diagnóstico: `PEEK_CUSTOMER` después del Transformer, sin afectar el flujo. No lo deje habilitado en producción si el volumen es alto.

### 4.1 Propiedades del source

- Connection: `CONN_MYSQL_CRM`.
- Usage: **Source**.
- Read method: **User-defined query** / `Select statement` (según versión del conector).
- `Generate SQL at runtime`: **No**; pegue el SELECT de la sección 5.
- Fetch size/array size: el default es aceptable para 2.500 filas; para volúmenes mayores, ajuste `Array size`/`Fetch buffer`.
- Partitioning: `Auto` o `Entire` para la extracción; el job pequeño no necesita partición.

### 4.2 Propiedades del Transformer

Columnas de salida (mismo orden que el target):

| Columna | Derivación DataStage |
|---|---|
| `BATCH_RUN_ID` | `RUN_ID` (parámetro del job) |
| `CUSTOMER_ID` | `CUSTOMER_ID` |
| `DOC_TYPE` | `DOC_TYPE` |
| `DOC_NUMBER` | `DOC_NUMBER` |
| `FIRST_NAME` | `FIRST_NAME` |
| `LAST_NAME` | `LAST_NAME` |
| `EMAIL` | `EMAIL` |
| `PHONE` | `PHONE` |
| `CITY` | `CITY` |
| `REGION` | `REGION` |
| `SEGMENT` | `SEGMENT` |
| `SRC_CREATED_AT` | `SRC_CREATED_AT` |
| `SRC_UPDATED_AT` | `SRC_UPDATED_AT` |

No aplique `Trim`, `Upper` ni `NullToEmpty` a los atributos: el paquete SCD2 normaliza para el hash, pero staging debe conservar el dato fuente. La única conversión esperada es la de tipos del conector.

Constraint recomendada (fila válida):

```text
NOT IsNull(CUSTOMER_ID) And
NOT IsNull(DOC_TYPE) And
NOT IsNull(DOC_NUMBER) And
NOT IsNull(FIRST_NAME) And
NOT IsNull(LAST_NAME) And
NOT IsNull(CITY) And
NOT IsNull(REGION) And
NOT IsNull(SRC_CREATED_AT) And
NOT IsNull(SRC_UPDATED_AT)
```

Si la constraint falla, el Transformer debe enviar la fila a un **reject link** (archivo `rejects/customer_<RUN_ID>.csv`) o fallar el job. Para este proyecto se prefiere **fallar**: una fila obligatoria nula indica un problema de fuente que no debe silenciarse. Si se usa reject link, el job debe terminar en fallo si el archivo de rechazo tiene filas; no lo deje como “success” silencioso.

### 4.3 Propiedades del target Oracle

- Connection: `CONN_ORACLE_NEXUS`.
- Usage: **Target**.
- Table name: `NEXUS_STG.S_CUSTOMER`.
- Write mode: **Insert**.
- `Generate SQL at runtime`: **Yes** (o SQL manual equivalente; no incluya `LOADED_AT`).
- `Fail on row errors`: **Yes**.
- Transaction/Record count: **0** (todo el lote en una transacción) o un valor alto; para 2.500 filas, 0 es correcto.
- Before SQL:
  ```sql
  DELETE FROM NEXUS_STG.S_CUSTOMER WHERE BATCH_RUN_ID = #RUN_ID#;
  ```
- After SQL: ninguna. La auditoría de conteos se hace en `JOB_UTL_RECONCILE` y en Director.
- Partitioning: `Same` o `Auto`; no hay necesidad de repartir por clave en este volumen.

## 5. SQL de referencia

```sql
SELECT
  customer_id,
  doc_type,
  doc_number,
  first_name,
  last_name,
  email,
  phone,
  city,
  region,
  segment,
  created_at,
  updated_at
FROM crm.customers
WHERE ('#RUN_MODE#' = 'FULL'
       OR updated_at >= STR_TO_DATE('#WM_CRM#', '%Y-%m-%d %H:%i:%s'))
ORDER BY customer_id;
```

Notas:

- `#RUN_MODE#`, `#WM_CRM#` y `#RUN_ID#` son parámetros de DataStage. En propiedades de stage se usa `#...#`; en expresiones Transformer se usa el nombre del parámetro sin `#`.
- El `ORDER BY` es útil para extracciones de una sola partición; el parallel engine no garantiza orden global si particiona. No es un requisito funcional.
- `STR_TO_DATE` es MySQL. Si usa un conector PostgreSQL por error, la query no es portable; mantenga el origen correcto.

## 6. Modos full e incremental

- **FULL:** `RUN_MODE='FULL'`; el `OR` hace verdadera la condición y se extraen todos los clientes. `WM_CRM` puede venir con el default.
- **INCREMENTAL:** `updated_at >= STR_TO_DATE(WM_CRM, ...)`. El límite es inclusivo, igual que Bash; la fila del watermark se reprocesa y SCD2 decide si cambió por hash.
- Si `WM_CRM` está vacío o inválido, el wrapper lo reemplaza por `1970-01-01 00:00:00`; el job hará extracción completa de clientes. Esto es un fallback seguro, no un incremental silencioso.

## 7. Claves, idempotencia y transacción

- Clave de negocio: `CUSTOMER_ID`.
- Clave de lote: `(BATCH_RUN_ID, CUSTOMER_ID)`; no hay constraint en Oracle, pero el `DELETE` por `BATCH_RUN_ID` evita duplicados en reejecución.
- `Before SQL` borra el lote antes de insertar. Si el job falla y Oracle hace rollback, el lote anterior queda intacto; si falla después del commit, la reejecución vuelve a borrar e insertar.
- No use `TRUNCATE`: borraría otras corridas y rompería la trazabilidad.

## 8. Errores y rechazos

| Situación | Comportamiento esperado |
|---|---|
| MySQL no responde / credenciales inválidas | Job falla en el source; Director muestra el error ODBC; no se escribe staging |
| `customer_id` o campo obligatorio NULL | Job falla por constraint o por `NOT NULL` del target; no se carga parcialmente el lote |
| `customer_id` fuera de `NUMBER(12)` | Job falla en el target; revisar dominio de la fuente |
| `updated_at` inválido | MySQL/ODBC falla en la conversión; revisar la fuente |
| Antes SQL falla | Job falla; no se inserta nada |
| Fila rechazada por el target | `Fail on row errors=Yes`; el job falla y Director identifica la fila |

No hay `STG_REJECT` para CRM en este job: las reglas de negocio (documento duplicado, email inválido, segmento faltante) las maneja `NEXUS_STG.PKG_DQ` después de staging. Un duplicado de `DOC_NUMBER` es CRITICAL y aborta la corrida; no se “corrige” en el job.

## 9. Criterios de aceptación

Ejecutar con un `RUN_ID` real y comparar contra la fuente:

```sql
-- 1. Conteo del lote vs. conteo de la consulta fuente (misma condición).
SELECT COUNT(*) AS STG_ROWS
  FROM NEXUS_STG.S_CUSTOMER
 WHERE BATCH_RUN_ID = &run_id;

-- 2. Duplicados de clave de negocio dentro del lote (debe ser 0).
SELECT CUSTOMER_ID, COUNT(*) AS N
  FROM NEXUS_STG.S_CUSTOMER
 WHERE BATCH_RUN_ID = &run_id
 GROUP BY CUSTOMER_ID
HAVING COUNT(*) > 1;

-- 3. Nulos permitidos vs. fuente.
SELECT COUNT(*) AS EMAIL_NULLS
  FROM NEXUS_STG.S_CUSTOMER
 WHERE BATCH_RUN_ID = &run_id AND EMAIL IS NULL;

-- 4. Rango de timestamps.
SELECT MIN(SRC_CREATED_AT), MAX(SRC_CREATED_AT),
       MIN(SRC_UPDATED_AT), MAX(SRC_UPDATED_AT)
  FROM NEXUS_STG.S_CUSTOMER
 WHERE BATCH_RUN_ID = &run_id;

-- 5. LOADED_AT poblado por el default.
SELECT COUNT(*) AS SIN_LOADED_AT
  FROM NEXUS_STG.S_CUSTOMER
 WHERE BATCH_RUN_ID = &run_id AND LOADED_AT IS NULL;
```

Criterios:

- `STG_ROWS` = filas devueltas por el SELECT fuente con el mismo `RUN_MODE`/`WM_CRM` (documente el conteo fuente en la evidencia).
- Duplicados = 0.
- `SIN_LOADED_AT` = 0.
- `SRC_UPDATED_AT` máximo del lote ≤ máximo de la fuente; si es incremental, el mínimo debe ser ≥ `WM_CRM` (con el margen inclusivo).
- Reejecutar el mismo `RUN_ID` deja `STG_ROWS` igual, no duplica.
- `ETL_RUN`/`ETL_STEP` no se usan en este job; el conteo se refleja en `JOB_UTL_RECONCILE` y en el log de Director.

## 10. Evidencia a capturar

1. Captura de Designer con el job y los tres stages (`ODB_SRC_CRM_CUSTOMERS`, `TRF_CUSTOMER`, `ORA_TGT_STG_CUSTOMER`).
2. Captura de las propiedades del source (query y connection) y del target (`Before SQL`, write mode, fail on row errors), **sin password**.
3. `dsjob -jobinfo <proyecto> JOB_LD_CUSTOMER_CRM` y `dsjob -logsum`.
4. `dsjob -logdetail` o el fragmento donde se vean filas leídas/escritas y el `RUN_ID`.
5. Salida de las consultas de la sección 9 con el `RUN_ID` y timestamp.
6. Conteo fuente ejecutado en MySQL con la misma condición, guardado como `source_count.txt`.
7. Hash del archivo de evidencia/manifiesto; no incluir credenciales ni `.env`.

## 11. Notas de construcción

- No mapee `LOADED_AT`; si el conector genera SQL con todas las columnas de la tabla, exclúyala explícitamente o use SQL manual.
- Si su versión del Oracle Connector no acepta `Before SQL` con `#RUN_ID#`, use un parámetro de sesión o un stage `Oracle Connector` en modo PL/SQL que haga `DELETE` y luego el insert; documente el cambio.
- Si usa el conector nativo MySQL en vez de ODBC, mantenga el mismo SELECT y verifique el tratamiento de `DATETIME`/`utf8mb4`.
- El job no debe ejecutarse en paralelo con otra corrida que use el mismo `NEXUS_STG` sin coordinación; `JOB_UTL_PRUNE_STAGING` y los `DELETE` por lote asumen exclusión mutua.
