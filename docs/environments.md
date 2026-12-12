# Entornos y alcance de ejecución

## Matriz de entornos

| Entorno | Oracle DB | Integración | Dashboard | Estado en este repo |
|---|---|---|---|---|
| Local sandbox | Oracle 23ai Free en Docker | Bash + PL/SQL + external tables | Node.js | **Ejecutado**: full + incremental + dashboard contra Oracle |
| Enterprise DataStage | Oracle 19c/23ai (cliente compatible) | IBM InfoSphere Information Server 11.7+ | Node.js | Jobs y guías listos para construir/importar en entorno licenciado |
| Enterprise ODI | Oracle 19c/23ai | Oracle Data Integrator 12c/21c | Node.js | Topology/models/mappings/load plan listos para construir en entorno licenciado |
| Entrevista | Cualquiera de los anteriores | — | — | Evidencia reproducible, no capturas inventadas |

La ruta local y las rutas enterprise comparten el mismo modelo: fuentes → landing/staging → DQ → dimensiones/hechos → auditoría. No son tres proyectos distintos: son tres implementaciones de la misma arquitectura, con distinto nivel de automatización.

## Local (Docker)

### Software

- Docker Engine 24+ y Compose v2.
- Oracle Database 23ai Free, imagen `container-registry.oracle.com/database/free:23.5.0.0-lite`.
- MySQL 8.4 y PostgreSQL 16 (imágenes oficiales).
- Node.js 22+ para el dashboard.
- Python 3.10+ solo para el generador de datos; el pipeline no depende de Python en runtime.

### Red

- MySQL: `127.0.0.1:3306`
- PostgreSQL: `127.0.0.1:5432`
- Oracle: `127.0.0.1:1521`, servicio `FREEPDB1`
- Dashboard: `127.0.0.1:8090`
- Los contenedores se comunican por la red interna `nexus`; el dashboard usa `oracle:1521/FREEPDB1`.
- El landing se monta en Oracle como `/nexus/landing` (lectura/escritura): Oracle necesita crear sus `.log`/`.bad` de external tables. El host es la fuente de los `.dat`; el directorio es local y no se publica.

### Credenciales

- `.env` es local y está ignorado por Git. `.env.example` contiene valores de desarrollo.
- `NEXUS_ETL` ejecuta paquetes y lee staging/vistas; `NEXUS_RO` solo lee dimensiones/hechos/vistas de control.
- `NEXUS_CTL`, `NEXUS_STG` y `NEXUS_DW` no tienen autenticación; son propietarios de objetos y se acceden vía grants.
- En un entorno compartido, usa contraseñas fuertes y un secret manager. Las contraseñas de ejemplo no son seguras.

### Limitaciones del sandbox de desarrollo

El agente que construyó este repositorio no pudo ejecutar Docker (permisos de socket), por lo que:

- No se creó la base Oracle ni se ejecutaron los paquetes PL/SQL.
- No se ejecutó el pipeline completo ni el dashboard contra Oracle.
- Sí se validaron `bash -n`, compilación Python, pruebas unitarias del dashboard y `docker compose config`.

La primera ejecución real la debe hacer el usuario. Los resultados deben guardarse como evidencia (ver `docs/evidence-checklist.md`).

## DataStage (entorno licenciado)

### Requisitos

- IBM InfoSphere Information Server 11.7 o superior, con DataStage Designer, Director y Administrator.
- Proyecto DataStage dedicado, por ejemplo `NEXUS_DEV`.
- Conectores:
  - Oracle Connector para `NEXUS_STG`/`NEXUS_DW` (preferido).
  - MySQL y PostgreSQL: conector nativo si está instalado o conectividad ODBC/JDBC soportada por la versión. Verifica con el administrador de Information Server; los nombres de stage varían según los packs instalados.
- Acceso de red desde el engine de DataStage al host de las bases y al directorio de archivos POS.
- Credenciales de base en parámetros/secretos del proyecto, nunca en el XML exportado.
- Licencia o arreglo de evaluación vigente. **No se incluye ningún binario de IBM ni instrucciones para evadir licencias.**

### Topología sugerida

```text
DataStage Engine / Agent
  ├── MySQL crm (read)
  ├── PostgreSQL erp (read)
  ├── filesystem POS (read)
  └── Oracle FREEPDB1
        ├── NEXUS_STG (write staging)
        ├── NEXUS_DW  (vía paquetes o MERGE)
        └── NEXUS_CTL (auditoría)
```

Para un laboratorio, ejecuta DataStage en una VM del mismo host y usa las IPs de los contenedores o publica puertos en una interfaz de laboratorio aislada. **No publiques 1521/3306/5432 a Internet.** El `docker-compose.yml` actual los ata a `127.0.0.1`; si necesitas acceso desde otra VM, crea un override de laboratorio con firewall y credenciales de prueba.

### Construcción

1. Crea el proyecto `NEXUS_DEV`.
2. Configura conexiones a Oracle, MySQL y PostgreSQL.
3. Construye los jobs descritos en `datastage/job-specs/`.
4. Parametriza `RUN_ID`, `RUN_MODE` y `RUN_DATE`.
5. Importa/crea `JSQ_NEXUS_DAILY` y prueba primero con un `RUN_ID` de laboratorio.
6. Ejecuta `datastage/scripts/dsjob_run_nexus.sh` con `--dry-run` y luego sin él.
7. Captura logs, XML export y consultas de reconciliación.

### Qué demuestra y qué no

- **Demuestra:** diseño de jobs, stages, parámetros, manejo de SCD2, jobs sequence, uso de `dsjob`, integración con Oracle.
- **No demuestra por sí solo:** que el job corrió. Para eso hacen falta logs de Director/`dsjob`, conteos en Oracle y evidencia del proyecto exportado.

## Oracle ODI (entorno licenciado)

### Requisitos

- Oracle Data Integrator 12c (12.2.1+) o 21c, repositorio de trabajo y agente.
- Oracle Database destino con los esquemas `NEXUS_*` instalados.
- Drivers JDBC de MySQL y PostgreSQL compatibles con la versión de ODI, instalados en el agente.
- Topology con data servers físico/lógico, contexts y credenciales.
- Licencia de Oracle Fusion Middleware/ODI. Oracle Database Free **no incluye ODI**.
- Acceso del agente a Oracle, MySQL, PostgreSQL y al filesystem POS.

### Topología sugerida

```text
ODI Agent
  ├── ORACLE_NEXUS (NEXUS_ETL)  → NEXUS_STG / NEXUS_DW / NEXUS_CTL
  ├── MYSQL_CRM (usuario read-only)
  ├── POSTGRES_ERP (usuario read-only)
  └── FILE_POS (tecnología File)
```

Contextos: `DEV` y `TEST`. Las credenciales se guardan en el credential store de ODI o en variables; no en los mappings exportados.

### Construcción

1. Crea el repositorio/agente y registra los data servers.
2. Importa o crea los modelos de `odi/models/`.
3. Crea los mappings de `odi/mappings/` con los KMs indicados.
4. Crea el load plan `LOAD_NEXUS_DAILY` con variables `RUN_ID`, `RUN_MODE`, `RUN_DATE`.
5. Genera los escenarios y ejecuta primero en `DEV` con volúmenes pequeños.
6. Ejecuta `odi/scripts/run_scenario.sh` con `--dry-run` y luego contra el agente.
7. Captura el estado en Operator, logs del agente y reconciliación Oracle.

### Relación con PL/SQL

ODI puede hacer extracción/transformación set-based, pero la lógica crítica ya está probada en paquetes:

- `NEXUS_DW.PKG_DWH_LOAD` para SCD2 y hechos.
- `NEXUS_STG.PKG_DQ` para reglas.
- `NEXUS_CTL.PKG_ETL_AUDIT` para auditoría.

La opción recomendada para la entrevista es mostrar **ambas**: mappings ODI para extracción/staging y llamadas a paquetes para el modelado, justificando que se evita duplicar la lógica y se mantiene una única fuente de verdad. Si el evaluador pide que ODI haga todo el ELT, los mappings de dimensión/hecho documentados muestran esa alternativa.

### Qué demuestra y qué no

- **Demuestra:** topología, modelos, mappings, KMs, load plan, escenarios, uso de agentes y variables.
- **No demuestra por sí solo:** ejecución real. Hacen falta logs de Operator/agente y evidencia de carga.

## ¿Por qué no hay una "simulación" de DataStage/ODI?

Una simulación en Python de `dsjob` o de ODI no acredita experiencia con esas herramientas. Lo que acredita es:

1. Un proyecto real construido en la herramienta licenciada.
2. Evidencia de ejecución (logs, capturas, conteos).
3. Explicación de decisiones (stages, KMs, SCD2, manejo de errores).
4. Capacidad de operar el CLI (`dsjob`, `startscen.sh`).

Este repositorio entrega el diseño, los scripts y el modelo para que esa ejecución sea reproducible. No afirma que ya ocurrió.

## Seguridad y datos

- Los datos son sintéticos; no hay PII real.
- No se deben versionar `.env`, logs con credenciales ni exports con contraseñas.
- Los scripts evitan pasar contraseñas en argumentos de proceso cuando es posible; aun así, en un entorno compartido revisa `ps` y usa secretos.
- El dashboard está pensado para localhost. Para exponerlo, agrega autenticación, TLS y un proxy inverso.
- Rota cualquier credencial que se haya filtrado en historial de Git. Si eso ocurre, no basta con borrar el archivo: hay que rotar y limpiar el historial.
