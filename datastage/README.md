# NEXUS · Capa de integración IBM DataStage

Esta carpeta contiene la implementación paralela de la capa de integración de NEXUS para **IBM InfoSphere Information Server / DataStage 11.7+**. Es una ruta enterprise sobre el mismo modelo de datos que la ruta local Bash + Oracle + PL/SQL: mismas tablas, mismas columnas, mismas reglas de calidad y misma reconciliación.

> **Estado de verificación:** los jobs, secuencias y parámetros de esta carpeta fueron **diseñados y revisados estáticamente** contra el DDL y los paquetes PL/SQL de `sql/oracle/`. **No se ejecutaron en este repositorio**: no hay servidor Information Server, licencia, proyecto DataStage ni conectores instalados. Tampoco hay capturas, logs de `dsjob`, export XML/ISX ni resultados de jobs. El script `scripts/dsjob_run_nexus.sh` sí pasó `bash -n`. La primera ejecución real debe hacerse en un entorno licenciado y documentarse según `evidence-checklist.md`. No se afirma que `dsjob` funcione sin servidor.

## 1. Qué implementa

| Job | Tipo | Función | Destino |
|---|---|---|---|
| `JOB_LD_CUSTOMER_CRM` | Parallel | MySQL `crm.customers` → staging | `NEXUS_STG.S_CUSTOMER` |
| `JOB_LD_ORDER_ERP` | Parallel (4 flujos) | PostgreSQL `erp.products/stores/orders/order_lines` → staging | `NEXUS_STG.S_PRODUCT`, `S_STORE`, `S_ORDER`, `S_ORDER_LINE` |
| `JOB_LD_SALES_LEGACY` | Parallel | archivos `data/pos/sales_pos_YYYY-MM-DD.csv` → staging | `NEXUS_STG.S_POS_SALES` |
| `JOB_DW_DIM_CUSTOMER_SCD2` | Parallel | staging → dimensión SCD2 | `NEXUS_DW.DIM_CUSTOMER` |
| `JOB_DW_DIM_PRODUCT_SCD2` | Parallel | staging → dimensión SCD2 | `NEXUS_DW.DIM_PRODUCT` |
| `JOB_DW_DIM_STORE_SCD1` | Parallel | staging → dimensión SCD1 | `NEXUS_DW.DIM_STORE` |
| `JOB_DW_FACT_SALES` | Parallel | staging + dimensiones → hechos | `NEXUS_DW.FCT_SALES` |
| `JSQ_NEXUS_DAILY` | Sequence | orquesta extracción, staging, DQ, dimensiones, hechos, reconciliación y watermarks | `NEXUS_CTL` / `NEXUS_DW` |
| `JOB_UTL_*` | Parallel | preflight, prune, DQ, reconciliación, watermarks, cierre y fallo | `NEXUS_CTL` / staging / DW |

Las especificaciones construibles están en `job-specs/`:

- `JOB_LD_CUSTOMER_CRM.md`
- `JOB_LD_ORDER_ERP.md`
- `JOB_LD_SALES_LEGACY.md`
- `JOB_DW_DIM_CUSTOMER_SCD2.md`
- `JOB_DW_DIM_PRODUCT_SCD2.md`
- `JOB_DW_DIM_STORE_SCD1.md`
- `JOB_DW_FACT_SALES.md`
- `JSQ_NEXUS_DAILY.md`
- `JOB_UTL_SUPPORT.md` (preflight, prune, DQ, reconciliación, watermarks, cierre/fallo)

## 2. Arquitectura

```mermaid
flowchart LR
  subgraph SRC["Fuentes"]
    MY[("MySQL 8.4<br/>crm.customers")]
    PG[("PostgreSQL 16<br/>erp.*")]
    POS["POS<br/>sales_pos_YYYY-MM-DD.csv"]
  end

  subgraph DS["DataStage 11.7+ · proyecto NEXUS_DS"]
    LDC["JOB_LD_CUSTOMER_CRM"]
    LDE["JOB_LD_ORDER_ERP"]
    LDP["JOB_LD_SALES_LEGACY"]
    DQ["JOB_UTL_DQ_CHECKS"]
    DC["JOB_DW_DIM_CUSTOMER_SCD2"]
    DP["JOB_DW_DIM_PRODUCT_SCD2"]
    DS1["JOB_DW_DIM_STORE_SCD1"]
    DF["JOB_DW_FACT_SALES"]
    REC["JOB_UTL_RECONCILE"]
    WM["JOB_UTL_UPDATE_WATERMARKS"]
    JSQ["JSQ_NEXUS_DAILY"]
  end

  subgraph ORA["Oracle 23ai Free · FREEPDB1"]
    STG["NEXUS_STG.S_*"]
    DW["NEXUS_DW.DIM_* / FCT_SALES"]
    CTL["NEXUS_CTL.ETL_RUN / ETL_STEP / DQ_RESULT / WATERMARK"]
  end

  MY --> LDC --> STG
  PG --> LDE --> STG
  POS --> LDP --> STG
  STG --> DQ --> CTL
  STG --> DC --> DW
  STG --> DP --> DW
  STG --> DS1 --> DW
  STG --> DF --> DW
  DW --> REC --> CTL
  REC --> WM --> CTL
  JSQ -. orquesta .-> LDC & LDE & LDP & DQ & DC & DP & DS1 & DF & REC & WM
```

La secuencia `JSQ_NEXUS_DAILY` es el equivalente del orquestador `scripts/orchestrate.sh`:

```text
PREFLIGHT → PRUNE_STAGING → LD_CUSTOMER → LD_ORDER_ERP → LD_SALES_LEGACY
→ DQ_CHECKS → DIM_CUSTOMER → DIM_PRODUCT → DIM_STORE → FACT_SALES
→ RECONCILE → UPDATE_WATERMARKS → END_RUN
```

Si cualquier actividad falla, la secuencia aborta y ejecuta `JOB_UTL_FAIL_RUN`; no se ejecutan dimensiones/hechos posteriores ni se avanzan watermarks.

## 3. Requisitos

### 3.1 Plataforma

- **IBM InfoSphere Information Server 11.7 o superior** (ideal 11.7.1.x con fix pack certificado) con **DataStage parallel engine**.
- Clientes **Designer** y **Director** (o Flow Designer, si la instalación lo habilita) y acceso al **Operations Console**.
- **Oracle Connector** de DataStage para escribir/leer Oracle. Verifique que el fix pack y el cliente Oracle instalados estén certificados para **Oracle Database 23ai Free**. DataStage 11.7 es anterior a 23ai; si el connector de su instalación no está certificado para 23ai, use un cliente Oracle certificado (19c/21c) o el **ODBC Connector** con un driver Oracle certificado. No se promete compatibilidad nativa sin probarla.
- Conectividad a MySQL 8.4 y PostgreSQL 16 mediante:
  - **ODBC Connector** con drivers ODBC certificados (MySQL ODBC 8.x/9.x Unicode; psqlODBC 16 o DataDirect), o
  - conectores nativos MySQL/PostgreSQL **solo si están licenciados e instalados** en su Information Server. La edición y los conectores disponibles varían por contrato; verifique licencias antes de asumir que existen.
- Sistema operativo del engine Linux x86_64 con los binarios de DataStage en el `PATH` (`dsjob`, `dsenv`).
- Espacio y permisos para logs, rechazos y archivos POS en **todos los nodos** del engine (montaje compartido o copia local; no asuma que el path del repositorio existe en el servidor).

### 3.2 Licencias

- Licencia de Information Server/DataStage que incluya el **parallel engine** y los conectores usados.
- El **Oracle Connector** y algunos conectores de bases de datos pueden requerir licencia adicional. Confirme con su contrato; este repositorio no distribuye software IBM ni licencias.
- No hay licencia ni servidor en el sandbox donde se escribió esta carpeta.

### 3.3 Permisos de DataStage

- Rol de **DataStage Developer** para construir/compilar jobs y **DataStage Operator** para ejecutarlos en producción.
- El usuario OS que ejecuta `dsjob` debe pertenecer al grupo de DataStage (`dstage` o equivalente) y poder leer `dsenv`.
- El usuario de DataStage debe poder leer los archivos POS y escribir logs/rechazos en el path configurado.
- Las credenciales de conexión se guardan en **Connection objects** de DataStage o en un **authfile** de `dsjob`; nunca en este repositorio ni en la línea de comandos.

### 3.4 Permisos Oracle

Se recomienda un usuario dedicado `NEXUS_DS` (no reutilizar `NEXUS_RO`, que es solo lectura, ni dar DDL). El usuario necesita, como mínimo:

```sql
-- Ejecutar la lógica auditada y los paquetes definer-rights.
GRANT CREATE SESSION TO NEXUS_DS;
GRANT EXECUTE ON NEXUS_CTL.PKG_ETL_AUDIT TO NEXUS_DS;
GRANT EXECUTE ON NEXUS_STG.PKG_DQ TO NEXUS_DS;
GRANT EXECUTE ON NEXUS_STG.PKG_STG_ADMIN TO NEXUS_DS;
GRANT EXECUTE ON NEXUS_DW.PKG_DWH_LOAD TO NEXUS_DS;

-- Leer staging, dimensiones, hechos y control.
GRANT SELECT ON NEXUS_STG.S_CUSTOMER   TO NEXUS_DS;
GRANT SELECT ON NEXUS_STG.S_PRODUCT    TO NEXUS_DS;
GRANT SELECT ON NEXUS_STG.S_STORE      TO NEXUS_DS;
GRANT SELECT ON NEXUS_STG.S_ORDER      TO NEXUS_DS;
GRANT SELECT ON NEXUS_STG.S_ORDER_LINE TO NEXUS_DS;
GRANT SELECT ON NEXUS_STG.S_POS_SALES  TO NEXUS_DS;
GRANT SELECT ON NEXUS_STG.STG_REJECT   TO NEXUS_DS;
GRANT SELECT ON NEXUS_DW.DIM_DATE      TO NEXUS_DS;
GRANT SELECT ON NEXUS_DW.DIM_CUSTOMER  TO NEXUS_DS;
GRANT SELECT ON NEXUS_DW.DIM_PRODUCT   TO NEXUS_DS;
GRANT SELECT ON NEXUS_DW.DIM_STORE     TO NEXUS_DS;
GRANT SELECT ON NEXUS_DW.FCT_SALES     TO NEXUS_DS;
GRANT SELECT ON NEXUS_CTL.VW_RUNS, NEXUS_CTL.VW_RUN_STEPS,
                 NEXUS_CTL.VW_DQ_RESULTS, NEXUS_CTL.VW_WATERMARKS TO NEXUS_DS;
GRANT SELECT ON NEXUS_CTL.WATERMARK TO NEXUS_DS;

-- Escritura directa de staging (los jobs cargan S_* sin external tables).
GRANT INSERT, DELETE ON NEXUS_STG.S_CUSTOMER   TO NEXUS_DS;
GRANT INSERT, DELETE ON NEXUS_STG.S_PRODUCT    TO NEXUS_DS;
GRANT INSERT, DELETE ON NEXUS_STG.S_STORE      TO NEXUS_DS;
GRANT INSERT, DELETE ON NEXUS_STG.S_ORDER      TO NEXUS_DS;
GRANT INSERT, DELETE ON NEXUS_STG.S_ORDER_LINE TO NEXUS_DS;
GRANT INSERT, DELETE ON NEXUS_STG.S_POS_SALES  TO NEXUS_DS;
```

Notas:

- No se conceden `INSERT/UPDATE/DELETE` sobre `NEXUS_DW` ni `NEXUS_CTL`: las dimensiones/hechos se escriben mediante `NEXUS_DW.PKG_DWH_LOAD` (definer-rights) y la auditoría mediante `NEXUS_CTL.PKG_ETL_AUDIT`.
- Si su política prohíbe escribir staging directamente, use la variante “DataStage escribe archivos landing y llama a `NEXUS_STG.PKG_STG_LOAD`”; las specs indican los puntos de cambio.
- El DDL de usuarios/grants no se ejecutó en este repo. Un DBA debe revisarlo y aplicarlo en el entorno licenciado.

### 3.5 Permisos en las fuentes

- MySQL: usuario de solo lectura con `SELECT` sobre `crm.customers`.
- PostgreSQL: usuario de solo lectura con `SELECT` sobre `erp.products`, `erp.stores`, `erp.orders`, `erp.order_lines`.
- No use el usuario root de MySQL ni el superusuario de PostgreSQL para DataStage.

## 4. Contrato de datos

Las columnas y tipos son los de `sql/oracle/setup/11_stg_ddl.sql` y `12_dw_ddl.sql`. DataStage **no inventa** columnas: `BATCH_RUN_ID` se inyecta desde el parámetro `RUN_ID`; `LOADED_AT` queda a cargo del `DEFAULT SYSTIMESTAMP` de Oracle y no se mapea.

### 4.1 Staging

| Tabla | Columnas que carga DataStage | Clave de negocio | Origen |
|---|---|---|---|
| `NEXUS_STG.S_CUSTOMER` | `BATCH_RUN_ID`, `CUSTOMER_ID`, `DOC_TYPE`, `DOC_NUMBER`, `FIRST_NAME`, `LAST_NAME`, `EMAIL`, `PHONE`, `CITY`, `REGION`, `SEGMENT`, `SRC_CREATED_AT`, `SRC_UPDATED_AT` | `CUSTOMER_ID` | `crm.customers` |
| `NEXUS_STG.S_PRODUCT` | `BATCH_RUN_ID`, `PRODUCT_ID`, `SKU`, `PRODUCT_NAME`, `CATEGORY`, `BRAND`, `UNIT_PRICE`, `UNIT_COST`, `IS_ACTIVE`, `SRC_CREATED_AT`, `SRC_UPDATED_AT` | `PRODUCT_ID` / `SKU` | `erp.products` |
| `NEXUS_STG.S_STORE` | `BATCH_RUN_ID`, `STORE_ID`, `STORE_CODE`, `STORE_NAME`, `CITY`, `REGION`, `CHANNEL`, `SRC_CREATED_AT`, `SRC_UPDATED_AT` | `STORE_ID` / `STORE_CODE` | `erp.stores` |
| `NEXUS_STG.S_ORDER` | `BATCH_RUN_ID`, `ORDER_ID`, `CUSTOMER_ID`, `STORE_CODE`, `ORDER_TS`, `STATUS`, `CURRENCY`, `GROSS_AMOUNT`, `DISCOUNT_AMOUNT`, `NET_AMOUNT`, `SRC_CREATED_AT`, `SRC_UPDATED_AT` | `ORDER_ID` | `erp.orders` + `erp.stores` |
| `NEXUS_STG.S_ORDER_LINE` | `BATCH_RUN_ID`, `ORDER_LINE_ID`, `ORDER_ID`, `PRODUCT_ID`, `QUANTITY`, `UNIT_PRICE`, `DISCOUNT_AMOUNT`, `LINE_NET`, `SRC_UPDATED_AT` | `ORDER_LINE_ID` | `erp.order_lines` |
| `NEXUS_STG.S_POS_SALES` | `BATCH_RUN_ID`, `SALE_DATE`, `STORE_CODE`, `SKU`, `QUANTITY`, `GROSS_AMOUNT`, `DISCOUNT_AMOUNT`, `NET_AMOUNT`, `CURRENCY`, `TXN_COUNT`, `SOURCE_FILE` | `(SALE_DATE, STORE_CODE, SKU)` | archivos POS |

`S_ORDER_LINE` **no tiene** `SRC_CREATED_AT`; no la agregue. `S_POS_SALES` tiene **9 campos de archivo + `SOURCE_FILE`**; no agregue un décimo campo al archivo.

### 4.2 Warehouse

| Tabla | Grano | Clave técnica | Lógica |
|---|---|---|---|
| `NEXUS_DW.DIM_CUSTOMER` | Cliente/versión | `CUSTOMER_KEY` identity; único `(CUSTOMER_ID, VERSION_NO)`; un solo `IS_CURRENT='Y'` | SCD2 por hash SHA-256; `VALID_FROM`/`VALID_TO`; expira e inserta |
| `NEXUS_DW.DIM_PRODUCT` | Producto/versión | `PRODUCT_KEY`; único `(PRODUCT_ID, VERSION_NO)` | SCD2 por hash SHA-256; incluye precio/costo |
| `NEXUS_DW.DIM_STORE` | Tienda | `STORE_KEY`; únicos `STORE_ID`, `STORE_CODE` | SCD1 por `MERGE` |
| `NEXUS_DW.FCT_SALES` | Línea ERP o agregado POS | `SALE_KEY`; único `(SOURCE_SYSTEM, SOURCE_DOC_ID)` | MERGE idempotente; point-in-time en ERP; `-1` para desconocidos |

## 5. Parámetros

El parameter set recomendado es **`PS_NEXUS_DAILY`**. `JSQ_NEXUS_DAILY` y todos los jobs lo consumen.

| Parámetro | Tipo DataStage | Obligatorio | Default | Uso |
|---|---|---|---|---|
| `RUN_ID` | Integer | Sí | `0` (inválido: fuerza a pasarlo) | `ETL_RUN.RUN_ID` ya creado; se escribe como `BATCH_RUN_ID` y `FCT_SALES.RUN_ID` |
| `RUN_MODE` | String | Sí | `INCREMENTAL` | `FULL` o `INCREMENTAL`; se compara en SQL |
| `RUN_DATE` | String | Sí | `1970-01-01` (inválido) | Fecha lógica `YYYY-MM-DD`; selecciona el POS incremental |
| `WM_CRM` | String | No | `1970-01-01 00:00:00` | Watermark `MYSQL/CRM.CUSTOMERS` |
| `WM_PRODUCT` | String | No | `1970-01-01 00:00:00` | Watermark `POSTGRES/ERP.PRODUCTS` |
| `WM_STORE` | String | No | `1970-01-01 00:00:00` | Watermark `POSTGRES/ERP.STORES` |
| `WM_ORDER` | String | No | `1970-01-01 00:00:00` | Watermark `POSTGRES/ERP.ORDERS` |
| `WM_ORDER_LINE` | String | No | `1970-01-01 00:00:00` | Watermark `POSTGRES/ERP.ORDER_LINES` |
| `POS_FILE_PATTERN` | String/Path | No | `/nexus/data/pos/sales_pos_*.csv` | Archivo exacto o patrón para el Sequential File |
| `SKIP_POS` | Integer | No | `0` | `1` omite `JOB_LD_SALES_LEGACY` |
| `SKIP_PRUNE` | Integer | No | `0` | `1` omite `JOB_UTL_PRUNE_STAGING` |
| `ERROR_MESSAGE` | String | No | `JSQ_NEXUS_DAILY failed` | Mensaje para `JOB_UTL_FAIL_RUN` |

Convenciones:

- `RUN_MODE` se normaliza a mayúsculas en el wrapper; el SQL compara `'FULL'`/`'INCREMENTAL'`.
- Los watermarks se pasan como texto `YYYY-MM-DD HH24:MI:SS` y se convierten en MySQL con `STR_TO_DATE` y en PostgreSQL con `TO_TIMESTAMP`.
- Si un watermark llega vacío, el wrapper lo reemplaza por `1970-01-01 00:00:00` y avisa: el job hará extracción completa de esa entidad, no incremental.
- El wrapper valida `RUN_ID > 0`, `RUN_MODE ∈ {FULL, INCREMENTAL}`, `RUN_DATE` real y watermarks con formato. DataStage también valida en `JOB_UTL_PREFLIGHT`.

### 5.1 Quién crea `RUN_ID`

`JSQ_NEXUS_DAILY` **no crea** la fila `NEXUS_CTL.ETL_RUN`; la recibe ya creada. Esto mantiene el mismo contrato que Bash y evita que DataStage invente identificadores. Antes de ejecutar:

```sql
-- Ejecutar con SQL*Plus y autenticación externa/wallet, sin password en el comando.
SET HEADING OFF FEEDBACK OFF
SELECT NEXUS_CTL.PKG_ETL_AUDIT.START_RUN(
         'NEXUS_DAILY',
         'FULL',              -- o 'INCREMENTAL'
         'datastage-manual',
         'ds-engine-01',
         '0',
         '') 
  FROM DUAL;
EXIT
```

Tome el número devuelto y pásalo como `RUN_ID`. El wrapper `dsjob_run_nexus.sh` no se conecta a Oracle ni crea la corrida: solo valida y ejecuta DataStage. Si prefiere que el scheduler cree la corrida, use la API/Job del scheduler con el mismo `START_RUN`.

## 6. Construcción e importación

No se entrega un `.dsx`/XML escrito a mano: un export de DataStage que no fue compilado por el engine no es un artefacto confiable y no se puede presentar como “importable” sin probarlo. Lo que se entrega es la especificación exacta para construirlo en Designer y el procedimiento para exportarlo después de compilarlo.

### 6.1 Crear el proyecto y las conexiones

1. Cree el proyecto `NEXUS_DS` en el dominio (o use el nombre que exija su organización; el script acepta `DS_PROJECT`).
2. Cree las conexiones:
   - `CONN_ORACLE_NEXUS`: Oracle Connector, usuario `NEXUS_DS`, servicio `FREEPDB1` (o TNS alias). Guarde la password en el connection object, no en las specs.
   - `CONN_MYSQL_CRM`: ODBC Connector/DSN `NEXUS_CRM` (base `crm`, usuario de solo lectura).
   - `CONN_POSTGRES_ERP`: ODBC Connector/DSN `NEXUS_ERP` (base `erp`, esquema `erp`, usuario de solo lectura).
   - Si usa conectores nativos MySQL/PostgreSQL, cree las conexiones equivalentes y mantenga los mismos nombres lógicos en las specs.
3. Importe las definiciones de tabla desde Oracle/MySQL/PostgreSQL o créelas a mano con los nombres y tipos de la sección 4. Para el staging, el destino debe tener exactamente las columnas listadas; `LOADED_AT` no se mapea.

### 6.2 Crear el parameter set

1. En Designer, cree `PS_NEXUS_DAILY` con los parámetros de la sección 5.
2. Use `RUN_ID=0`, `RUN_DATE=1970-01-01` como centinelas inválidos: el preflight los rechaza y nadie ejecuta por accidente con valores de ejemplo.
3. Agregue el parameter set a `JSQ_NEXUS_DAILY` y a cada job. En las actividades de la secuencia, mapee explícitamente cada parámetro; no confíe en que el hijo herede el set.

### 6.3 Construir los jobs

Siga el `.md` de cada job en `job-specs/`. Convenciones de nombres:

- `ODB_SRC_*` / `ORA_SRC_*` / `SEQ_SRC_*`: orígenes.
- `TRF_*`: Transformer paralelo.
- `ORA_TGT_*`: Oracle Connector target.
- `ORA_CALL_*`: Oracle Connector en modo PL/SQL para llamar paquetes.
- `GEN_*`: Row Generator.
- `LKP_*`: Lookup (solo variantes nativas).
- `SEQ_REJ_*`: archivo de rechazos (si se usa).

Compile cada job (`F9`/Compile) y confirme `Compilation successful` antes de continuar. Un job que no compila no es evidencia.

### 6.4 Importar un export existente

Si su organización ya tiene un export `.dsx`/`.isx` de estos jobs:

- Use `dsimport` (DSX) o `istool import` (ISX) con un **authfile**, nunca con `-p`/password en la línea de comandos.
- Ajuste las conexiones (`CONN_*`), el parameter set y los paths POS del entorno destino; los nombres lógicos se mantienen.
- Compile todos los jobs después del import. Un import sin compilación no demuestra que el job sea ejecutable.
- Verifique que las versiones de los conectores y drivers del destino sean compatibles. No importe un job construido con un connector que el destino no tiene.

### 6.5 Exportar la evidencia

Después de compilar y ejecutar, exporte:

- DSX/XML por job desde Designer (`Export`), o
- ISX del proyecto con `istool export` y authfile, o
- XML con `dsexport /XML /JOB=<job>` desde un cliente Windows, si su instalación lo soporta.

Guarde el export en `evidence/datastage/` y calcule su hash. No edite el XML para “mejorarlo”: si cambia, debe volver a compilar y ejecutar.

## 7. Ejecución

```bash
# 1. Cree el ETL_RUN y obtenga RUN_ID (sección 5.1).
# 2. Exporte las variables de conexión de dsjob (sin passwords en el script).
export DS_PROJECT="NEXUS_DS"
export DS_DOMAIN="iis-host:9445"
export DS_SERVER="ds-engine-01"
export DS_AUTHFILE="$HOME/.dsjob/nexus.auth"

# 3. Ensaye sin ejecutar.
datastage/scripts/dsjob_run_nexus.sh \
  --run-id 42 --mode FULL --run-date 2026-12-12 --dry-run

# 4. Ejecute.
datastage/scripts/dsjob_run_nexus.sh \
  --run-id 42 --mode FULL --run-date 2026-12-12
```

Para incremental, pase los watermarks leídos de `NEXUS_CTL.VW_WATERMARKS`:

```bash
datastage/scripts/dsjob_run_nexus.sh \
  --run-id 43 --mode INCREMENTAL --run-date 2026-12-12 \
  --wm-crm "2026-12-11 23:59:59" \
  --wm-product "2026-12-11 23:59:59" \
  --wm-store "2026-12-11 23:59:59" \
  --wm-order "2026-12-11 23:59:59" \
  --wm-order-line "2026-12-11 23:59:59"
```

El script no lee `.env` ni credenciales; usa `DS_*` del entorno y un authfile. Ver `scripts/README.md` para todas las opciones, códigos de salida y lectura de logs.

## 8. Full, incremental e idempotencia

### 8.1 Full

- `RUN_MODE=FULL`: las consultas ignoran los watermarks y extraen todos los maestros/pedidos.
- `JOB_UTL_PRUNE_STAGING` trunca staging al inicio (igual que Bash), salvo `SKIP_PRUNE=1`.
- Las dimensiones SCD2 solo crean versión si cambió el hash; los hechos se actualizan por `(SOURCE_SYSTEM, SOURCE_DOC_ID)`.
- POS: `POS_FILE_PATTERN` decide qué archivos entran. Si usa `sales_pos_*.csv`, DataStage cargará también el archivo de hoy; Bash full solo carga hasta ayer. Para igualar Bash, pase un patrón/lista restringida a ayer o use `--pos-file-pattern` con el archivo/lote correcto.

### 8.2 Incremental

- `WM_CRM`, `WM_PRODUCT`, `WM_STORE`, `WM_ORDER`, `WM_ORDER_LINE` se comparan con `updated_at >= watermark`.
- El límite es inclusivo (`>=`), igual que Bash: la fila del watermark se reprocesa. Es seguro porque SCD2 compara hash y los hechos hacen MERGE.
- POS incremental usa el archivo exacto `sales_pos_<RUN_DATE>.csv`; si no existe, el job puede terminar con 0 filas (`Missing file mode = OK`) o el scheduler debe pasar `SKIP_POS=1`. Bash marca el paso como `SKIPPED`; DataStage no tiene ese estado, así que la diferencia se documenta en la evidencia.
- Los watermarks **solo** se actualizan después de que `JOB_UTL_RECONCILE` pasa. Si DQ crítica o reconciliación fallan, `JOB_UTL_UPDATE_WATERMARKS` no se ejecuta.

### 8.3 Idempotencia

- Cada target de staging ejecuta un `Before SQL`:
  ```sql
  DELETE FROM NEXUS_STG.S_<entidad> WHERE BATCH_RUN_ID = #RUN_ID#;
  ```
  antes de insertar. Reejecutar el mismo `RUN_ID` no duplica staging.
- Las dimensiones/hechos usan los paquetes `NEXUS_DW.PKG_DWH_LOAD`, que hacen MERGE/SCD2 y son idempotentes.
- `JOB_UTL_DQ_CHECKS` vuelve a calcular DQ_RESULT; `JOB_UTL_RECONCILE` vuelve a verificar. Reejecutar una corrida fallida con el mismo `RUN_ID` es el camino soportado; no invente un `RUN_ID` nuevo para “arreglar” una corrida.

## 9. SCD2: decisión de diseño

DataStage **no tiene un stage SCD2 universal**. Hay dos opciones reales:

### Opción recomendada: Oracle Connector en modo PL/SQL llamando al paquete

`JOB_DW_DIM_CUSTOMER_SCD2` y `JOB_DW_DIM_PRODUCT_SCD2` son jobs paralelos mínimos:

```text
Row Generator (1 fila) → Oracle Connector (Write mode = PL/SQL)
                         → NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_*
```

Ventajas:

- Reutiliza la lógica ya probada en Oracle: hash SHA-256 exacto, expiración `GREATEST(SRC_UPDATED_AT - 1s, VALID_FROM)`, `VERSION_NO`, una sola versión current.
- Mantiene una sola fuente de verdad para Bash, DataStage y ODI.
- Evita la carrera “insertar antes de expirar” que puede violar `UX_DIM_CUSTOMER_ONE_CURRENT`.
- La transacción y el `COMMIT` son los del paquete, no una combinación frágil de stages.

Trade-off:

- El job de DataStage es un orquestador, no un diagrama visual de la lógica SCD2. La lógica vive en PL/SQL y el linaje se explica en la spec, no en el canvas.
- Si la organización exige que la transformación esté en DataStage, use la variante nativa, que requiere más stages y pruebas.

### Variante nativa: Transformer + Oracle Connector

La variante se documenta en cada spec SCD2. En resumen:

1. `ORA_SRC_STG_*` lee staging y calcula `ROW_HASH` en SQL con la **misma** expresión `STANDARD_HASH` del paquete.
2. `LKP_DIM_*_CURRENT` lee la versión current por clave de negocio.
3. `TRF_SCD2_*` calcula `ACTION` (`NOOP`/`INSERT`/`EXPIRE_INSERT`), `VERSION_NO`, `VALID_FROM`, `VALID_TO`.
4. `ORA_TGT_EXPIRE` actualiza la versión anterior y `ORA_TGT_INSERT` inserta la nueva.

Problema real: si ambos targets corren en paralelo, el insert puede llegar antes del expire y violar el índice único de “una current”. Para evitarlo hay que:

- separar en dos jobs secuenciales (`..._EXPIRE` y `..._INSERT`), o
- hacer un único bloque PL/SQL por fila que expira e inserta atómicamente, o
- cargar a una tabla temporal y hacer un MERGE set-based.

Por eso la opción recomendada es el paquete. La variante nativa es válida para demostrar DataStage, pero es más costosa de construir y de certificar.

## 10. Errores, rechazos y transacciones

- **Staging:** `Fail on row errors = Yes`, `Record count = 0` (una transacción por target) y `Before SQL` de borrado por `RUN_ID`. Un error de tipo/nulidad falla el job; no se captura silenciosamente.
- **POS:** Sequential File con `Reject mode = Fail` (o `Save` a un archivo de rechazo para diagnóstico). Un archivo mal formado detiene el job; el `dsjob -logdetail` identifica archivo/fila. La validación de fecha/nombre y el rechazo de filas inválidas se complementa con `JOB_UTL_DQ_CHECKS`.
- **DQ:** `NEXUS_STG.PKG_DQ.RUN_ALL(RUN_ID)` devuelve el número de reglas CRITICAL fallidas. Si es > 0, `JOB_UTL_DQ_CHECKS` registra el error, cierra el paso como `FAILED` y lanza `RAISE_APPLICATION_ERROR`; la secuencia aborta.
- **Reconciliación:** `JOB_UTL_RECONCILE` replica `sql/oracle/verify/90_verify_run.sql`: DQ crítica, una current por clave, `VALID_FROM <= VALID_TO`, `PRODUCT_KEY/STORE_KEY != -1`, montos y conteos por fuente. Si falla, no se actualizan watermarks.
- **Paquetes:** si `PKG_DWH_LOAD` lanza una excepción, el job falla y el paso queda `FAILED`; el `COMMIT` del paquete puede haber ocurrido antes de una falla posterior de auditoría. Reejecutar es seguro por MERGE/SCD2.
- **Secuencia:** cada Job Activity aborta la secuencia al fallar; el manejador de excepción ejecuta `JOB_UTL_FAIL_RUN`, que cierra pasos `RUNNING` y marca `ETL_RUN='FAILED'`.
- **Director:** `dsjob -jobinfo`, `-logsum` y `-logdetail` son la fuente primaria de diagnóstico. `NEXUS_CTL` es la fuente de negocio/reconciliación.

## 11. Diferencias con la implementación Bash

| Tema | Bash (ruta local) | DataStage (esta carpeta) |
|---|---|---|
| Extracción | `mysql`/`psql`/`COPY` a archivos pipe-delimited en `data/landing/` | Conectores leen MySQL/PostgreSQL y escriben staging directamente |
| Carga staging | External tables `EXT_*` + `PKG_STG_LOAD` con casts | Oracle Connector inserta en `S_*`; los casts/normalización se hacen en el connector/Transformer |
| POS | `awk` valida 9 campos, fecha y montos; luego `LOAD_POS` | Sequential File + rechazo/fallo; DQ de POS sigue aplicando |
| Archivos | `REGISTER_FILE` con sha256, archivo en `data/archive/<RUN_ID>` | No implementado en los jobs; lo hace el scheduler/wrapper o un paso Shell. Es un gap consciente |
| Auditoría por paso | 20 pasos en `ETL_STEP` con traps | Director por job; paquetes/DQ/reconciliación/watermarks escriben `ETL_STEP`; staging se audita en Director y en `DQ_RESULT` de reconciliación |
| Watermarks | El orquestador los lee de Oracle y los pasa a la extracción | El wrapper/scheduler los lee y los pasa como `WM_*`; la secuencia no consulta Oracle para decidir |
| Full POS | Solo archivos ≤ ayer | El patrón decide; si usa `*`, puede incluir hoy. Restrinja el patrón para igualar Bash |
| SCD2 | `PKG_DWH_LOAD` | Igual: el job llama al paquete (recomendado). Variante nativa documentada |
| Fallos | `trap ERR/INT/TERM`, exit 1/2/3 | Job Activity abort + `JOB_UTL_FAIL_RUN`; `dsjob` exit code + estado en Director |
| Paralelismo | Secuencial (salvo procesos externos) | Parallel engine; los 4 flujos ERP y los jobs de la secuencia pueden paralelizar por partición |
| Dependencias | Docker + Oracle + MySQL + PostgreSQL | Information Server + conectores + Oracle/MySQL/PostgreSQL + licencias |
| Credenciales | `.env` local | Connection objects/authfile; el script no maneja passwords |

## 12. Limitaciones y riesgos conocidos

1. **No ejecutado:** no hay evidencia de ejecución en este repo. Cualquier afirmación de “funciona” debe sustentarse con el checklist.
2. **Oracle 23ai + DataStage 11.7:** la certificación del Oracle Connector/cliente para 23ai depende del fix pack. Probar en el entorno licenciado; si falla, usar ODBC con driver certificado o un cliente Oracle soportado.
3. **MySQL 8.4/PostgreSQL 16:** los conectores nativos pueden no estar certificados para esas versiones exactas. ODBC con drivers certificados es la alternativa documentada.
4. **SCD2 nativo:** la carrera expire/insert es real; por eso se recomienda el paquete. No se promete que un job de dos targets paralelos sea seguro sin secuenciación.
5. **Auditoría de staging:** no se crean filas `ETL_STEP` por cada extracción/staging; se usan Director y el resumen de `JOB_UTL_RECONCILE`. Si el dashboard exige los 20 pasos, agregue un job de auditoría o ejecute el wrapper Bash para esa parte.
6. **Archivos/registro:** `FILE_REGISTRY`, sha256 y archivo de POS no están en los jobs. Son responsabilidad del scheduler/wrapper; documente el gap.
7. **Paths:** `/nexus/data/pos` es un ejemplo. En el engine, use un path compartido real y consistente en todos los nodos.
8. **Concurrencia:** `JOB_UTL_PRUNE_STAGING` trunca todas las tablas de staging. No ejecute dos instancias de la secuencia en paralelo; use una cola/scheduler con exclusión mutua.
9. **Datos sintéticos:** los ejemplos y conteos del repo son de datos generados; no hay PII real.

## 13. Estado de verificación

**Diseñado y revisado estáticamente:**

- Contraste de cada columna/tipo contra `sql/oracle/setup/11_stg_ddl.sql`, `12_dw_ddl.sql`, `10_ctl_ddl.sql`.
- Contraste de la lógica SCD2/fact contra `sql/oracle/packages/22_pkg_dw_load.sql` y `24_pkg_stg_load.sql`.
- Contraste de DQ contra `sql/oracle/packages/21_pkg_dq.sql`.
- Contraste de auditoría/watermarks contra `20_pkg_etl_audit.sql`.
- Contraste de fuentes contra `docker/mysql/initdb/00_schema.sql`, `docker/postgres/initdb/00_schema.sql` y los archivos POS reales de `data/pos/`.
- `bash -n datastage/scripts/dsjob_run_nexus.sh` (sintaxis).
- Revisión de que el script no contiene credenciales ni usa `eval`.

**No ejecutado aquí:**

- Information Server/DataStage, Designer, Director, `dsjob`.
- Conexiones Oracle/MySQL/PostgreSQL desde el engine.
- Jobs, secuencia, paquetes, DQ y reconciliación contra una base real.
- Export XML/ISX, capturas, logs de Director o resultados de `NEXUS_CTL`.

**Cómo cerrar el gap:** seguir `evidence-checklist.md` en un entorno licenciado, guardar el export compilado, los logs de `dsjob`, las consultas Oracle y el manifiesto con hashes. Si un job falla, guardar el fallo y la corrección; también es evidencia válida.

## 14. Referencias técnicas

- IBM InfoSphere Information Server 11.7 · Sequential File stage (file patterns, file name column, reject/missing file): <https://www.ibm.com/docs/SSZJPZ_11.7.0/com.ibm.swg.im.iis.ds.parjob.dev.doc/topics/c_deeref_Sequential_File_Stage.html>
- IBM InfoSphere Information Server 11.7 · Oracle Connector (Select/PL/SQL, write modes, PL/SQL block): <https://www.ibm.com/docs/en/watsonx/wdi/saas?topic=datastage-oracle-database-connector>
- IBM InfoSphere Information Server 11.7 · Sequence job parameters: <https://www.ibm.com/docs/en/iis/11.7.0?topic=jobs-creating-parameters-in-your-sequence>
- IBM InfoSphere Information Server 11.7 · `dsjob`/`dsexport`/`dscmdexport`: <https://www.ibm.com/docs/SSZJPZ_11.7.0/com.ibm.swg.im.iis.ds.design.doc/topics/dscmdexportcommand.html>
- Documentación local: `docs/architecture.md`, `docs/data-model.md`, `docs/job-mapping.md`, `docs/evidence-checklist.md`, `docs/runbook.md`.
