# JOB_LD_SALES_LEGACY

**Tipo:** Parallel job  
**Carpeta sugerida:** `Jobs/10_Staging`  
**Origen:** archivos `data/pos/sales_pos_YYYY-MM-DD.csv` (pipe-delimited, sin header)  
**Destino:** Oracle 23ai `NEXUS_STG.S_POS_SALES`  
**Parámetros:** `RUN_ID`, `RUN_MODE`, `RUN_DATE`, `POS_FILE_PATTERN`  
**Estado:** especificación construible; no ejecutada en este repo.

## 1. Propósito

Cargar el feed legacy de ventas agregadas por día/tienda/SKU en staging. El archivo tiene **exactamente 9 campos**, en este orden, separados por `|`, sin cabecera:

```text
sale_date|store_code|sku|quantity|gross_amount|discount_amount|net_amount|currency|txn_count
```

Ejemplo real del repo:

```text
2026-12-11|ST021|MUE-0324|1|285400.00|0.00|285400.00|CLP|20
```

El job agrega dos columnas de control: `BATCH_RUN_ID` (parámetro `RUN_ID`) y `SOURCE_FILE` (path del archivo leído). `LOADED_AT` lo pone Oracle por default y **no se mapea**.

## 2. Contrato exacto

### 2.1 Archivo

| # | Campo | Tipo lógico | Regla |
|---|---|---|---|
| 1 | `sale_date` | date `YYYY-MM-DD` | fecha de venta; debe ser válida |
| 2 | `store_code` | string(10) | no vacío; ej. `ST001` |
| 3 | `sku` | string(20) | no vacío; ej. `ELE-0001` |
| 4 | `quantity` | integer | > 0 para ventas; DQ marca no positivas y las pone en cuarentena |
| 5 | `gross_amount` | decimal(14,2) | >= 0; DQ marca negativas |
| 6 | `discount_amount` | decimal(14,2) | >= 0; DQ valida `net = gross - discount` |
| 7 | `net_amount` | decimal(14,2) | >= 0; DQ marca negativas |
| 8 | `currency` | char(3) | ISO de 3 letras mayúsculas; ej. `CLP` |
| 9 | `txn_count` | integer | >= 0; conteo de transacciones agregadas |

Propiedades del archivo:

- Delimitador: `|` (pipe).
- Sin header: `First line is column names = No`.
- Codificación: ASCII/UTF-8; saltos de línea LF. No use CRLF.
- Sin comillas, sin escapes, sin campos multilínea. Un `|` dentro de un campo rompe el contrato.
- El nombre del archivo codifica la fecha: `sales_pos_YYYY-MM-DD.csv`. El job **no** deriva la fecha del nombre si se usa un patrón; para incremental pase el archivo exacto y valide la fecha en el preflight del scheduler.

### 2.2 Destino `NEXUS_STG.S_POS_SALES`

| Columna | Tipo Oracle | Nulo | Origen / derivación |
|---|---|---|---|
| `BATCH_RUN_ID` | `NUMBER` | No | `RUN_ID` |
| `SALE_DATE` | `DATE` | No | campo 1 convertido a date |
| `STORE_CODE` | `VARCHAR2(10 CHAR)` | No | campo 2 |
| `SKU` | `VARCHAR2(20 CHAR)` | No | campo 3 |
| `QUANTITY` | `NUMBER(10)` | No | campo 4 |
| `GROSS_AMOUNT` | `NUMBER(14,2)` | No | campo 5 |
| `DISCOUNT_AMOUNT` | `NUMBER(14,2)` | No | campo 6 |
| `NET_AMOUNT` | `NUMBER(14,2)` | No | campo 7 |
| `CURRENCY` | `CHAR(3)` | No | campo 8 |
| `TXN_COUNT` | `NUMBER(8)` | No | campo 9 |
| `SOURCE_FILE` | `VARCHAR2(255)` | No | propiedad “File name column” del Sequential File |
| `LOADED_AT` | `TIMESTAMP` default `SYSTIMESTAMP` | No | **no mapear** |

`SOURCE_FILE` puede ser el path completo que entrega el stage (recomendado) o el basename si se aplica una transformación. El contrato solo exige que no sea nulo y que permita identificar el archivo; para la evidencia, compare que termine con `sales_pos_<fecha>.csv`.

## 3. Parámetros del job

| Parámetro | Tipo | Obligatorio | Default | Uso |
|---|---|---|---|---|
| `RUN_ID` | Integer | Sí | `0` | `BATCH_RUN_ID` y `DELETE` del lote |
| `RUN_MODE` | String | Sí | `INCREMENTAL` | `FULL`/`INCREMENTAL`; no cambia el parser, sí la selección de archivos |
| `RUN_DATE` | String | Sí | `1970-01-01` | fecha lógica; el wrapper selecciona el archivo exacto en incremental |
| `POS_FILE_PATTERN` | String/Path | No | `/nexus/data/pos/sales_pos_*.csv` | archivo exacto, patrón o archivo-lista soportado por el stage |

`POS_FILE_PATTERN` es un path del **engine**, no del repositorio local. En el sandbox del repo no existe `/nexus/data/pos`; en el entorno licenciado debe existir en todos los nodos o estar montado por NFS.

## 4. Secuencia de stages

```text
SEQ_SRC_POS → LNK_POS → TRF_POS → LNK_POS_OUT → ORA_TGT_STG_POS
```

| # | Stage | Tipo | Nombre | Propósito |
|---|---|---|---|---|
| 1 | Source | Sequential File | `SEQ_SRC_POS` | Lee uno o más archivos POS con file pattern |
| 2 | Transform | Parallel Transformer | `TRF_POS` | Inyecta `RUN_ID`, normaliza strings y mapea tipos |
| 3 | Target | Oracle Connector | `ORA_TGT_STG_POS` | Inserta en `NEXUS_STG.S_POS_SALES` |

Opcional: un reject link del Sequential File a `SEQ_REJ_POS` (archivo `rejects/pos_<RUN_ID>.csv`) para diagnóstico. Si se usa, el job debe fallar cuando el archivo de rechazo tenga filas; no lo trate como éxito.

### 4.1 Propiedades del Sequential File

- File: `#POS_FILE_PATTERN#`.
- Read method: **File pattern** (si el valor es un archivo exacto, también funciona con “Specific file”).
- First line is column names: **No**.
- Delimiter: `|`.
- Null field value: vacío (no hay nulos en el contrato POS; si aparece un campo vacío, el stage/target debe fallar).
- File name column: **Yes**, nombre `SOURCE_FILE`, tipo `varchar(255)`. Esta propiedad agrega el pathname del archivo leído; es la forma correcta de poblar `SOURCE_FILE` cuando se leen varios archivos.
- Reject mode: **Fail** (recomendado) o **Save** con reject link. No use `Continue` silencioso.
- Missing file mode:
  - **OK** para ejecuciones incrementales programadas donde la ausencia del archivo debe equivaler a “sin POS” (Bash lo marca `SKIPPED`; DataStage no tiene ese estado).
  - **Error** si el scheduler ya validó que el archivo debe existir. El wrapper puede pasar `SKIP_POS=1` para omitir el job.
- Read from multiple nodes: `No` para archivos pequeños; si se habilita, `Keep file partitions` y el orden de `SOURCE_FILE` pueden cambiar. Para 15 archivos/33k filas, un solo lector es suficiente.
- Schema: defina las columnas con los tipos de la sección 4.2. No deje todo como string si quiere que el stage rechace fechas/números inválidos. Para `SALE_DATE`, fije explícitamente el formato de fecha `%yyyy-%mm-%dd` (o el equivalente de su versión); no dependa del locale del engine.

### 4.2 Columnas del Sequential File y Transformer

| Columna de entrada | Tipo DataStage | Columna de salida | Derivación |
|---|---|---|---|
| `SALE_DATE` | `date` | `SALE_DATE` | directo |
| `STORE_CODE` | `varchar(10)` | `STORE_CODE` | `Trim(STORE_CODE)` |
| `SKU` | `varchar(20)` | `SKU` | `Trim(SKU)` |
| `QUANTITY` | `integer` | `QUANTITY` | directo |
| `GROSS_AMOUNT` | `decimal(14,2)` | `GROSS_AMOUNT` | directo |
| `DISCOUNT_AMOUNT` | `decimal(14,2)` | `DISCOUNT_AMOUNT` | directo |
| `NET_AMOUNT` | `decimal(14,2)` | `NET_AMOUNT` | directo |
| `CURRENCY` | `varchar(3)` | `CURRENCY` | `Trim(CURRENCY)`; DQ valida mayúsculas |
| `TXN_COUNT` | `integer` | `TXN_COUNT` | directo |
| `SOURCE_FILE` | `varchar(255)` | `SOURCE_FILE` | directo (file name column) |
| — | — | `BATCH_RUN_ID` | `RUN_ID` |

No convierta `NET_AMOUNT` en `GROSS_AMOUNT - DISCOUNT_AMOUNT`: el archivo debe traer el neto y DQ verifica el descuadre. Si lo “corrige” en el job, oculta un error de la fuente.

### 4.3 Propiedades del target Oracle

- Connection: `CONN_ORACLE_NEXUS`.
- Usage: **Target**.
- Table name: `NEXUS_STG.S_POS_SALES`.
- Write mode: **Insert**.
- `Generate SQL at runtime`: **Yes**; no mapear `LOADED_AT`.
- `Fail on row errors`: **Yes**.
- `Record count`: **0** (lote completo) o alto.
- `Before SQL`:
  ```sql
  DELETE FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = #RUN_ID#;
  ```
- Partitioning: `Same`/`Auto`.

## 5. SQL / lógica de referencia

No hay SQL de base; la referencia de validación es la misma que usa Bash (`scripts/steps.sh`, `validate_pos_file`):

```text
NF == 9
$1 == fecha del nombre del archivo (YYYY-MM-DD)
$2 != "" y $3 != ""
$4 entero positivo
$5, $6, $7 numéricos
$8 ^[A-Z]{3}$
$9 entero >= 0
```

En DataStage, la validación de tipos la hace el Sequential File (date/integer/decimal), la de campos vacíos la hace el target (`NOT NULL`) y la de reglas de negocio la hace `NEXUS_STG.PKG_DQ`:

- `POS_DUPLICATE_BUSINESS_KEY` (CRITICAL): duplicados `(SALE_DATE, STORE_CODE, SKU)` en el lote.
- `POS_UNKNOWN_SKU` (WARN): SKU no está en staging de producto ni en `DIM_PRODUCT` actual; se mueve a `STG_REJECT`.
- `POS_UNKNOWN_STORE` (WARN): tienda no está en staging ni en `DIM_STORE`; se mueve a `STG_REJECT`.
- `POS_NONPOSITIVE_QUANTITY`, `POS_NEGATIVE_AMOUNT`, `POS_AMOUNT_MISMATCH`, `POS_FUTURE_SALE_DATE` (WARN): cuarentena.

Si se quiere replicar la validación estricta de Bash **antes** de Oracle, agregue un `JOB_UTL_CHECK_POS_FILES` con un `Exec Command`/Shell o una rutina que ejecute `awk` y falle; no lo esconda dentro del Transformer. Documente si opta por esa variante.

## 6. Modos full e incremental

- **Incremental:** el wrapper pasa `POS_FILE_PATTERN=/nexus/data/pos/sales_pos_<RUN_DATE>.csv` (archivo exacto). Si no existe:
  - `Missing file mode=OK` → job termina con 0 filas; la secuencia sigue; `JOB_UTL_RECONCILE` verifica 0 POS. Es equivalente funcional a `SKIPPED` de Bash, pero el estado de Director será “OK”, no “SKIPPED”.
  - `SKIP_POS=1` → la secuencia ni siquiera ejecuta el job.
  - `Missing file mode=Error` → job falla; úselo si el archivo es obligatorio.
- **Full:** `POS_FILE_PATTERN=/nexus/data/pos/sales_pos_*.csv` carga todos los archivos. Bash full solo carga hasta ayer; si quiere igualarlo, pase un patrón/lista restringida o un archivo-lista generado por el scheduler. DataStage no filtra por fecha del nombre automáticamente.
- `RUN_DATE` no se usa para filtrar filas dentro del job; se usa para que el wrapper elija el archivo incremental y para la evidencia. No agregue un filtro `SALE_DATE = RUN_DATE` si usa un patrón full: rompería la carga histórica.

## 7. Claves, idempotencia y transacción

- Clave de negocio: `(SALE_DATE, STORE_CODE, SKU)`; DQ la valida como CRITICAL.
- Clave de lote: `(BATCH_RUN_ID, SALE_DATE, STORE_CODE, SKU)`; el `DELETE` por `RUN_ID` evita duplicados en reejecución.
- `Before SQL` borra el lote antes de insertar. No use `TRUNCATE`.
- Si el job lee varios archivos y uno falla, el target no debe commitear un lote parcial; `Record count=0` y `Fail on row errors=Yes` lo evitan en la medida de lo posible. Si el engine commitea por partición, reejecute el mismo `RUN_ID`: el borrado elimina el lote parcial.

## 8. Errores y rechazos

| Situación | Comportamiento |
|---|---|
| Archivo no existe | `Missing file mode=OK` → 0 filas; `Error` → job falla; `SKIP_POS=1` → no se ejecuta |
| Línea con != 9 campos | Sequential File reject/fail; Director indica archivo y línea |
| Fecha inválida o formato distinto | Falla la conversión a `date`; no se carga la fila |
| `quantity`/`txn_count` no entero | Falla la conversión; no se carga la fila |
| `gross/discount/net` no decimal | Falla la conversión; no se carga la fila |
| Campo obligatorio vacío | Target `NOT NULL` falla; job falla |
| `CURRENCY` minúsculas o distinta de 3 letras | Target acepta `CHAR(3)` pero DQ no tiene regla de formato; agregue una constraint en el Transformer si lo necesita. Recomendado: `Length(Trim(CURRENCY)) = 3` y `Uppercase(Trim(CURRENCY)) = Trim(CURRENCY)` |
| Duplicado de clave | Pasa staging; DQ CRITICAL aborta antes de hechos |
| SKU/tienda desconocidos | DQ WARN; fila a `STG_REJECT` y se elimina de staging |
| Descuadre de montos | DQ WARN; fila a `STG_REJECT` |

No invente un `STG_REJECT` desde el job para errores de parseo: el archivo no se cargó, no hay fila Oracle que rechazar. El rechazo de parseo se evidencia con el log de Director y el archivo original.

## 9. Criterios de aceptación

```sql
-- 1. Conteo del lote.
SELECT COUNT(*) AS STG_ROWS
  FROM NEXUS_STG.S_POS_SALES
 WHERE BATCH_RUN_ID = &run_id;

-- 2. Duplicados de clave de negocio (debe ser 0; DQ lo exige).
SELECT SALE_DATE, STORE_CODE, SKU, COUNT(*) AS N
  FROM NEXUS_STG.S_POS_SALES
 WHERE BATCH_RUN_ID = &run_id
 GROUP BY SALE_DATE, STORE_CODE, SKU
HAVING COUNT(*) > 1;

-- 3. SOURCE_FILE no nulo y coherente con la fecha.
SELECT SOURCE_FILE, COUNT(*) AS N
  FROM NEXUS_STG.S_POS_SALES
 WHERE BATCH_RUN_ID = &run_id
 GROUP BY SOURCE_FILE
 ORDER BY SOURCE_FILE;

-- 4. Rango de fechas.
SELECT MIN(SALE_DATE), MAX(SALE_DATE)
  FROM NEXUS_STG.S_POS_SALES
 WHERE BATCH_RUN_ID = &run_id;

-- 5. Neto del lote (comparar con awk sobre los archivos).
SELECT SUM(NET_AMOUNT) AS NET_TOTAL
  FROM NEXUS_STG.S_POS_SALES
 WHERE BATCH_RUN_ID = &run_id;

-- 6. Filas en cuarentena DQ para la corrida.
SELECT RULE_CODE, COUNT(*) AS N
  FROM NEXUS_STG.STG_REJECT
 WHERE RUN_ID = &run_id
 GROUP BY RULE_CODE;
```

Criterios:

- `STG_ROWS` = suma de líneas de los archivos seleccionados, **menos** las filas que DQ mueva a cuarentena después de staging. Documente ambos números: staging crudo y staging post-DQ.
- Duplicados = 0.
- `SOURCE_FILE` no nulo; cada valor debe corresponder a un archivo existente y su fecha debe coincidir con `sales_pos_YYYY-MM-DD.csv` (validación de scheduler/evidencia).
- `NET_TOTAL` = suma de `net_amount` de los archivos; tolerancia 0.05 por redondeo.
- Reejecutar el mismo `RUN_ID` no duplica.
- En incremental, `MIN(SALE_DATE)=MAX(SALE_DATE)=RUN_DATE` si se cargó el archivo exacto; en full, el rango depende de los archivos seleccionados.

## 10. Evidencia a capturar

1. Captura de Designer con `SEQ_SRC_POS`, `TRF_POS`, `ORA_TGT_STG_POS` y la propiedad “File name column”.
2. Captura del `Before SQL` del target.
3. `ls -l` de los archivos POS usados, `wc -l` y `sha256sum` de cada uno.
4. `dsjob -jobinfo`/`-logsum`; `-logdetail` con archivos leídos y filas.
5. Conteos y sumas de la sección 9.
6. Si hubo rechazos/cuarentena: filas de `STG_REJECT`, archivo original y explicación.
7. Manifiesto con `RUN_ID`, `RUN_DATE`, patrón, hashes y timestamps.

## 11. Notas de construcción

- La propiedad “File name column” es la forma soportada de obtener el pathname; si su versión no la tiene, use un stage `Sequential File` por archivo con un parámetro `SOURCE_FILE` explícito y ejecute el job una vez por archivo desde el scheduler. No invente `SOURCE_FILE` con una constante si lee varios archivos.
- Si usa `File pattern` con un archivo-lista, el stage puede aceptar una expresión shell; evite inyección y use una lista generada por el scheduler, no un valor arbitrario de usuario.
- Los archivos POS del repo son datos sintéticos. No los presente como datos de producción.
- El job no archiva ni registra los archivos en `FILE_REGISTRY`; eso queda en el wrapper/scheduler. Ver diferencias con Bash en el README principal.
