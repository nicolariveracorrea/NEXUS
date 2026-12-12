# Checklist de evidencia · DataStage

Objetivo: demostrar, sin exagerar, qué se construyó, qué se compiló y qué se ejecutó en un entorno **IBM InfoSphere Information Server / DataStage 11.7+** licenciado. Guarde todo en `evidence/datastage/<RUN_ID>/` (fuera de Git si contiene datos sensibles).

> **Regla de oro:** un diagrama, una spec o un XML escrito a mano **no** son evidencia de ejecución. La evidencia es el job compilado, el log de `dsjob`, la captura de Director y las consultas Oracle de la **misma** corrida.

> **Este documento no afirma que los jobs se hayan ejecutado.** Describe exactamente qué capturar cuando se ejecuten en un entorno licenciado. Si aún no hay entorno, la evidencia honesta es el diseño, el script revisado con `bash -n` y este checklist; no hay logs ni capturas que inventar.

## 0. Checklist rápido

Marque solo lo que **realmente** capturó y verificó:

- [ ] Versión de Information Server/fix pack y licencia/entitlement documentados.
- [ ] Proyecto `NEXUS_DS`, conexiones `CONN_*` y `PS_NEXUS_DAILY` capturados sin passwords.
- [ ] Los 14 jobs + la secuencia existen y **compilan** (`Compilation successful`).
- [ ] Export ISX/XML generado **después** de compilar; hash calculado.
- [ ] (Opcional pero recomendado) Import probado en un proyecto limpio y recompilado.
- [ ] `RUN_ID` creado con `PKG_ETL_AUDIT.START_RUN` y `RUN_MODE` coincidente.
- [ ] `--dry-run` del wrapper guardado.
- [ ] Corrida full o incremental ejecutada con `dsjob`; `runner.txt` guardado.
- [ ] `dsjob -jobinfo`, `-logsum` y `-logdetail` guardados.
- [ ] Capturas de Director (secuencia, actividad de staging, dimensión/fact).
- [ ] `VW_RUNS`, `VW_RUN_STEPS` y `ETL_ERROR` consultados para el mismo `RUN_ID`.
- [ ] `VW_DQ_RESULTS` y `STG_REJECT` capturados y explicados.
- [ ] Conteos de las seis tablas de staging y de `FCT_SALES` por fuente.
- [ ] `scripts/verify.sh` imprimió `VERIFICATION PASSED`.
- [ ] SCD2: una current por clave, fechas válidas, versión anterior/nueva de un caso modificado.
- [ ] Watermarks antes/después, con `LAST_RUN_ID` de la corrida.
- [ ] Hashes de archivos POS, logs, exports y manifiesto.
- [ ] Ningún `.env`, authfile, password, token o PII en la evidencia.
- [ ] Si no se ejecutó: el documento/entrevista lo dice explícitamente.

## 1. Evidencia de entorno y construcción

### 1.1 Versión y licencia

Capture:

- Versión de Information Server y fix pack:
  ```bash
  # Ajuste la ruta a su instalación; no invente una.
  /opt/IBM/InformationServer/Server/DSEngine/bin/dsjob -version 2>&1 || true
  # Si -version no existe en su versión, use la consola/Operations Console.
  ```
- Salida de `dsenv`/variables `DSHOME`, `DSDOMAIN` (sin passwords).
- Captura de Operations Console con versión, dominio y estado del engine.
- Captura de la pantalla de licencias/entitlement (sin claves de licencia).
- Lista de conectores instalados: Oracle Connector, ODBC, MySQL/PostgreSQL nativos si aplica. Si usa ODBC, versión del driver en cada nodo.

### 1.2 Proyecto, conexiones y parameter set

- Captura de Designer con el proyecto `NEXUS_DS` y la estructura de carpetas.
- Captura de las conexiones `CONN_ORACLE_NEXUS`, `CONN_MYSQL_CRM`, `CONN_POSTGRES_ERP` **sin password visible**.
- Captura de `PS_NEXUS_DAILY` con todos los parámetros y defaults.
- `dsjob -lparams <proyecto> JSQ_NEXUS_DAILY` (si su versión lo soporta) para demostrar los parámetros declarados.

### 1.3 Jobs compilados

Para cada job:

- Captura de Designer con el canvas completo y los nombres de stages.
- Captura/estado de compilación exitosa (`Compilation successful`).
- `dsjob -jobinfo <proyecto> <job>` mostrando que el job existe y está compilado.
- `dsjob -lstages <proyecto> <job>` y `dsjob -llinks <proyecto> <job>` (opcional, si su versión lo soporta) para demostrar stages/links.

Lista mínima:

```text
JOB_LD_CUSTOMER_CRM
JOB_LD_ORDER_ERP
JOB_LD_SALES_LEGACY
JOB_DW_DIM_CUSTOMER_SCD2
JOB_DW_DIM_PRODUCT_SCD2
JOB_DW_DIM_STORE_SCD1
JOB_DW_FACT_SALES
JOB_UTL_PREFLIGHT
JOB_UTL_PRUNE_STAGING
JOB_UTL_DQ_CHECKS
JOB_UTL_RECONCILE
JOB_UTL_UPDATE_WATERMARKS
JOB_UTL_END_RUN
JOB_UTL_FAIL_RUN
JSQ_NEXUS_DAILY
```

### 1.4 Export del proyecto/jobs

Exporte **después** de compilar y, idealmente, después de una ejecución exitosa.

**ISX del proyecto (recomendado en 11.7):**

```bash
# Ejemplo orientativo; ajuste rutas y quoting a su instalación.
# Use authfile (-af), nunca -p con password en el comando.
"$ISHOME/Clients/istools/cli/istool.sh" export \
  -domain "$DS_DOMAIN" \
  -af "$DS_AUTHFILE" \
  -archive "evidence/datastage/NEXUS_DS.isx" \
  -datastage ' "ds-engine-01/NEXUS_DS/\/\." '
```

Consulte `istool.sh export -help` en su instalación; la sintaxis exacta del selector de proyecto puede variar. Guarde también la salida del comando.

**XML/DSX por job (cliente Windows, si está disponible):**

```bat
dsexport /AF=C:\secure\nexus.auth ^
  /JOB=JSQ_NEXUS_DAILY /XML /NODEPENDENTS NEXUS_DS ^
  C:\evidence\JSQ_NEXUS_DAILY.xml
```

Notas:

- `dsexport` es cliente Windows en muchas instalaciones; el server Unix puede no exportar DSX. Use ISX/`istool` si es su caso.
- `/AF` (authfile) es una alternativa a `/D`/`/H`/`/U`; no combine authfile con dominio/host/usuario en la misma invocación.
- `/XML /JOB=...` exporta un job por archivo; repita para los 15 objetos o exporte el proyecto como ISX.
- No use `/P=password` en un script compartido; use `/AF=authfile`.
- Un XML/ISX que no se importó y compiló en el entorno destino no prueba que sea ejecutable.

### 1.5 Importación en un proyecto limpio (prueba de reproducibilidad)

Si afirma que el export es importable:

1. Cree un proyecto vacío `NEXUS_DS_IMPORT_TEST` (o uno de laboratorio).
2. Importe el ISX/DSX con `istool import`/`dsimport` y authfile.
3. Ajuste conexiones y parameter set al entorno de prueba.
4. Compile todos los jobs.
5. Ejecute una corrida controlada (idealmente full con datos sintéticos).
6. Capture el resultado y guarde el log.

Si no hizo esta prueba, diga “export generado, no probado en un proyecto limpio”; no afirme que es importable sin matices.

## 2. Evidencia de ejecución

### 2.1 Identificación de la corrida

```bash
RUN_ID=<id>
mkdir -p "evidence/datastage/$RUN_ID"
```

Capture:

```sql
SELECT RUN_ID, RUN_UUID, PIPELINE, RUN_MODE, STATUS, STARTED_AT, FINISHED_AT,
       DURATION_SEC, TRIGGERED_BY, HOST_NAME, OS_PID, GIT_COMMIT,
       ROWS_LOADED, ERROR_MESSAGE
  FROM NEXUS_CTL.VW_RUNS
 WHERE RUN_ID = &run_id;
```

Guarde como `run.txt`.

### 2.2 Salida del wrapper

```bash
DS_PROJECT="NEXUS_DS" DS_AUTHFILE="$HOME/.dsjob/nexus.auth" \
datastage/scripts/dsjob_run_nexus.sh \
  --run-id "$RUN_ID" --mode FULL --run-date 2026-12-12 \
  --dry-run | tee "evidence/datastage/$RUN_ID/dry_run.txt"

DS_PROJECT="NEXUS_DS" DS_AUTHFILE="$HOME/.dsjob/nexus.auth" \
datastage/scripts/dsjob_run_nexus.sh \
  --run-id "$RUN_ID" --mode FULL --run-date 2026-12-12 \
  2>&1 | tee "evidence/datastage/$RUN_ID/runner.txt"
```

Guarde también los archivos que el script crea en `DS_LOG_DIR`:

```text
dsjob_<RUN_ID>_*.log
jobinfo_before_<RUN_ID>_*.txt
jobinfo_after_<RUN_ID>_*.txt
logsum_<RUN_ID>_*.txt
logdetail_<RUN_ID>_*.txt
```

### 2.3 `dsjob` y Director

```bash
dsjob -domain "$DS_DOMAIN" -server "$DS_SERVER" -user "$DS_USER" \
  -jobinfo "$DS_PROJECT" JSQ_NEXUS_DAILY \
  | tee "evidence/datastage/$RUN_ID/jobinfo.txt"

dsjob -domain "$DS_DOMAIN" -server "$DS_SERVER" -user "$DS_USER" \
  -logsum "$DS_PROJECT" JSQ_NEXUS_DAILY \
  | tee "evidence/datastage/$RUN_ID/logsum.txt"

dsjob -domain "$DS_DOMAIN" -server "$DS_SERVER" -user "$DS_USER" \
  -logdetail "$DS_PROJECT" JSQ_NEXUS_DAILY \
  > "evidence/datastage/$RUN_ID/logdetail.txt"
```

Ajuste la sintaxis a su versión (`dsjob -help`). Si usa authfile, reemplace `-domain/-server/-user` por `-authfile`.

Capturas de Director:

- Grafo de `JSQ_NEXUS_DAILY` con todas las actividades y su estado.
- Detalle de una actividad de staging y una de dimensión/fact.
- Si hubo fallo: la actividad en rojo, el mensaje y el manejador de excepción.
- No recorte la captura de forma que oculte el `RUN_ID`, la hora o el nombre del job.

### 2.4 Logs de los jobs hijos

Para al menos un job de extracción, uno SCD2 y el fact:

```bash
for JOB in JOB_LD_CUSTOMER_CRM JOB_DW_DIM_CUSTOMER_SCD2 JOB_DW_FACT_SALES; do
  dsjob -domain "$DS_DOMAIN" -server "$DS_SERVER" -user "$DS_USER" \
    -logsum "$DS_PROJECT" "$JOB" \
    > "evidence/datastage/$RUN_ID/logsum_${JOB}.txt"
done
```

El `RUN_ID` debe aparecer en los parámetros/logs. Si no aparece, no puede asociar la ejecución a la corrida Oracle.

## 3. Evidencia Oracle de la misma corrida

### 3.1 Pasos y errores

```sql
SELECT STEP_ORDER, STEP_NAME, STATUS, STARTED_AT, FINISHED_AT,
       DURATION_SEC, ROWS_PROCESSED, MESSAGE
  FROM NEXUS_CTL.VW_RUN_STEPS
 WHERE RUN_ID = &run_id
 ORDER BY STEP_ORDER;

SELECT * FROM NEXUS_CTL.ETL_ERROR
 WHERE RUN_ID = &run_id
 ORDER BY CREATED_AT;
```

Guarde `steps.txt` y `errors.txt`.

### 3.2 DQ y cuarentena

```sql
SELECT RULE_CODE, ENTITY, SEVERITY, STATUS,
       RECORDS_CHECKED, RECORDS_FAILED, SAMPLE_KEYS
  FROM NEXUS_CTL.VW_DQ_RESULTS
 WHERE RUN_ID = &run_id
 ORDER BY RULE_CODE;

SELECT * FROM NEXUS_STG.STG_REJECT
 WHERE RUN_ID = &run_id
 ORDER BY REJECT_ID;
```

Guarde `dq.txt` y `rejects.txt`. Explique las reglas WARN y por qué son aceptables; no oculte las CRITICAL.

### 3.3 Conteos de staging y hechos

```sql
SELECT 'CUSTOMER' AS ENTITY, COUNT(*) AS N FROM NEXUS_STG.S_CUSTOMER WHERE BATCH_RUN_ID = &run_id
UNION ALL SELECT 'PRODUCT', COUNT(*) FROM NEXUS_STG.S_PRODUCT WHERE BATCH_RUN_ID = &run_id
UNION ALL SELECT 'STORE', COUNT(*) FROM NEXUS_STG.S_STORE WHERE BATCH_RUN_ID = &run_id
UNION ALL SELECT 'ORDER', COUNT(*) FROM NEXUS_STG.S_ORDER WHERE BATCH_RUN_ID = &run_id
UNION ALL SELECT 'ORDER_LINE', COUNT(*) FROM NEXUS_STG.S_ORDER_LINE WHERE BATCH_RUN_ID = &run_id
UNION ALL SELECT 'POS_SALES', COUNT(*) FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = &run_id;

SELECT SOURCE_SYSTEM, COUNT(*) AS FILAS, SUM(NET_AMOUNT) AS NETO
  FROM NEXUS_DW.FCT_SALES
 WHERE RUN_ID = &run_id
 GROUP BY SOURCE_SYSTEM
 ORDER BY SOURCE_SYSTEM;
```

Guarde `counts.txt` y `fact.txt`.

### 3.4 Reconciliación

```bash
scripts/verify.sh "$RUN_ID" | tee "evidence/datastage/$RUN_ID/verify.txt"
```

Debe terminar con `VERIFICATION PASSED`. Si no, guarde el error completo y explique la causa; no edite la salida.

Consulta adicional de unknown keys:

```sql
SELECT COUNT(*) AS UNKNOWN_KEYS
  FROM NEXUS_DW.FCT_SALES
 WHERE RUN_ID = &run_id
   AND (PRODUCT_KEY = -1 OR STORE_KEY = -1);
```

Debe ser 0.

### 3.5 SCD2

```sql
-- Una current por cliente/producto.
SELECT CUSTOMER_ID, COUNT(*) AS N
  FROM NEXUS_DW.DIM_CUSTOMER
 WHERE IS_CURRENT = 'Y'
 GROUP BY CUSTOMER_ID
HAVING COUNT(*) > 1;

SELECT PRODUCT_ID, COUNT(*) AS N
  FROM NEXUS_DW.DIM_PRODUCT
 WHERE IS_CURRENT = 'Y'
 GROUP BY PRODUCT_ID
HAVING COUNT(*) > 1;

-- Fechas coherentes.
SELECT COUNT(*) AS BAD_DATES
  FROM (SELECT VALID_FROM, VALID_TO FROM NEXUS_DW.DIM_CUSTOMER
        UNION ALL
        SELECT VALID_FROM, VALID_TO FROM NEXUS_DW.DIM_PRODUCT)
 WHERE VALID_FROM > VALID_TO;
```

Para un cliente/producto modificado en el incremental, capture la versión anterior `N` y la nueva `Y` con `VALID_FROM`, `VALID_TO`, `VERSION_NO` y `ROW_HASH`. Demuestre que el hash no cambió para una fila no modificada.

### 3.6 Watermarks

Antes y después del incremental:

```sql
SELECT SOURCE_SYSTEM, ENTITY, WATERMARK_VALUE, LAST_RUN_ID, UPDATED_AT
  FROM NEXUS_CTL.VW_WATERMARKS
 ORDER BY SOURCE_SYSTEM, ENTITY;
```

Guarde `watermarks_before.txt` y `watermarks_after.txt`. Debe verse que `LAST_RUN_ID` corresponde a la corrida y que el valor avanzó solo después de `VERIFICATION PASSED`.

## 4. Evidencia de archivos y hashes

### 4.1 POS

```bash
for f in data/pos/sales_pos_*.csv; do
  printf '%s  ' "$(sha256sum "$f" | awk '{print $1}')"
  printf '%s  ' "$(wc -l < "$f")"
  printf '%s\n' "$f"
done | tee "evidence/datastage/$RUN_ID/pos_files.txt"
```

Incluya solo los archivos usados en la corrida. Si usó un patrón full, documente qué archivos quedaron dentro y cuáles fuera.

### 4.2 Logs y exports

```bash
find "evidence/datastage/$RUN_ID" -type f -maxdepth 1 -print0 \
  | sort -z \
  | xargs -0 sha256sum \
  > "evidence/datastage/$RUN_ID/sha256.txt"
```

### 4.3 Manifiesto

Cree `evidence/datastage/$RUN_ID/manifest.txt` con:

```text
nexus_datastage_manifest
run_id=<RUN_ID>
run_mode=<FULL|INCREMENTAL>
run_date=<YYYY-MM-DD>
project=<DS_PROJECT>
domain=<DS_DOMAIN o authfile>
engine=<DS_SERVER>
information_server_version=<versión/fix pack>
oracle_connector_version=<versión>
odbc_driver_mysql=<versión>
odbc_driver_postgres=<versión>
started_at=<timestamp>
finished_at=<timestamp>
operator=<usuario>
git_commit=<commit del repo, si aplica>
job_sequence_status=<RUN OK/FAILED>
fact_rows=<conteo>
fact_net_clp=<neto>
verify=<VERIFICATION PASSED/FAILED>
exports:
  <sha256>  NEXUS_DS.isx
logs:
  <sha256>  runner.txt
  <sha256>  logsum.txt
  <sha256>  logdetail.txt
  <sha256>  steps.txt
  <sha256>  dq.txt
  <sha256>  verify.txt
```

No incluya passwords, authfiles, tokens ni PII. Los datos del repo son sintéticos; aun así, revise antes de compartir.

## 5. Qué NO sirve como evidencia

- Un script que imprima `DataStage job completed` sin ejecutar `dsjob`.
- Un diagrama, una spec o un canvas sin job compilado.
- Un XML/ISX escrito a mano, no importado/compilado.
- Capturas recortadas, editadas o sin `RUN_ID`/timestamp/nombre del job.
- Un log de `dsjob` de otra corrida, otro proyecto u otro entorno.
- Consultas Oracle de una corrida distinta a la del log.
- Un job que compila pero nunca se ejecutó (compilar no es ejecutar).
- Decir “funciona” sin reconciliación, sin DQ y sin conteos.
- Adjuntar `.env`, authfiles, passwords, tokens o dumps con PII.
- Presentar la ruta Bash como si fuera DataStage, o viceversa.

## 6. Cómo reproducir en un entorno licenciado

1. **Verifique requisitos:** Information Server 11.7+, parallel engine, Oracle Connector, ODBC/nativos, licencias, drivers, conectividad y certificación de Oracle 23ai/MySQL 8.4/PostgreSQL 16.
2. **Cree el proyecto** `NEXUS_DS` y las conexiones `CONN_*`; pruebe cada conexión con una consulta simple.
3. **Cree `PS_NEXUS_DAILY`** con los parámetros y defaults de `README.md`; deje `RUN_ID=0`/`RUN_DATE=1970-01-01` como centinelas.
4. **Construya los jobs** siguiendo `job-specs/`; compile cada uno y corrija warnings/errores.
5. **Aplique grants Oracle** para el usuario `NEXUS_DS` (README, sección 3.4) y valide `EXECUTE`/`SELECT`/`INSERT` con una consulta de prueba.
6. **Cree el `ETL_RUN`** con `START_RUN` y obtenga `RUN_ID`.
7. **Dry-run** del wrapper; revise el comando y los parámetros.
8. **Ejecute full** con datos sintéticos; capture logs, Director y Oracle.
9. **Ejecute incremental** con cambios de demo y POS de una fecha; capture SCD2, watermarks y reconciliación.
10. **Pruebe un fallo controlado** (por ejemplo, DQ crítica o archivo POS inválido) y demuestre que la secuencia aborta, no avanza watermarks y deja `ETL_RUN='FAILED'`.
11. **Exporte** ISX/XML después de compilar; si puede, importe en un proyecto limpio y recompile.
12. **Archive** la evidencia con hashes y manifiesto; revise que no haya secretos.

## 7. Paquete mínimo para entrevista

Si tiene pocos minutos, lleve:

1. Captura de Operations Console/Designer con versión y proyecto.
2. Captura del grafo de `JSQ_NEXUS_DAILY` compilado.
3. `runner.txt` + `jobinfo_after.txt` + `logsum.txt` de una corrida real.
4. `run.txt` + `steps.txt` + `verify.txt` con `VERIFICATION PASSED`.
5. `dq.txt` + `rejects.txt` explicados.
6. `counts.txt` + `fact.txt` + `watermarks_after.txt`.
7. Export ISX/XML y su hash.
8. Si no tiene entorno: diga “diseñado y revisado estáticamente; no ejecutado” y muestre el plan de la sección 6. No invente capturas ni logs.

## 8. Frase honesta para la entrevista

> “La ruta local Oracle + Bash + dashboard la ejecuté y tengo logs, reconciliación y hashes. La implementación DataStage está construida como especificación ejecutable y script de operación, pero no tengo licencia ni servidor Information Server en mi entorno personal, así que no la presento como ejecutada. Estos son los jobs, el orden, los parámetros y el checklist exacto para reproducirla en su entorno; en cuanto tenga acceso, la primera corrida y su evidencia se capturan con este mismo procedimiento.”

No diga “lo probé en DataStage” si solo lo diseñó. La honestidad sobre el alcance es parte de la competencia profesional.

## 9. Enlaces internos

- Arquitectura, requisitos, permisos y estado de verificación: [`README.md`](README.md).
- Secuencia y parámetros: [`job-specs/JSQ_NEXUS_DAILY.md`](job-specs/JSQ_NEXUS_DAILY.md).
- Jobs de extracción, dimensiones y hechos: [`job-specs/`](job-specs/).
- Operación del wrapper `dsjob`: [`scripts/README.md`](scripts/README.md).
- Script real: [`scripts/dsjob_run_nexus.sh`](scripts/dsjob_run_nexus.sh).
- Checklist de la ruta local: [`../docs/evidence-checklist.md`](../docs/evidence-checklist.md).

Enlaces pendientes de completar por el usuario en el entorno licenciado:

- URL/captura de Operations Console de su instalación (no hay una URL pública única).
- Ruta real de `dsenv` y de los binarios `dsjob`/`istool` en su engine.
- Ruta real del authfile y del directorio de logs/evidencia (fuera del repo).
- Export ISX/XML compilado y su hash; no se entrega un export inventado en este repositorio.
