# NEXUS — Enterprise Data Integration & Automation Platform

Plataforma de integración batch que conecta **MySQL**, **PostgreSQL**, archivos legacy y **Oracle Database 23ai**, aplica calidad de datos, construye un **data warehouse dimensional con SCD2** y expone la operación en un dashboard. La orquestación local es **Bash + PL/SQL**; la misma arquitectura está documentada como implementación **IBM DataStage** y **Oracle ODI** para entornos licenciados.

> **Alcance honesto:** este repositorio contiene una ruta local real (Oracle, SQL/PLSQL, external tables, Bash, Node.js) y artefactos de diseño/operación para DataStage y ODI. DataStage y ODI **no se ejecutaron** aquí porque requieren servidores y licencias que no existen en este sandbox. No hay simulaciones que pretendan pasar por esas herramientas. Ver [Estado de verificación](#estado-de-verificación).

## Arquitectura

```mermaid
flowchart LR
  subgraph S["Fuentes"]
    MY[("MySQL 8.4<br/>CRM")]
    PG[("PostgreSQL 16<br/>ERP")]
    CSV["POS CSV<br/>pipe-delimited"]
  end

  B["Bash<br/>orchestrate.sh"]
  L["Landing<br/>*.dat"]
  O[("Oracle 23ai Free<br/>FREEPDB1")]

  subgraph ORA["Oracle"]
    EXT["External tables"]
    STG["NEXUS_STG"]
    DQ["PKG_DQ"]
    DW["NEXUS_DW<br/>DIM_* + FCT_SALES"]
    CTL["NEXUS_CTL<br/>auditoría"]
  end

  D["Dashboard<br/>Node.js + NEXUS_RO"]

  MY --> B
  PG --> B
  CSV --> B
  B --> L
  L --> EXT
  EXT --> STG
  STG --> DQ
  DQ --> DW
  DQ --> CTL
  DW --> CTL
  CTL --> D
  DW --> D
  B -. ruta enterprise .-> DS["DataStage"]
  B -. ruta enterprise .-> ODI["Oracle ODI"]
  DS -.-> STG
  ODI -.-> STG
```

Más detalle: [docs/architecture.md](docs/architecture.md).

## Stack

| Capa | Tecnología |
|---|---|
| Fuentes | MySQL 8.4, PostgreSQL 16, CSV legacy |
| Base analítica | Oracle Database 23ai Free (Docker), PDB `FREEPDB1` |
| Carga | Oracle external tables (`ORACLE_LOADER`), PL/SQL |
| Calidad | PL/SQL (`NEXUS_STG.PKG_DQ`), reglas CRITICAL/WARN, cuarentena |
| Modelado | SCD1/SCD2, star schema, MERGE idempotente, point-in-time |
| Orquestación local | Bash estricto, `flock`, traps, logs, auditoría autónoma |
| Dashboard | Node.js 22, Express 5, `oracledb` thin, vanilla JS/SVG, sin CORS |
| Enterprise | IBM InfoSphere DataStage 11.7+, Oracle ODI 12c/21c (artefactos y guías) |
| Datos | Generador Python determinista, 2.500 clientes, 800 productos, 4.000 pedidos, 15 días POS |

## Qué incluye

### Pipeline local ejecutable

20 pasos auditados:

```text
PREFLIGHT → PRUNE_STAGING → EXTRACT_CRM → EXTRACT_ERP → INGEST_POS
→ REGISTER_FILES → LOAD_STG_CUSTOMER → LOAD_STG_PRODUCT → LOAD_STG_STORE
→ LOAD_STG_ORDER → LOAD_STG_ORDER_LINE → LOAD_STG_POS → DQ_CHECKS
→ LOAD_DIM_CUSTOMER → LOAD_DIM_PRODUCT → LOAD_DIM_STORE → LOAD_FACT_SALES
→ VERIFY_RECONCILIATION → UPDATE_WATERMARKS → ARCHIVE_FILES
```

- **Full e incremental** con watermarks por entidad.
- **Idempotencia** por claves de negocio y MERGE.
- **SCD2** de clientes y productos con hash SHA-256, una sola versión current y fechas válidas.
- **Hechos ERP** con claves point-in-time; **hechos POS** agregados por día/tienda/SKU.
- **Reconciliación** de filas y montos staging vs. hechos; falla con código 3 si no cuadra.
- **Archivo** con manifiesto, checksums y registro en `FILE_REGISTRY`.
- **Auditoría** de cada corrida y paso en `NEXUS_CTL`, incluso ante errores.

### Calidad de datos

14 reglas en CRM, ERP y POS. Las CRITICAL abortan la corrida; las WARN se registran y, en POS, los registros se mueven a `STG_REJECT`. Ejemplos: documento duplicado, email inválido, precio negativo, línea huérfana, SKU/tienda desconocidos, cantidad no positiva, descuadre de montos, fecha futura.

### Dashboard de operaciones

- KPIs: última corrida, filas históricas, neto 30 días, clientes/productos current, DQ abiertas.
- Gráfico stacked de ventas diarias ERP vs. POS (SVG, sin librerías).
- Tabla de corridas con estado, modo, duración y filas.
- Timeline de pasos y panel DQ por corrida.
- Auto-refresh cada 30 s (pausado si la pestaña está oculta), formato es-CL/CLP.
- Solo lectura con `NEXUS_RO`; CSP estricta, rate limit, binds y sin CORS.

### Ruta enterprise

- **DataStage:** 14 jobs + job sequence (7 de integración/DW + 7 jobs de control), especificaciones de stages/columnas, script `dsjob` real, checklist de evidencia.
- **ODI:** topología, modelos, mappings, load plan, Groovy SDK de ejemplo, script `startscen.sh`/load plan, checklist.
- **Documentación:** arquitectura, modelo de datos, runbook, entornos, mapeo cruzado y evidencia.

## Inicio rápido

Requisitos: Docker + Compose v2, 8 GB RAM recomendados, `make`, `node` 22+, `python3`.

```bash
git clone <repo> nexus
cd nexus
make bootstrap
$EDITOR .env          # cambia las contraseñas de ejemplo
make pipeline         # levanta DBs, instala Oracle y ejecuta carga full
make dashboard        # http://127.0.0.1:8090
```

La primera inicialización de Oracle puede tardar varios minutos. `make wait` espera hasta 600 s.

### Carga incremental

```bash
make incremental
```

Aplica 25 cambios de CRM, cambios de precios/productos/tienda y 2 pedidos nuevos en ERP, regenera el POS de hoy y ejecuta el pipeline incremental. Los watermarks solo avanzan si la verificación pasa.

### Verificación

```bash
make verify              # última corrida
make verify RUN_ID=7     # corrida concreta
```

El script valida corrida, DQ crítica, SCD2, miembros desconocidos y reconciliación de filas/montos por fuente. Debe imprimir `VERIFICATION PASSED`.

## Estructura

```text
nexus/
├── dashboard/              # Node.js + Express + UI oscura
├── data/
│   ├── generator/          # generador determinista
│   ├── pos/                # 15 archivos legacy
│   ├── incremental/        # cambios de demostración
│   └── landing/            # archivos de intercambio
├── datastage/              # jobs, specs, dsjob, evidencia
├── docker/
│   ├── mysql/initdb/       # esquema + seeds CRM
│   └── postgres/initdb/    # esquema + seeds ERP
├── docs/                   # arquitectura, modelo, runbook, entornos
├── odi/                    # topología, mappings, load plan, evidencia
├── scripts/                # orquestador, pasos, wrappers, setup
├── sql/oracle/
│   ├── setup/              # usuarios, DDL, grants, seeds
│   ├── packages/           # auditoría, DQ, DWH, staging
│   └── verify/             # reconciliación
├── docker-compose.yml
├── Makefile
└── .env.example
```

## Documentación

| Documento | Contenido |
|---|---|
| [docs/architecture.md](docs/architecture.md) | Componentes, flujo, decisiones, límites de confianza |
| [docs/data-model.md](docs/data-model.md) | Modelo fuente, staging, star schema, SCD2, reglas DQ |
| [docs/runbook.md](docs/runbook.md) | Operación, códigos de salida, troubleshooting |
| [docs/environments.md](docs/environments.md) | Local, DataStage, ODI, requisitos y límites |
| [docs/job-mapping.md](docs/job-mapping.md) | Equivalencia Bash ↔ DataStage ↔ ODI |
| [docs/evidence-checklist.md](docs/evidence-checklist.md) | Qué capturar y qué no cuenta como evidencia |
| [datastage/README.md](datastage/README.md) | Ruta DataStage |
| [odi/README.md](odi/README.md) | Ruta ODI |

## Estado de verificación

Ejecutado en este sandbox (Oracle 23ai Free, MySQL 8.4 y PostgreSQL 16 en Docker):

- Instalación Oracle: 5 usuarios, 5 paquetes válidos, 0 objetos inválidos, `DIM_DATE` con 7.671 filas.
- Pipeline **full** real (última corrida): run 5 `SUCCESS`, 42.492 hechos, neto **37.720.682.645 CLP**; reconciliación ERP/POS **PASSED**.
- Pipeline **incremental** real: run 4 `SUCCESS`, 2.203 hechos, neto **2.156.894.769 CLP**; reconciliación **PASSED**.
- DQ: 14 reglas ejecutadas; 39 hallazgos WARN (emails/segmentos) y 0 fallas críticas en full; 0 hallazgos en incremental.
- Dashboard real contra Oracle: `/healthz` OK, `/api/summary`, `/api/runs`, `/api/sales/daily` responden con datos.
- `bash -n` sobre todos los scripts, `python3 -m py_compile`, `make lint`, `docker compose config`.
- `npm test` del dashboard: **13/13**.
- `scripts/verify.sh 3` y `scripts/verify.sh 4`: `VERIFICATION PASSED`.

**No ejecutado aquí:**

- DataStage y ODI (requieren licencia, servidor y agente). Sus jobs, mappings y guías son artefactos de construcción/operación, no una ejecución simulada.

El pipeline local, la base y el dashboard sí quedaron ejecutados y verificados en este entorno; la evidencia está en `logs/pipeline_*.log` y `data/archive/<RUN_ID>/manifest.txt`.

## Seguridad

- Puertos publicados solo en `127.0.0.1`.
- `NEXUS_RO` sin DML; `NEXUS_ETL` solo ejecuta paquetes y lee staging/vistas.
- Consultas del dashboard con binds y parámetros validados.
- CSP estricta, `helmet`, rate limit, sin CORS, sin `X-Powered-By`.
- Landing local compartido con Oracle; el access driver de external tables necesita crear sus `.log`/`.bad` (por eso el directorio no es read-only). Permisos `644` en datos y `777` en el directorio de trabajo local, nunca expuesto a la red.
- `.env` ignorado por Git; no se versionan logs ni secretos.
- Datos 100% sintéticos.

Para producción: rota las contraseñas de ejemplo, usa un secret manager, agrega TLS/autenticación al dashboard y no expongas las bases a Internet.

## Limitaciones y siguientes pasos

- El dashboard no tiene autenticación; es una herramienta de operación local.
- El scheduler es manual (`make`/cron); en enterprise se reemplaza por un job sequence de DataStage o un load plan de ODI.
- Oracle Free no es productivo y tiene límites de recursos.
- Los hechos ERP se cargan para pedidos `PAID`; si un pedido cambia de `PAID` a `CANCELLED`, el hecho histórico no se borra automáticamente (se necesitaría una regla de reversa/CDC). El incremental prioriza altas y cambios; los borrados físicos en fuentes no se propagan.
- DataStage/ODI necesitan una ejecución real en entorno licenciado para acreditar la experiencia; este repo entrega el diseño y los scripts, no una ejecución ficticia.
- Mejoras posibles: particionamiento de hechos, CDC real (GoldenGate/LogMiner), orquestación Airflow, tests de integración con Testcontainers y métricas Prometheus.

## Licencia y datos

Código de ejemplo para portafolio. Los datos son generados y no corresponden a personas reales. Las marcas IBM, Oracle, MySQL y PostgreSQL pertenecen a sus titulares; no se distribuye software licenciado de terceros.
