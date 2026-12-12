# Mappings ODI de NEXUS

Este documento especifica los diez mappings de la capa ODI: seis de extracción/carga a staging y cuatro de data warehouse (estos últimos opcionales, usados sólo con `DW_LOAD_IMPL=ODI`). Cada apartado indica fuentes, filtros, joins, mapeo de columnas, KMs, manejo de nulos, rechazos y criterios de aceptación.

> **Estado:** diseño revisado estáticamente contra los DDL y paquetes reales de NEXUS. **No ejecutado en ODI.** Los nombres exactos de KMs y de algunas opciones cambian entre ODI 12c y 21c; verificar en `Designer > Projects > Knowledge Modules` de la instalación concreta.

---

## 0. Convenciones comunes

### 0.1 Variables

| Variable | Uso en mappings |
|---|---|
| `#RUN_ID` | `BATCH_RUN_ID`, `RUN_ID` del hecho, llamadas a paquetes |
| `#RUN_MODE` | `FULL` o `INCREMENTAL`; controla el filtro |
| `#RUN_DATE` | fecha POS `YYYY-MM-DD`; nombre de archivo y filtro |
| `#WM_CRM_CUSTOMERS` | watermark `MYSQL.CRM.CUSTOMERS` |
| `#WM_ERP_PRODUCTS` | watermark `POSTGRES.ERP.PRODUCTS` |
| `#WM_ERP_STORES` | watermark `POSTGRES.ERP.STORES` |
| `#WM_ERP_ORDERS` | watermark `POSTGRES.ERP.ORDERS` |
| `#WM_ERP_ORDER_LINES` | watermark `POSTGRES.ERP.ORDER_LINES` |
| `#WM_POS_SALES` | watermark `LEGACY_POS.POS.SALES` |
| `#POS_SOURCE_FILE` | nombre/etiqueta del archivo POS cargado (`SOURCE_FILE`) |
| `#DQ_CRITICAL` | salida de `PKG_DQ.RUN_ALL`; no se usa dentro de los mappings de staging |
| `#DW_LOAD_IMPL` | `PACKAGE` u `ODI`; selecciona la rama del load plan |

En ODI, `#VAR` es sustitución de variable. No usar `:#VAR` ni `$VAR` en este diseño.

### 0.2 Modos

- **FULL:** sin filtro de watermark; el staging se trunca antes (paso `PRUNE_STAGING`). Para POS, archivos con fecha `<= ayer`.
- **INCREMENTAL:** filtro `>= watermark`; para POS, archivo de `#RUN_DATE`.
- Todos los mappings de staging usan **merge** sobre la clave lógica para que un reintento no duplique. El truncado previo es una optimización, no la única protección.

### 0.3 Fechas y zonas horarias

- MySQL `DATETIME` y PostgreSQL `timestamp(0)` no llevan zona. El compose usa `America/Santiago`. Mantener esa zona en origen, agente y Oracle; documentar cualquier cambio.
- Convierte explícitamente: `CAST(... AS TIMESTAMP)` para columnas fecha/hora de MySQL/PostgreSQL y `TO_TIMESTAMP(...)`/`TO_DATE(...)` para campos de texto (POS, external tables). No confiar en el formato implícito del agente.
- El watermark se guarda como texto `YYYY-MM-DD HH24:MI:SS` (o `YYYY-MM-DD` para POS). Al comparar, usar exactamente ese formato.
- Las expresiones `STR_TO_DATE(...)` (MySQL) y `TIMESTAMP '...'` (PostgreSQL) de los filtros son **pushdown** al motor fuente. Si el LKM las evalúa en Oracle, reemplazarlas por `TO_DATE`/`TO_TIMESTAMP`; verificar el SQL generado en la simulación. No asumir que Oracle entiende sintaxis MySQL/PostgreSQL.
- Para las columnas de fecha/hora de MySQL/PostgreSQL se usa `CAST(... AS TIMESTAMP)` porque el driver JDBC entrega un tipo fecha/hora, no un string. Si un LKM intermedio las convierte a texto, usar `TO_TIMESTAMP(TO_CHAR(...),'YYYY-MM-DD HH24:MI:SS')`; el mapeo de la tabla es el caso directo.

### 0.4 KMs: matriz de referencia

| Mapeo | LKM propuesto | IKM propuesto | CKM |
|---|---|---|---|
| `MAP_CUSTOMER_CRM` | `LKM SQL to SQL (Built-In)` o `LKM SQL to Oracle` | `IKM Oracle Merge` | `CKM Oracle` |
| `MAP_PRODUCT_ERP` | `LKM SQL to SQL (Built-In)` o `LKM SQL to Oracle` | `IKM Oracle Merge` | `CKM Oracle` |
| `MAP_STORE_ERP` | `LKM SQL to SQL (Built-In)` o `LKM SQL to Oracle` | `IKM Oracle Merge` | `CKM Oracle` |
| `MAP_ORDER_ERP` | `LKM SQL to SQL (Built-In)` o `LKM SQL to Oracle` | `IKM Oracle Merge` | `CKM Oracle` |
| `MAP_ORDER_LINE_ERP` | `LKM SQL to SQL (Built-In)` o `LKM SQL to Oracle` | `IKM Oracle Merge` | `CKM Oracle` |
| `MAP_POS_SALES` | `LKM File to Oracle (SQLLDR)` si hay `sqlldr`; si no, `LKM File to Oracle (EXTERNAL TABLE)` o `LKM File to SQL` | `IKM Oracle Merge` | `CKM Oracle` |
| `MAP_DIM_CUSTOMER_SCD2` | `LKM Oracle to Oracle` o `LKM SQL to SQL (Built-In)` | `IKM Oracle Slowly Changing Dimension` (o `IKM Oracle Merge` en el patrón de dos pasos) | `CKM Oracle` |
| `MAP_DIM_PRODUCT_SCD2` | idem | idem | `CKM Oracle` |
| `MAP_DIM_STORE_SCD1` | idem | `IKM Oracle Merge` | `CKM Oracle` |
| `MAP_FACT_SALES` | idem | `IKM Oracle Merge` | `CKM Oracle` |

Notas:

- ODI no trae un LKM nativo "MySQL to Oracle" en todas las versiones; `LKM SQL to SQL (Built-In)` o `LKM SQL to Oracle` son las opciones habituales. Verificar la lista instalada.
- `IKM Oracle Incremental Update` es la alternativa a `IKM Oracle Merge` cuando la tabla tiene una PK/UK clara. En staging no hay PK física; se prefiere Merge con clave lógica. En `DIM_STORE`/`FCT_SALES`, Merge es suficiente y más explícito.
- `IKM Oracle Slowly Changing Dimension` puede requerir importación manual en ODI 12c; el XML suele estar en la instalación (`odi/sdk/xml-reference` o ruta equivalente). Si no está disponible, usar el patrón de dos pasos documentado en 7.1.
- `CKM Oracle` genera una tabla de error `E$<tabla>` en el work schema. El nombre exacto y las columnas `ODI_ERR_*` se confirman al generar el código; no hardcodearlos en SQL sin verificar.

### 0.5 Rechazos y CKM

Patrón recomendado:

1. En el mapping, activar `CKM Oracle` con "Static Control" y "Flow Control".
2. Si el CKM detecta un error, la fila va a `E$<target>` en el work schema (`NEXUS_ODI`).
3. Un procedimiento `PRC_PROMOTE_REJECTS` lee `E$<target>` y escribe en `NEXUS_STG.STG_REJECT`:
   - `RUN_ID = #RUN_ID`
   - `ENTITY` = `CUSTOMER`, `PRODUCT`, `STORE`, `ORDER`, `ORDER_LINE`, `POS_SALES`
   - `RULE_CODE` = `CKM_<ENTITY>_<TIPO>`
   - `SEVERITY` = `CRITICAL` si la fila no puede cargarse; `WARN` si se cargó con normalización
   - `SOURCE_KEY` = clave de negocio concatenada
   - `PAYLOAD` = mensaje `ODI_ERR_MESS` + columnas relevantes
4. Si el CKM está en "Flow Control" y la fila se rechaza, el mapping continúa; el load plan no debe llegar al hecho con críticos. La regla es: **crítico ⇒ abortar el run**, igual que `PKG_DQ.RUN_ALL` devuelve `critical > 0`.
5. Las reglas de negocio (email inválido, SKU desconocido, etc.) **no** se reimplementan en el CKM: las aplica `NEXUS_STG.PKG_DQ` después de staging. El CKM sólo valida estructura/tipos/nulos/claves.

Esto evita duplicar reglas y mantiene una única fuente de verdad para DQ.

---

## 1. `MAP_CUSTOMER_CRM` → `NEXUS_STG.S_CUSTOMER`

### 1.1 Fuente y destino

- Fuente: `NEXUS_CRM.CUSTOMERS` (`crm.customers`).
- Destino: `NEXUS_STG.S_CUSTOMER`.
- Grano: una fila por `customer_id` del batch.

### 1.2 Filtro

```sql
-- FULL
1 = 1

-- INCREMENTAL
UPDATED_AT >= STR_TO_DATE('#WM_CRM_CUSTOMERS', '%Y-%m-%d %H:%i:%s')
```

Si `#WM_CRM_CUSTOMERS` está vacío/NULL, el load plan debe comportarse como FULL para esa entidad (igual que el pipeline Bash: “no CRM watermark yet, extracting the full table”). Implementarlo con un Case step o con un filtro `COALESCE`; no dejar que un NULL silencioso cargue cero filas.

### 1.3 Joins

Ninguno.

### 1.4 Mapeo de columnas

| Destino | Expresión | Regla |
|---|---|---|
| `BATCH_RUN_ID` | `#RUN_ID` | numérico |
| `CUSTOMER_ID` | `CUSTOMER_ID` | validar `<= 999999999999`; rechazar overflow |
| `DOC_TYPE` | `TRIM(DOC_TYPE)` | no nulo/no vacío |
| `DOC_NUMBER` | `TRIM(DOC_NUMBER)` | no nulo/no vacío; unique de negocio |
| `FIRST_NAME` | `TRIM(FIRST_NAME)` | no nulo/no vacío |
| `LAST_NAME` | `TRIM(LAST_NAME)` | no nulo/no vacío |
| `EMAIL` | `TRIM(EMAIL)` | nullable; DQ valida formato |
| `PHONE` | `TRIM(PHONE)` | nullable |
| `CITY` | `TRIM(CITY)` | no nulo/no vacío |
| `REGION` | `TRIM(REGION)` | no nulo/no vacío |
| `SEGMENT` | `SEGMENT` | nullable en staging; `NVL(...,'RETAIL')` se aplica en DW |
| `SRC_CREATED_AT` | `CAST(CREATED_AT AS TIMESTAMP)` | no nulo |
| `SRC_UPDATED_AT` | `CAST(UPDATED_AT AS TIMESTAMP)` | no nulo |
| `LOADED_AT` | `SYSTIMESTAMP` | literal |

No truncar nombres a ciegas: si el origen excede el tamaño Oracle, el CKM debe rechazar la fila con un mensaje claro, no cortar el valor silenciosamente. Los tipos del seed caben (60/120/30), pero un cambio futuro puede no caber.

### 1.5 KMs y opciones

- LKM: `LKM SQL to SQL (Built-In)` o `LKM SQL to Oracle`; “Array fetch size” 500–1000.
- IKM: `IKM Oracle Merge`; clave de merge `BATCH_RUN_ID, CUSTOMER_ID`; target `S_CUSTOMER`.
- CKM: `CKM Oracle`; comprobar NOT NULL y longitudes; flow control a `E$_S_CUSTOMER`.
- Si se usa `IKM Oracle Incremental Update`, indicar la clave lógica; no dejar que ODI asuma la PK física (no existe).

### 1.6 Nulos y validaciones

- `EMAIL`/`PHONE` pueden ser NULL; no rechazar por eso.
- `SEGMENT` puede ser NULL; DQ `CRM_CUSTOMER_MISSING_SEGMENT` lo reporta como WARN y el DW aplica `RETAIL`.
- `DOC_NUMBER` duplicado en el batch es CRITICAL (`CRM_CUSTOMER_DUPLICATE_DOC`); el mapping no lo corrige.
- `CUSTOMER_ID` duplicado en el batch: la clave lógica del staging se rompería. Añadir un chequeo de unicidad o confiar en la PK del origen MySQL (no debería ocurrir). Si ocurre por un cambio de esquema, rechazar.
- No convertir a mayúsculas en staging: el paquete DW aplica `UPPER(TRIM(...))` para el hash. Si ODI cambia el valor, el hash no coincidirá con el paquete.

### 1.7 Criterios de aceptación

- [ ] Full: `COUNT(*) = 250` (seed actual) y `COUNT(DISTINCT CUSTOMER_ID) = 250`.
- [ ] `COUNT(*) = COUNT(DISTINCT CUSTOMER_ID)` en el batch.
- [ ] `DOC_NUMBER` no se repite (o DQ lo detecta como CRITICAL).
- [ ] Todos los `BATCH_RUN_ID = #RUN_ID`.
- [ ] `SRC_CREATED_AT`/`SRC_UPDATED_AT` no nulos y con formato correcto.
- [ ] Re-ejecutar el mapping con el mismo `#RUN_ID` no duplica filas.
- [ ] Una fila con `EMAIL` inválido se carga y DQ la marca WARN (no se rechaza en el mapping).
- [ ] Una fila con `DOC_NUMBER` nulo se rechaza en CKM, no llega a staging.

---

## 2. `MAP_PRODUCT_ERP` → `NEXUS_STG.S_PRODUCT`

### 2.1 Fuente y destino

- Fuente: `NEXUS_ERP.PRODUCTS` (`erp.products`).
- Destino: `NEXUS_STG.S_PRODUCT`.

### 2.2 Filtro

```sql
-- FULL
1 = 1
-- INCREMENTAL
UPDATED_AT >= TIMESTAMP '#WM_ERP_PRODUCTS'
```

### 2.3 Joins

Ninguno.

### 2.4 Mapeo de columnas

| Destino | Expresión | Regla |
|---|---|---|
| `BATCH_RUN_ID` | `#RUN_ID` | |
| `PRODUCT_ID` | `PRODUCT_ID` | `<= 999999999999` |
| `SKU` | `TRIM(SKU)` | no nulo; unique de negocio |
| `PRODUCT_NAME` | `TRIM(PRODUCT_NAME)` | no nulo |
| `CATEGORY` | `TRIM(CATEGORY)` | no nulo |
| `BRAND` | `TRIM(BRAND)` | nullable |
| `UNIT_PRICE` | `UNIT_PRICE` | `NUMBER(12,2)`; DQ crítica si `<0` |
| `UNIT_COST` | `UNIT_COST` | `NUMBER(12,2)`; DQ crítica si `<0` |
| `IS_ACTIVE` | `CASE WHEN IS_ACTIVE THEN 'Y' ELSE 'N' END` | `CHAR(1)` |
| `SRC_CREATED_AT` | `CAST(CREATED_AT AS TIMESTAMP)` | |
| `SRC_UPDATED_AT` | `CAST(UPDATED_AT AS TIMESTAMP)` | |
| `LOADED_AT` | `SYSTIMESTAMP` | |

### 2.5 KMs

- LKM `LKM SQL to SQL (Built-In)` / `LKM SQL to Oracle`.
- IKM `IKM Oracle Merge`, clave `BATCH_RUN_ID, PRODUCT_ID`.
- CKM `CKM Oracle`; NOT NULL, longitudes, `IS_ACTIVE IN ('Y','N')`.

### 2.6 Nulos y validaciones

- `BRAND` nullable.
- Precio/costo negativo: no corregir en el mapping; DQ `ERP_PRODUCT_NEGATIVE_PRICE` es CRITICAL y aborta antes del DW.
- `SKU` duplicado: el unique del origen lo impide; si se detecta en staging, rechazar.
- `IS_ACTIVE` booleano: convertir explícitamente; no usar `1/0` a ciegas. Si el LKM empuja la expresión a PostgreSQL, `CASE WHEN IS_ACTIVE THEN 'Y' ELSE 'N' END` funciona; si ODI la evalúa en Oracle después de convertir el booleano a `NUMBER(1)`, usar `CASE WHEN IS_ACTIVE = 1 THEN 'Y' ELSE 'N' END`. Revisar el SQL generado en la simulación antes de ejecutar.

### 2.7 Criterios de aceptación

- [ ] Full: 800 filas, 800 `PRODUCT_ID` distintos, 800 `SKU` distintos.
- [ ] Ningún `UNIT_PRICE`/`UNIT_COST` negativo (o DQ crítica detecta).
- [ ] `IS_ACTIVE` sólo `Y/N`.
- [ ] Re-ejecución idempotente.
- [ ] El hash posterior del DW coincide con el del paquete para una muestra.

---

## 3. `MAP_STORE_ERP` → `NEXUS_STG.S_STORE`

### 3.1 Fuente y destino

- Fuente: `NEXUS_ERP.STORES` (`erp.stores`).
- Destino: `NEXUS_STG.S_STORE`.

### 3.2 Filtro

```sql
-- FULL
1 = 1
-- INCREMENTAL
UPDATED_AT >= TIMESTAMP '#WM_ERP_STORES'
```

### 3.3 Joins

Ninguno.

### 3.4 Mapeo de columnas

| Destino | Expresión |
|---|---|
| `BATCH_RUN_ID` | `#RUN_ID` |
| `STORE_ID` | `STORE_ID` |
| `STORE_CODE` | `TRIM(STORE_CODE)` |
| `STORE_NAME` | `TRIM(STORE_NAME)` |
| `CITY` | `TRIM(CITY)` |
| `REGION` | `TRIM(REGION)` |
| `CHANNEL` | `TRIM(CHANNEL)` |
| `SRC_CREATED_AT` | `CAST(CREATED_AT AS TIMESTAMP)` |
| `SRC_UPDATED_AT` | `CAST(UPDATED_AT AS TIMESTAMP)` |
| `LOADED_AT` | `SYSTIMESTAMP` |

### 3.5 KMs

- IKM `IKM Oracle Merge`, clave `BATCH_RUN_ID, STORE_ID`.
- CKM `CKM Oracle`; NOT NULL, `STORE_CODE` longitud 10.

### 3.6 Nulos y validaciones

- Ningún campo es nullable en el origen.
- `STORE_CODE` único; si cambia, el merge por `STORE_ID` actualiza el código y podría chocar con el unique del DW. DQ/verify lo detectará como fallo de constraint; documentarlo.
- No se borran tiendas ausentes; el paquete tampoco lo hace.

### 3.7 Criterios de aceptación

- [ ] Full: 40 filas, 40 `STORE_ID`, 40 `STORE_CODE`.
- [ ] `STORE_CODE` con formato `ST###`.
- [ ] Re-ejecución idempotente.
- [ ] `DIM_STORE` posterior tiene 40 + unknown y no duplica `STORE_ID`.

---

## 4. `MAP_ORDER_ERP` → `NEXUS_STG.S_ORDER`

### 4.1 Fuente y destino

- Fuente: `NEXUS_ERP.ORDERS` (`erp.orders`) **join** `NEXUS_ERP.STORES` (`erp.stores`).
- Destino: `NEXUS_STG.S_ORDER`.
- Grano: una fila por `order_id`.

### 4.2 Filtro y join

```sql
-- FULL
FROM erp.orders o
JOIN erp.stores s ON s.store_id = o.store_id
WHERE 1 = 1

-- INCREMENTAL: pedidos cambiados o pedidos con alguna línea cambiada
FROM erp.orders o
JOIN erp.stores s ON s.store_id = o.store_id
WHERE o.updated_at >= TIMESTAMP '#WM_ERP_ORDERS'
   OR EXISTS (
        SELECT 1
          FROM erp.order_lines l
         WHERE l.order_id = o.order_id
           AND l.updated_at >= TIMESTAMP '#WM_ERP_ORDER_LINES'
      )
```

La segunda condición es necesaria porque el hecho necesita la cabecera (`ORDER_TS`, `STATUS`, `CURRENCY`, `STORE_CODE`) aunque sólo haya cambiado una línea. El pipeline Bash actual hace esta extracción bidireccional; ODI debe replicarla. Si `#WM_ERP_ORDER_LINES` es NULL, la condición `>= NULL` no filtra y el load plan debe tratar la entidad como full.

El join es obligatorio para obtener `STORE_CODE`; `S_ORDER` no tiene `STORE_ID`. La FK de PostgreSQL garantiza que la tienda existe, pero el join puede fallar si se carga un pedido antes que la tienda en un escenario de datos inconsistente; el CKM lo rechaza.

### 4.3 Mapeo de columnas

| Destino | Expresión | Regla |
|---|---|---|
| `BATCH_RUN_ID` | `#RUN_ID` | |
| `ORDER_ID` | `o.ORDER_ID` | `NUMBER(14)` |
| `CUSTOMER_ID` | `o.CUSTOMER_ID` | `NUMBER(12)`; si excede, rechazar |
| `STORE_CODE` | `s.STORE_CODE` | no nulo |
| `ORDER_TS` | `CAST(o.ORDER_TS AS TIMESTAMP)` | no nulo |
| `STATUS` | `UPPER(TRIM(o.STATUS))` | `PAID/PENDING/CANCELLED`; no filtrar en staging |
| `CURRENCY` | `UPPER(TRIM(o.CURRENCY))` | 3 letras |
| `GROSS_AMOUNT` | `o.GROSS_AMOUNT` | |
| `DISCOUNT_AMOUNT` | `o.DISCOUNT_AMOUNT` | |
| `NET_AMOUNT` | `o.NET_AMOUNT` | |
| `SRC_CREATED_AT` | `CAST(o.CREATED_AT AS TIMESTAMP)` | |
| `SRC_UPDATED_AT` | `CAST(o.UPDATED_AT AS TIMESTAMP)` | |
| `LOADED_AT` | `SYSTIMESTAMP` | |

No filtrar `STATUS='PAID'` en staging: el pipeline guarda todos los estados y el hecho filtra `PAID`. Si se filtra aquí, se pierde la evidencia de pedidos pendientes/cancelados y la reconciliación cambiaría.

### 4.4 KMs

- LKM `LKM SQL to SQL (Built-In)` / `LKM SQL to Oracle`.
- IKM `IKM Oracle Merge`, clave `BATCH_RUN_ID, ORDER_ID`.
- CKM `CKM Oracle`; NOT NULL, `STATUS` en la lista, `CURRENCY` longitud 3.

### 4.5 Nulos y validaciones

- `STATUS` fuera de la lista: el CHECK de PostgreSQL lo impide en origen; si ocurre por cambio de esquema, rechazar.
- `CURRENCY` distinta de 3 letras: rechazar.
- `ORDER_TS` fuera del rango de `DIM_DATE` (2015–2035): el hecho fallará la FK. Detectarlo en verificación y extender `DIM_DATE` o rechazar; no ignorar.
- `CUSTOMER_ID` inexistente: DQ `ERP_ORDER_ORPHAN_CUSTOMER` es WARN; el hecho usa `CUSTOMER_KEY=-1`. No es un rechazo.
- `STORE_CODE` inexistente: la FK de origen lo impide; si ocurre, el CKM rechaza.

### 4.6 Criterios de aceptación

- [ ] Full: 4.000 filas y 4.000 `ORDER_ID` distintos.
- [ ] `STATUS` sólo `PAID/PENDING/CANCELLED`.
- [ ] `CURRENCY` de 3 caracteres.
- [ ] `STORE_CODE` no nulo y presente en `S_STORE` del mismo batch o en `DIM_STORE`.
- [ ] Re-ejecución idempotente.
- [ ] Reconciliación: pedidos `PAID` con líneas en el batch son los que llegan al hecho.

---

## 5. `MAP_ORDER_LINE_ERP` → `NEXUS_STG.S_ORDER_LINE`

### 5.1 Fuente y destino

- Fuente: `NEXUS_ERP.ORDER_LINES` (`erp.order_lines`), con `EXISTS` sobre `erp.orders` para la mejora incremental.
- Destino: `NEXUS_STG.S_ORDER_LINE`.
- Grano: una fila por `order_line_id`.

### 5.2 Filtro

```sql
-- FULL
1 = 1

-- INCREMENTAL (mejorado)
(
  l.updated_at >= TIMESTAMP '#WM_ERP_ORDER_LINES'
  OR EXISTS (
       SELECT 1
         FROM erp.orders o
        WHERE o.order_id = l.order_id
          AND o.updated_at >= TIMESTAMP '#WM_ERP_ORDERS'
     )
)
```

La condición del padre evita perder líneas cuando el pedido cambia de estado sin que las líneas se actualicen. La dirección inversa (una línea cambiada trae su cabecera) se implementa en `MAP_ORDER_ERP`; ambas son necesarias para que el hecho vea el estado completo y son las que usa el pipeline Bash actual.

### 5.3 Joins

- `EXISTS erp.orders` para el filtro incremental. No se necesita join para columnas: `S_ORDER_LINE` sólo lleva ids y montos.
- No unir a `products`; la validación de producto huérfano la hace DQ.

### 5.4 Mapeo de columnas

| Destino | Expresión |
|---|---|
| `BATCH_RUN_ID` | `#RUN_ID` |
| `ORDER_LINE_ID` | `l.ORDER_LINE_ID` |
| `ORDER_ID` | `l.ORDER_ID` |
| `PRODUCT_ID` | `l.PRODUCT_ID` |
| `QUANTITY` | `l.QUANTITY` |
| `UNIT_PRICE` | `l.UNIT_PRICE` |
| `DISCOUNT_AMOUNT` | `l.DISCOUNT_AMOUNT` |
| `LINE_NET` | `l.LINE_NET` |
| `SRC_UPDATED_AT` | `CAST(l.UPDATED_AT AS TIMESTAMP)` |
| `LOADED_AT` | `SYSTIMESTAMP` |

No existe `SRC_CREATED_AT` en esta tabla; no mapearla.

### 5.5 KMs

- IKM `IKM Oracle Merge`, clave `BATCH_RUN_ID, ORDER_LINE_ID`.
- CKM `CKM Oracle`; NOT NULL, `QUANTITY > 0` (si se define como check lógico), longitudes.

### 5.6 Nulos y validaciones

- `QUANTITY <= 0`: el CHECK de PostgreSQL lo impide; si ocurre, rechazar.
- `ORDER_ID` sin cabecera en el batch: DQ `ERP_ORDER_LINE_ORPHAN_ORDER` es CRITICAL. El mapping no lo corrige.
- `PRODUCT_ID` sin producto en staging ni DW corriente: DQ `ERP_ORDER_LINE_ORPHAN_PRODUCT` es CRITICAL.
- `LINE_NET` no se recalcula en staging; el paquete usa `LINE_NET` como neto. No “corregir” a `UNIT_PRICE*QUANTITY - DISCOUNT` sin cambiar el paquete y la reconciliación.

### 5.7 Criterios de aceptación

- [ ] Full: 12.058 filas y 12.058 `ORDER_LINE_ID` distintos.
- [ ] `QUANTITY > 0`.
- [ ] `ORDER_ID` presente en `S_ORDER` del batch o DQ crítica.
- [ ] `PRODUCT_ID` presente en `S_PRODUCT` del batch o en `DIM_PRODUCT` corriente, o DQ crítica.
- [ ] Re-ejecución idempotente.
- [ ] La suma `LINE_NET` por pedido `PAID` coincide con la del hecho ERP.

---

## 6. `MAP_POS_SALES` → `NEXUS_STG.S_POS_SALES`

### 6.1 Fuente y destino

- Fuente: archivo POS `sales_pos_YYYY-MM-DD.csv` (o copia preparada `pos_sales_YYYY-MM-DD.dat`).
- Destino: `NEXUS_STG.S_POS_SALES`.
- Grano: una fila por `SALE_DATE + STORE_CODE + SKU` (agregado diario por tienda/SKU).

### 6.2 Selección de archivo

| Modo | Archivo |
|---|---|
| FULL | todos los `sales_pos_*.csv` con fecha `<= ayer`; concatenar en un archivo de trabajo |
| INCREMENTAL | `sales_pos_#RUN_DATE.csv` |

Reglas de `scripts/steps.sh` que se deben replicar:

- Validar que cada línea tenga 9 campos.
- Validar que la fecha del archivo coincida con la fecha de cada fila.
- `STORE_CODE`/`SKU` no vacíos.
- `QUANTITY`, `TXN_COUNT` enteros; montos numéricos; `CURRENCY` 3 letras mayúsculas.
- Si no hay archivo en incremental y `RUN_DATE` no fue explícito: `POS_AVAILABLE=N`, paso SKIP.
- Si no hay archivo y `RUN_DATE` fue explícito: error.
- Si hay archivo pero está vacío: SKIP.

El load plan debe hacer esta preparación/validación antes del mapping; el mapping no debe intentar leer un archivo inexistente.

### 6.3 Mapeo de columnas

Leer los 9 campos como texto:

| Destino | Expresión | Regla |
|---|---|---|
| `BATCH_RUN_ID` | `#RUN_ID` | |
| `SALE_DATE` | `TO_DATE(SALE_DATE_STR,'YYYY-MM-DD')` | no nulo; no futuro (DQ) |
| `STORE_CODE` | `TRIM(STORE_CODE)` | no vacío |
| `SKU` | `TRIM(SKU)` | no vacío |
| `QUANTITY` | `TO_NUMBER(QUANTITY_STR)` | entero; DQ no positivo |
| `GROSS_AMOUNT` | `TO_NUMBER(GROSS_AMOUNT_STR)` | |
| `DISCOUNT_AMOUNT` | `TO_NUMBER(DISCOUNT_AMOUNT_STR)` | |
| `NET_AMOUNT` | `TO_NUMBER(NET_AMOUNT_STR)` | DQ `net <> gross - discount` (>0.05) |
| `CURRENCY` | `UPPER(TRIM(CURRENCY))` | 3 letras |
| `TXN_COUNT` | `TO_NUMBER(TXN_COUNT_STR)` | entero |
| `SOURCE_FILE` | `'#POS_SOURCE_FILE'` | nombre del archivo o etiqueta; longitud <=255 |
| `LOADED_AT` | `SYSTIMESTAMP` | |

Si el archivo se llama `sales_pos_2026-12-11.csv`, `SOURCE_FILE` debe ser ese nombre (o `pos_sales.dat` si se concatenaron varios, igual que `POS_SOURCE_LABEL` en Bash). No inventar una ruta absoluta. El load plan debe setear `#POS_SOURCE_FILE` en `SCEN_POS_PREP`.

### 6.4 KMs

- LKM:
  - `LKM File to Oracle (SQLLDR)` si el agente tiene cliente Oracle/`sqlldr` y se configuró el `sqlldr` path. Es la opción de mayor rendimiento para 33k filas.
  - `LKM File to Oracle (EXTERNAL TABLE)` si se prefiere external table (requiere directorio Oracle y acceso del servidor DB al archivo; en este proyecto el archivo suele estar en el host del agente, no en el DB).
  - `LKM File to SQL` como alternativa JDBC pura.
- IKM `IKM Oracle Merge`, clave `BATCH_RUN_ID, SALE_DATE, STORE_CODE, SKU`.
- CKM `CKM Oracle`; NOT NULL, longitudes, `CURRENCY` 3.

La elección exacta depende de la topología: si el archivo está en el host del agente y el agente no tiene `sqlldr`, usar `LKM File to SQL`; si se usa external table, el archivo debe estar en un directorio visible por Oracle, no en el filesystem del agente.

### 6.5 Nulos y validaciones

- Los 9 campos son obligatorios; un campo vacío debe rechazarse antes de `TO_NUMBER`/`TO_DATE` para no abortar la sesión con un error genérico.
- `CURRENCY` se normaliza a mayúsculas; el seed ya viene `CLP`.
- `SALE_DATE > TRUNC(SYSDATE)` es WARN y se quarantinea en DQ; no se corrige en el mapping.
- `QUANTITY <= 0`, `NET_AMOUNT < 0`, `ABS(NET - (GROSS - DISCOUNT)) > 0.05`: WARN y quarantineo en DQ. El mapping las carga; DQ las borra y las registra en `STG_REJECT`.
- `SKU`/`STORE_CODE` desconocidos: WARN y quarantineo en DQ; el mapping las carga para que DQ las evalúe.
- Duplicados `SALE_DATE+STORE_CODE+SKU` en el batch: CRITICAL; DQ aborta. El merge no debe usarse para “esconder” duplicados.

### 6.6 Registro y archivo

Antes o después del mapping:

1. Calcular `SHA256`, tamaño y filas del archivo.
2. `NEXUS_CTL.PKG_ETL_AUDIT.REGISTER_FILE(#RUN_ID, 'LEGACY_POS', '<archivo>', 'IN', '<sha>', <size>, <rows>, 'NEW')`.
3. Tras la carga, `UPDATE_FILE_STATUS(<file_id>,'LOADED')` y `ARCHIVED`.
4. Archivar el archivo en `data/archive/#RUN_ID/` y escribir `manifest.txt` con hashes.

El pipeline Bash registra tanto el archivo concatenado como los archivos POS individuales; ODI puede registrar el archivo preparado y, si se concatenaron varios, una fila por archivo original. Mantener la misma semántica de `FILE_REGISTRY`.

### 6.7 Criterios de aceptación

- [ ] El archivo seleccionado coincide con `#RUN_DATE` (incremental) o con el corte `<= ayer` (full).
- [ ] 9 campos por línea; 0 líneas inválidas.
- [ ] `COUNT(*)` de staging = filas válidas del archivo.
- [ ] `SUM(NET_AMOUNT)` de staging = suma del archivo (antes de quarantineo DQ).
- [ ] Duplicados de clave de negocio = 0, o DQ crítica.
- [ ] `FILE_REGISTRY` tiene el SHA256 correcto y estado `LOADED/ARCHIVED`.
- [ ] Re-ejecución con el mismo archivo no duplica (merge por clave lógica).

---

## 7. `MAP_DIM_CUSTOMER_SCD2` → `NEXUS_DW.DIM_CUSTOMER`

> **Modo:** sólo con `DW_LOAD_IMPL=ODI`. Por defecto, `LOAD_NEXUS_DAILY` llama a `NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_CUSTOMER(#RUN_ID)` y este mapping no se ejecuta.

### 7.1 Fuente y destino

- Fuente: `NEXUS_STG.S_CUSTOMER`.
- Destino: `NEXUS_DW.DIM_CUSTOMER`.
- Grano: una versión SCD2 por cliente y cambio.

### 7.2 Fuente lógica

```sql
SELECT *
  FROM (
    SELECT s.*,
           ROW_NUMBER() OVER (
             PARTITION BY CUSTOMER_ID
             ORDER BY SRC_UPDATED_AT DESC, LOADED_AT DESC
           ) AS RN
      FROM NEXUS_STG.S_CUSTOMER s
     WHERE BATCH_RUN_ID = #RUN_ID
  )
 WHERE RN = 1
```

Deduplicar por si el batch trae dos filas del mismo cliente. El paquete PL/SQL itera por `CUSTOMER_ID`; un duplicado produciría dos versiones y rompería el índice único de “una corriente”. La deduplicación es obligatoria.

### 7.3 Columnas calculadas

| Destino | Expresión | Nota |
|---|---|---|
| `CUSTOMER_ID` | `CUSTOMER_ID` | clave natural |
| `DOC_TYPE` | `DOC_TYPE` | |
| `DOC_NUMBER` | `DOC_NUMBER` | |
| `FULL_NAME` | `TRIM(FIRST_NAME || ' ' || LAST_NAME)` | |
| `EMAIL` | `EMAIL` | |
| `PHONE` | `PHONE` | |
| `CITY` | `CITY` | |
| `REGION` | `REGION` | |
| `SEGMENT` | `NVL(SEGMENT,'RETAIL')` | el paquete aplica default |
| `VALID_FROM` | `CASE WHEN nueva THEN SRC_CREATED_AT ELSE SRC_UPDATED_AT END` | primera versión / nueva versión |
| `VALID_TO` | `TIMESTAMP '9999-12-31 23:59:59'` en la nueva; en la expirada, `GREATEST(SRC_UPDATED_AT - INTERVAL '1' SECOND, VALID_FROM_ANTERIOR)` | |
| `IS_CURRENT` | `'Y'` en la nueva; `'N'` en la expirada | |
| `VERSION_NO` | `1` si no existe; `VERSION_NO_ANTERIOR + 1` si cambia | |
| `ROW_HASH` | hash exacto del paquete (ver abajo) | |
| `LAST_LOADED_AT` | `SYSTIMESTAMP` | |

Hash exacto (de `22_pkg_dw_load.sql`):

```sql
RAWTOHEX(STANDARD_HASH(
  NVL(UPPER(TRIM(DOC_TYPE)),   '~') || '|' ||
  NVL(UPPER(TRIM(DOC_NUMBER)), '~') || '|' ||
  NVL(UPPER(TRIM(FIRST_NAME)), '~') || '|' ||
  NVL(UPPER(TRIM(LAST_NAME)),  '~') || '|' ||
  NVL(UPPER(TRIM(EMAIL)),      '~') || '|' ||
  NVL(TRIM(PHONE),             '~') || '|' ||
  NVL(UPPER(TRIM(CITY)),       '~') || '|' ||
  NVL(UPPER(TRIM(REGION)),     '~') || '|' ||
  NVL(UPPER(TRIM(SEGMENT)),    '~'),
  'SHA256'
))
```

`DOC_TYPE`/`DOC_NUMBER` **sí** entran en el hash. El resultado se devuelve como `RAWTOHEX(...)` (64 caracteres). Si se cambia el hash, actualizar también el paquete y ejecutar la prueba de equivalencia.

### 7.4 SCD2 con `IKM Oracle Slowly Changing Dimension`

Antes de usar el KM, configurar el comportamiento SCD del datastore destino `DIM_CUSTOMER`: clave natural `CUSTOMER_ID`, clave subrogada `CUSTOMER_KEY`, inicio `VALID_FROM`, fin `VALID_TO`, flag corriente `IS_CURRENT`, versión `VERSION_NO` y hash `ROW_HASH`. En ODI 12c/21c esto se hace en las propiedades SCD del datastore; los nombres exactos de las opciones varían. Si el KM no está importado, buscarlo en la instalación (`odi/sdk/xml-reference` o ruta equivalente) e importarlo antes de generar el escenario.

Configuración conceptual del KM (los nombres de las opciones varían):

- Natural key: `CUSTOMER_ID`.
- Surrogate key: `CUSTOMER_KEY`.
- Start date: `VALID_FROM`.
- End date: `VALID_TO`.
- Current flag: `IS_CURRENT` (`Y/N`).
- Version number: `VERSION_NO`.
- Change detection: `ROW_HASH` o comparación de columnas; usar `ROW_HASH` para replicar el paquete.
- “Infinite” end date: `9999-12-31 23:59:59`.
- Insert new version / expire old version: activar.
- Identity `CUSTOMER_KEY`: no insertar valor; dejar que Oracle asigne. Si el KM exige una secuencia, crear una secuencia y configurarla, pero entonces el valor no será el identity y hay que alinear el DDL. Verificar la versión.

Si el KM no está importado o no soporta identity, usar el patrón de dos pasos:

1. **Expirar cambiados** con `IKM Oracle Incremental Update`/`Merge` sobre una tabla temporal o un `UPDATE`:
   ```sql
   UPDATE NEXUS_DW.DIM_CUSTOMER t
      SET IS_CURRENT='N',
          VALID_TO = GREATEST(
            (SELECT s.SRC_UPDATED_AT - INTERVAL '1' SECOND
               FROM NEXUS_STG.S_CUSTOMER s
              WHERE s.BATCH_RUN_ID=#RUN_ID
                AND s.CUSTOMER_ID=t.CUSTOMER_ID),
            t.VALID_FROM)
    WHERE t.IS_CURRENT='Y'
      AND EXISTS (
        SELECT 1
          FROM NEXUS_STG.S_CUSTOMER s
         WHERE s.BATCH_RUN_ID=#RUN_ID
           AND s.CUSTOMER_ID=t.CUSTOMER_ID
           AND t.ROW_HASH <> RAWTOHEX(STANDARD_HASH(
                 NVL(UPPER(TRIM(s.DOC_TYPE)),   '~') || '|' ||
                 NVL(UPPER(TRIM(s.DOC_NUMBER)), '~') || '|' ||
                 NVL(UPPER(TRIM(s.FIRST_NAME)), '~') || '|' ||
                 NVL(UPPER(TRIM(s.LAST_NAME)),  '~') || '|' ||
                 NVL(UPPER(TRIM(s.EMAIL)),      '~') || '|' ||
                 NVL(TRIM(s.PHONE),             '~') || '|' ||
                 NVL(UPPER(TRIM(s.CITY)),       '~') || '|' ||
                 NVL(UPPER(TRIM(s.REGION)),     '~') || '|' ||
                 NVL(UPPER(TRIM(s.SEGMENT)),    '~'),
                 'SHA256'));
   ```
2. **Insertar nuevas versiones** con `IKM Oracle Merge`/`Incremental Update`, calculando `VERSION_NO` y `VALID_FROM`.

Este patrón es más código y más propenso a errores; el KM es preferible si está disponible. Cualquiera de los dos debe respetar el índice único de una sola versión corriente.

### 7.5 Nulos y validaciones

- `SEGMENT` NULL → `RETAIL` (igual que el paquete).
- `EMAIL`/`PHONE` NULL → hash con `~`.
- `DOC_TYPE`/`DOC_NUMBER` NOT NULL; si llega NULL, el CKM de staging debió rechazarlo.
- `VALID_FROM <= VALID_TO`: el CHECK del DW lo exige; si `SRC_UPDATED_AT - 1s < VALID_FROM`, usar `GREATEST` y probar el caso de dos cambios en el mismo segundo.
- Una sola fila `IS_CURRENT='Y'` por `CUSTOMER_ID`: lo impone el índice único funcional, pero la prueba debe verificar el conteo.

### 7.6 Rechazos

- Fila sin clave natural → CKM.
- `ROW_HASH` nulo → error de expresión; no permitir.
- Conflicto de versión (`CUSTOMER_ID, VERSION_NO` duplicado) → CKM/constraint; abortar y revisar concurrencia.
- Si dos runs concurrentes intentan la misma dimensión, el índice único y el control de concurrencia del load plan deben impedirlo. No ejecutar dos instancias del load plan.

### 7.7 Criterios de aceptación

- [ ] Full: 2.500 clientes corrientes + unknown `-1`; 2.500 filas con `IS_CURRENT='Y'` y `CUSTOMER_ID<>-1`.
- [ ] `COUNT(*) = COUNT(DISTINCT CUSTOMER_ID)` para `IS_CURRENT='Y'`.
- [ ] `VALID_FROM <= VALID_TO` en todas las filas.
- [ ] `ROW_HASH` de una muestra coincide con el calculado por el paquete.
- [ ] Actualizar un cliente en MySQL y re-ejecutar: 2 filas para ese cliente, una corriente, `VERSION_NO=2`, `VALID_TO` de la vieja = `VALID_FROM` de la nueva - 1s (o `GREATEST`).
- [ ] Cambiar `DOC_NUMBER`: **sí** debe crear versión SCD2 (el hash actualizado incluye `DOC_TYPE`/`DOC_NUMBER`).
- [ ] Re-ejecutar sin cambios: 0 nuevas versiones.
- [ ] Comparar contra el resultado del paquete con el mismo input: mismos `ROW_HASH`, `VALID_FROM`, `VALID_TO`, `VERSION_NO` (salvo diferencias de identity).

---

## 8. `MAP_DIM_PRODUCT_SCD2` → `NEXUS_DW.DIM_PRODUCT`

> **Modo:** sólo con `DW_LOAD_IMPL=ODI`. Por defecto se llama a `NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_PRODUCT(#RUN_ID)`.

### 8.1 Fuente y destino

- Fuente: `NEXUS_STG.S_PRODUCT`.
- Destino: `NEXUS_DW.DIM_PRODUCT`.

### 8.2 Fuente lógica

Igual que customer: `ROW_NUMBER() OVER (PARTITION BY PRODUCT_ID ORDER BY SRC_UPDATED_AT DESC, LOADED_AT DESC) = 1` y `BATCH_RUN_ID = #RUN_ID`.

### 8.3 Columnas calculadas

| Destino | Expresión |
|---|---|
| `PRODUCT_ID` | `PRODUCT_ID` |
| `SKU` | `SKU` |
| `PRODUCT_NAME` | `PRODUCT_NAME` |
| `CATEGORY` | `CATEGORY` |
| `BRAND` | `BRAND` |
| `UNIT_PRICE` | `UNIT_PRICE` |
| `UNIT_COST` | `UNIT_COST` |
| `IS_ACTIVE` | `IS_ACTIVE` |
| `VALID_FROM` | `CASE WHEN nueva THEN SRC_CREATED_AT ELSE SRC_UPDATED_AT END` |
| `VALID_TO` | `9999-12-31 23:59:59` / `GREATEST(SRC_UPDATED_AT - 1s, VALID_FROM_ANTERIOR)` |
| `IS_CURRENT` | `Y/N` |
| `VERSION_NO` | `1` / `VERSION_NO_ANTERIOR+1` |
| `ROW_HASH` | hash exacto del paquete |
| `LAST_LOADED_AT` | `SYSTIMESTAMP` |

Hash exacto:

```sql
RAWTOHEX(STANDARD_HASH(
  NVL(UPPER(TRIM(SKU)),          '~') || '|' ||
  NVL(UPPER(TRIM(PRODUCT_NAME)), '~') || '|' ||
  NVL(UPPER(TRIM(CATEGORY)),     '~') || '|' ||
  NVL(UPPER(TRIM(BRAND)),        '~') || '|' ||
  TO_CHAR(UNIT_PRICE, 'FM9999999990.00') || '|' ||
  TO_CHAR(UNIT_COST,  'FM9999999990.00') || '|' ||
  IS_ACTIVE,
  'SHA256'
))
```

`SKU` **sí** entra en el hash; un cambio de SKU crea una nueva versión SCD2.

### 8.4 KMs

`IKM Oracle Slowly Changing Dimension` con las mismas opciones que customer, o el patrón de dos pasos. `CKM Oracle`. Configurar el SCD del datastore `DIM_PRODUCT`: clave natural `PRODUCT_ID`, subrogada `PRODUCT_KEY`, inicio/fin `VALID_FROM`/`VALID_TO`, flag `IS_CURRENT`, versión `VERSION_NO`, hash `ROW_HASH`. Si el KM no está importado, importarlo desde la instalación antes de usarlo.

### 8.5 Nulos y validaciones

- `BRAND` nullable; hash con `~`.
- Precio/costo negativos: DQ crítica; el mapping no los corrige.
- `IS_ACTIVE` sólo `Y/N`.
- Una sola versión corriente por `PRODUCT_ID`.

### 8.6 Criterios de aceptación

- [ ] Full: 800 productos corrientes + unknown `-1`.
- [ ] `VALID_FROM <= VALID_TO`; una sola corriente por `PRODUCT_ID`.
- [ ] Cambio de precio crea versión 2; cambio de SKU también crea versión (el hash actualizado incluye `SKU`).
- [ ] `ROW_HASH` coincide con el paquete en una muestra.
- [ ] Re-ejecución sin cambios: 0 nuevas versiones.
- [ ] Comparación contra `PKG_DWH_LOAD` con el mismo input.

---

## 9. `MAP_DIM_STORE_SCD1` → `NEXUS_DW.DIM_STORE`

> **Modo:** sólo con `DW_LOAD_IMPL=ODI`. Por defecto se llama a `NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_STORE(#RUN_ID)`.

### 9.1 Fuente y destino

- Fuente: `NEXUS_STG.S_STORE`.
- Destino: `NEXUS_DW.DIM_STORE`.
- Grano: una fila por `STORE_ID`; SCD1 (se sobrescribe).

### 9.2 Fuente lógica

`ROW_NUMBER() OVER (PARTITION BY STORE_ID ORDER BY SRC_UPDATED_AT DESC, LOADED_AT DESC) = 1` y `BATCH_RUN_ID = #RUN_ID`.

### 9.3 Mapeo

| Destino | Expresión |
|---|---|
| `STORE_ID` | `STORE_ID` |
| `STORE_CODE` | `STORE_CODE` |
| `STORE_NAME` | `STORE_NAME` |
| `CITY` | `CITY` |
| `REGION` | `REGION` |
| `CHANNEL` | `CHANNEL` |
| `LAST_LOADED_AT` | `SYSTIMESTAMP` |

### 9.4 KMs

- `IKM Oracle Merge` sobre `STORE_ID`.
- `CKM Oracle`.
- No borrar filas ausentes; el paquete tampoco lo hace.

### 9.5 Nulos y validaciones

- Todos los campos de negocio NOT NULL.
- `STORE_CODE` único; un cambio de código puede violar `UK_DIM_STORE_CODE`. Si ocurre, el run falla; es una decisión de negocio, no un bug del mapping. Documentarlo.
- `STORE_ID` unique; el merge lo garantiza.

### 9.6 Criterios de aceptación

- [ ] Full: 40 tiendas + unknown `-1`.
- [ ] `COUNT(*) = COUNT(DISTINCT STORE_ID)`.
- [ ] Actualizar `store_name` en PostgreSQL y re-ejecutar: una sola fila actualizada, sin duplicado.
- [ ] Cambio de `store_code`: falla por unique o se resuelve con regla de negocio; registrar la decisión.
- [ ] Comparación contra el paquete: mismos valores finales.

---

## 10. `MAP_FACT_SALES` → `NEXUS_DW.FCT_SALES`

> **Modo:** sólo con `DW_LOAD_IMPL=ODI`. Por defecto se llama a `NEXUS_DW.PKG_DWH_LOAD.LOAD_FACT_SALES(#RUN_ID)`.

### 10.1 Fuentes y destino

- Fuente ERP: `NEXUS_STG.S_ORDER` + `NEXUS_STG.S_ORDER_LINE`.
- Fuente POS: `NEXUS_STG.S_POS_SALES`.
- Destino: `NEXUS_DW.FCT_SALES`.
- Grano: una fila por línea de pedido ERP `PAID`, o por agregado diario POS `SALE_DATE+STORE_CODE+SKU`.

Se puede implementar como un mapping con `Union All` de dos ramas o como dos mappings (`MAP_FACT_SALES_ERP`, `MAP_FACT_SALES_POS`) orquestados en el mismo paso serial. La especificación de columnas es la misma; el `Union All` debe alinear tipos y nombres.

### 10.2 Rama ERP

```sql
SELECT TO_NUMBER(TO_CHAR(o.ORDER_TS,'YYYYMMDD')) AS DATE_KEY,
       NVL(dc.CUSTOMER_KEY,-1) AS CUSTOMER_KEY,
       NVL(dp.PRODUCT_KEY,-1)  AS PRODUCT_KEY,
       NVL(ds.STORE_KEY,-1)    AS STORE_KEY,
       'ERP' AS SOURCE_SYSTEM,
       TO_CHAR(ol.ORDER_LINE_ID) AS SOURCE_DOC_ID,
       ol.QUANTITY,
       ol.UNIT_PRICE * ol.QUANTITY AS GROSS_AMOUNT,
       ol.DISCOUNT_AMOUNT,
       ol.LINE_NET AS NET_AMOUNT,
       NVL(dp.UNIT_COST,0) * ol.QUANTITY AS COST_AMOUNT,
       o.CURRENCY
  FROM NEXUS_STG.S_ORDER o
  JOIN NEXUS_STG.S_ORDER_LINE ol
    ON ol.ORDER_ID = o.ORDER_ID
   AND ol.BATCH_RUN_ID = #RUN_ID
  LEFT JOIN NEXUS_DW.DIM_CUSTOMER dc
    ON dc.CUSTOMER_ID = o.CUSTOMER_ID
   AND o.ORDER_TS BETWEEN dc.VALID_FROM AND dc.VALID_TO
  LEFT JOIN NEXUS_DW.DIM_PRODUCT dp
    ON dp.PRODUCT_ID = ol.PRODUCT_ID
   AND o.ORDER_TS BETWEEN dp.VALID_FROM AND dp.VALID_TO
  LEFT JOIN NEXUS_DW.DIM_STORE ds
    ON ds.STORE_CODE = o.STORE_CODE
 WHERE o.BATCH_RUN_ID = #RUN_ID
   AND o.STATUS = 'PAID'
```

Notas:

- `CUSTOMER_KEY=-1` si el cliente no existe o no tiene versión vigente en `ORDER_TS`. Es WARN, no crítico.
- `PRODUCT_KEY=-1`/`STORE_KEY=-1` no deberían ocurrir; la verificación los rechaza (`-20005`). Si ocurren, el run debe fallar, no publicar un hecho con unknown.
- `GROSS_AMOUNT` usa `UNIT_PRICE * QUANTITY`, no `o.GROSS_AMOUNT`, para replicar el paquete.
- `NET_AMOUNT` usa `LINE_NET`, no `o.NET_AMOUNT`.
- `DATE_KEY` debe existir en `DIM_DATE`; el rango 2015–2035 cubre el seed. Si un pedido cae fuera, la FK falla; extender la dimensión o rechazar.
- `SOURCE_DOC_ID` = `ORDER_LINE_ID` como texto; cabe en 100.

### 10.3 Rama POS

```sql
SELECT TO_NUMBER(TO_CHAR(p.SALE_DATE,'YYYYMMDD')) AS DATE_KEY,
       -1 AS CUSTOMER_KEY,
       NVL(dp.PRODUCT_KEY,-1) AS PRODUCT_KEY,
       NVL(ds.STORE_KEY,-1)   AS STORE_KEY,
       'LEGACY_POS' AS SOURCE_SYSTEM,
       TO_CHAR(p.SALE_DATE,'YYYY-MM-DD') || '|' || p.STORE_CODE || '|' || p.SKU AS SOURCE_DOC_ID,
       p.QUANTITY,
       p.GROSS_AMOUNT,
       p.DISCOUNT_AMOUNT,
       p.NET_AMOUNT,
       NVL(dp.UNIT_COST,0) * p.QUANTITY AS COST_AMOUNT,
       p.CURRENCY
  FROM NEXUS_STG.S_POS_SALES p
  LEFT JOIN NEXUS_DW.DIM_PRODUCT dp
    ON dp.SKU = p.SKU
   AND dp.IS_CURRENT = 'Y'
  LEFT JOIN NEXUS_DW.DIM_STORE ds
    ON ds.STORE_CODE = p.STORE_CODE
 WHERE p.BATCH_RUN_ID = #RUN_ID
```

Notas:

- POS no tiene cliente; `CUSTOMER_KEY=-1`.
- Producto corriente (`IS_CURRENT='Y'`), no point-in-time: el POS es agregado diario y el paquete usa la versión corriente.
- `SOURCE_DOC_ID` es la clave de negocio diaria; el UK del hecho impide duplicados entre archivos.
- `TXN_COUNT` no se guarda; el esquema no tiene columna.
- Las filas con SKU/tienda desconocidos ya fueron quarantineadas por DQ; si llegan, `PRODUCT_KEY/STORE_KEY=-1` y la verificación falla.

### 10.4 Merge

`IKM Oracle Merge`:

- Target: `NEXUS_DW.FCT_SALES`.
- Key: `SOURCE_SYSTEM, SOURCE_DOC_ID`.
- Update: `DATE_KEY, CUSTOMER_KEY, PRODUCT_KEY, STORE_KEY, QUANTITY, GROSS_AMOUNT, DISCOUNT_AMOUNT, NET_AMOUNT, COST_AMOUNT, CURRENCY, RUN_ID, LOADED_AT`.
- Insert: todas las columnas anteriores; `SALE_KEY` identity no se inserta.
- `CKM Oracle` para FKs/UK; si una FK falla, el run debe abortar.

También se puede usar `IKM Oracle Incremental Update` con la UK `SOURCE_SYSTEM+SOURCE_DOC_ID`; Merge es más explícito y no requiere PK física.

### 10.5 Nulos y validaciones

- `PRODUCT_KEY`/`STORE_KEY` NOT NULL; `-1` es un valor, no NULL. La verificación prohíbe `-1`.
- `CUSTOMER_KEY` default `-1`.
- `DATE_KEY` NOT NULL y FK.
- `CURRENCY` 3 caracteres.
- `SOURCE_DOC_ID` no nulo y <=100.
- Montos: el paquete no valida `NET <= GROSS` en el hecho; la reconciliación por suma es la red de seguridad. DQ POS valida `NET = GROSS - DISCOUNT` antes del hecho.
- Duplicados de `SOURCE_SYSTEM+SOURCE_DOC_ID` en el staging: el merge actualizaría la misma fila; para POS, DQ crítica aborta antes. Para ERP, `ORDER_LINE_ID` es PK, no se duplica.

### 10.6 Rechazos

- FK de fecha/producto/tienda → CKM/constraint; abortar.
- `PRODUCT_KEY=-1` o `STORE_KEY=-1` → la verificación `90_verify_run.sql` eleva `-20005`; el run falla.
- Reconciliación de importes o conteos → `-20006`/`-20007`; el run falla y no se actualizan watermarks.
- Un fallo del hecho no debe dejar el run en `SUCCESS`; el load plan debe ejecutar el Exception step de auditoría.

### 10.7 Criterios de aceptación

- [ ] ERP: `COUNT(*)` del hecho para `SOURCE_SYSTEM='ERP'` = líneas de pedidos `PAID` del batch.
- [ ] POS: `COUNT(*)` para `LEGACY_POS` = filas válidas de `S_POS_SALES` tras DQ.
- [ ] `SUM(NET_AMOUNT)` por fuente = `SUM` del staging por fuente (tolerancia 0.05).
- [ ] `COUNT(*) WHERE PRODUCT_KEY=-1 OR STORE_KEY=-1 = 0`.
- [ ] `COUNT(*)` de duplicados `(SOURCE_SYSTEM,SOURCE_DOC_ID) = 0`.
- [ ] Point-in-time: un cliente con dos versiones y un pedido en la fecha de la versión vieja usa la clave vieja, no la corriente.
- [ ] Re-ejecución del mismo batch: mismos conteos, sin duplicados, `SALE_KEY` estables (o al menos UK estable).
- [ ] Comparación contra `PKG_DWH_LOAD` con el mismo staging: mismos conteos, sumas y claves de dimensión.

---

## 11. Pruebas de equivalencia ODI vs PL/SQL

Para los cuatro mappings DW, la aceptación final no es “se ve bien”, sino que el resultado coincida con el paquete. Procedimiento:

1. Ejecutar el pipeline completo en modo `PACKAGE` sobre un dataset limpio; exportar:
   ```sql
   SELECT CUSTOMER_ID, DOC_TYPE, DOC_NUMBER, FULL_NAME, EMAIL, PHONE, CITY, REGION,
          SEGMENT, VALID_FROM, VALID_TO, IS_CURRENT, VERSION_NO, ROW_HASH
     FROM NEXUS_DW.DIM_CUSTOMER
    ORDER BY CUSTOMER_ID, VERSION_NO;
   ```
   y equivalentes para producto, tienda y hecho.
2. Guardar como `package_*.csv` con hash.
3. Reinstalar el dataset (`make db-reinstall` o restaurar un snapshot), ejecutar el mismo input con `DW_LOAD_IMPL=ODI`.
4. Comparar:
   - Conteos por tabla y por `IS_CURRENT`.
   - `MINUS`/`EXCEPT` en ambas direcciones para dimensiones (ignorando `*_KEY` identity, que puede diferir).
   - Para el hecho, comparar por `SOURCE_SYSTEM, SOURCE_DOC_ID` y medidas; las surrogate keys pueden diferir si las dimensiones se cargaron en otro orden, pero deben apuntar a la misma versión de negocio.
   - `ROW_HASH` debe ser idéntico.
5. Si hay diferencias, no “ajustar el test”: corregir el mapping o documentar la diferencia aceptada (por ejemplo, identity keys distintas).

Sin esta prueba, el modo `ODI` es una hipótesis de diseño, no una implementación validada.

---

## 12. Resumen de criterios críticos

| Mapeo | Crítico | Debe abortar si… |
|---|---|---|
| `MAP_CUSTOMER_CRM` | Duplicado `DOC_NUMBER` | DQ `CRM_CUSTOMER_DUPLICATE_DOC` > 0 |
| `MAP_PRODUCT_ERP` | Precio/costo negativo | DQ `ERP_PRODUCT_NEGATIVE_PRICE` > 0 |
| `MAP_ORDER_LINE_ERP` | Huérfano de pedido/producto | DQ `ERP_ORDER_LINE_ORPHAN_*` > 0 |
| `MAP_POS_SALES` | Duplicado de clave de negocio | DQ `POS_DUPLICATE_BUSINESS_KEY` > 0 |
| `MAP_DIM_CUSTOMER_SCD2` | Dos corrientes / fechas inválidas | Verificación `-20003`/`-20004` |
| `MAP_FACT_SALES` | Producto/tienda unknown o reconciliación | Verificación `-20005`/`-20006`/`-20007` |

Las reglas WARN no abortan: se registran en `DQ_RESULT` y, en POS, se quarantinean en `STG_REJECT`. El load plan decide si un WARN es aceptable; el diseño por defecto sólo aborta con CRITICAL.
