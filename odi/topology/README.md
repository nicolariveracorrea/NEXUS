# Topología ODI para NEXUS

Esta guía describe la topología física/lógica que debe existir en ODI 12c/21c para ejecutar el pipeline NEXUS. Los nombres de servidores y esquemas son los de este repositorio; los nombres exactos de pantallas y opciones pueden variar entre 12c y 21c.

> **Estado:** diseño revisado contra `docker-compose.yml`, `sql/oracle/setup/01_users.sql.tpl`, `05_directory.sql`, `30_grants.sql` y los seeds. No ejecutado en una instalación ODI real.

---

## 1. Resumen de conexiones

| Componente | Data server ODI | Tecnología | Host/puerto del compose | Esquema/base | Usuario sugerido |
|---|---|---|---|---|---|
| Oracle NEXUS | `NEXUS_ORACLE` | Oracle | `oracle:1521`, servicio `FREEPDB1` | `NEXUS_STG`, `NEXUS_DW`, `NEXUS_CTL`, `NEXUS_ODI` | `NEXUS_ODI` para trabajo; `NEXUS_ETL` sólo lectura/paquetes |
| MySQL CRM | `NEXUS_MYSQL` | MySQL | `mysql:3306` | `crm` | `nexus` (no `root`) |
| PostgreSQL ERP | `NEXUS_PG` | PostgreSQL | `postgres:5432` | `erp` | `nexus` |
| POS / landing | `NEXUS_FILE` | File | filesystem del agente | `data/pos`, `data/landing` | usuario del agente |

Desde el host donde corre ODI Studio/agente, si las bases están publicadas en `127.0.0.1`:

- Oracle: `jdbc:oracle:thin:@//localhost:1521/FREEPDB1`
- MySQL: `jdbc:mysql://localhost:3306/crm`
- PostgreSQL: `jdbc:postgresql://localhost:5432/erp`

Desde otro contenedor en la red `nexus`, usar los nombres de servicio (`oracle`, `mysql`, `postgres`). No usar `127.0.0.1` dentro de un contenedor distinto: apuntaría al propio contenedor.

---

## 2. Data servers

### 2.1 `NEXUS_ORACLE`

| Propiedad | Valor |
|---|---|
| Nombre | `NEXUS_ORACLE` |
| Tecnología | Oracle |
| JDBC driver | `oracle.jdbc.OracleDriver` (ojdbc11 para 23ai; verificar certificación) |
| JDBC URL | `jdbc:oracle:thin:@//oracle:1521/FREEPDB1` |
| Usuario de trabajo | `NEXUS_ODI` |
| Usuario de sólo lectura/paquetes | `NEXUS_ETL` |
| Autenticación | credencial cifrada en el repositorio ODI o wallet; no texto plano en exports |

Propiedades recomendadas:

- `Array fetch size`: 500–1000 para staging; ajustar según memoria del agente.
- `Batch update size`: 500–1000; ODI genera inserts/merges por lotes.
- `Transaction isolation`: `READ COMMITTED` (Oracle por defecto). No usar `SERIALIZABLE` salvo prueba justificada.
- `Fetch size` para tablas grandes: no dejar 0; afecta al consumo de memoria del agente.
- Zona horaria: el compose usa `TZ=America/Santiago`. Los `TIMESTAMP` de staging no llevan zona; mantener una única zona en origen y destino y documentarla. Para comparar watermarks, usar el mismo formato `YYYY-MM-DD HH24:MI:SS` que usa el pipeline Bash.

Prueba mínima:

```sql
SELECT 1 FROM DUAL;
SELECT USER FROM DUAL;
SELECT COUNT(*) FROM NEXUS_STG.S_CUSTOMER;   -- 0 antes de la primera carga
SELECT COUNT(*) FROM NEXUS_DW.DIM_DATE;      -- > 3000 tras db-install
SELECT COUNT(*) FROM NEXUS_CTL.VW_RUNS;
```

### 2.2 `NEXUS_MYSQL`

| Propiedad | Valor |
|---|---|
| Nombre | `NEXUS_MYSQL` |
| Tecnología | MySQL |
| JDBC driver | `com.mysql.cj.jdbc.Driver` (Connector/J 8.x/9.x) |
| JDBC URL | `jdbc:mysql://mysql:3306/crm?useSSL=false&allowPublicKeyRetrieval=true&serverTimezone=America/Santiago&characterEncoding=UTF-8` |
| Usuario | `nexus` (definido por `MYSQL_USER` en `.env`) |
| Base | `crm` |

Notas:

- MySQL 8.4 usa `caching_sha2_password`. Para un laboratorio local sin TLS, `allowPublicKeyRetrieval=true` permite el handshake; en producción usar TLS y no habilitar esa opción a ciegas.
- El usuario `nexus` lo crea el entrypoint de MySQL con privilegios sobre `crm`; no usar `root` para ODI.
- El seed tiene 2.500 filas en `crm.customers`.
- La tabla tiene PK `customer_id`, unique `uk_customers_doc (doc_number)` e índice `ix_customers_updated (updated_at)`. El watermark incremental usa `updated_at`; el índice es importante.
- Codificación `utf8mb4`; el agente debe usar UTF-8 para no romper nombres con acentos.

Prueba mínima:

```sql
SELECT COUNT(*) FROM crm.customers;                 -- 250 en el seed
SELECT COUNT(*) FROM crm.customers
 WHERE updated_at >= '2026-01-01 00:00:00';
SELECT customer_id, doc_number, updated_at
  FROM crm.customers ORDER BY customer_id LIMIT 5;
```

### 2.3 `NEXUS_PG`

| Propiedad | Valor |
|---|---|
| Nombre | `NEXUS_PG` |
| Tecnología | PostgreSQL |
| JDBC driver | `org.postgresql.Driver` (42.x) |
| JDBC URL | `jdbc:postgresql://postgres:5432/erp?currentSchema=erp` |
| Usuario | `nexus` (definido por `POSTGRES_USER` en `.env`) |
| Esquema | `erp` |

Notas:

- `currentSchema=erp` evita tener que calificar cada tabla; si no se usa, los datastores deben llevar el esquema `erp`.
- Las tablas tienen `updated_at` e índices `ix_*_updated`; el incremental se basa en esa columna.
- `order_lines` no tiene `created_at`; sólo `updated_at`.
- `is_active` es `boolean`; en el mapping se convierte a `CHAR(1)` `'Y'/'N'`.
- `currency` es `char(3)` con default `'CLP'`.

Prueba mínima:

```sql
SELECT COUNT(*) FROM erp.stores;       -- 40
SELECT COUNT(*) FROM erp.products;     -- 800
SELECT COUNT(*) FROM erp.orders;       -- 4000
SELECT COUNT(*) FROM erp.order_lines;  -- 12058
SELECT COUNT(*) FROM erp.orders WHERE updated_at >= TIMESTAMP '2026-01-01 00:00:00';
```

### 2.4 `NEXUS_FILE`

| Propiedad | Valor |
|---|---|
| Nombre | `NEXUS_FILE` |
| Tecnología | File |
| Directorio de datos | ruta absoluta en el host del agente, por ejemplo `/opt/nexus/data` |
| Subdirectorios | `pos/` (archivos `sales_pos_YYYY-MM-DD.csv`), `landing/` (salida/preparación) |
| Codificación | UTF-8 |
| Separador | `|` |
| Fin de registro | newline |
| Cabecera | no |
| Campos vacíos | NULL |

**Importante:** la ruta `/nexus/landing` del contenedor Oracle no existe en el host del agente. El agente ODI debe montar o copiar los archivos a una ruta propia, por ejemplo `/opt/nexus/data/pos`. El modelo File apunta a esa ruta, no a `/nexus/landing`.

Prueba mínima:

```bash
ls -l /opt/nexus/data/pos/sales_pos_*.csv | tail
head -n 1 /opt/nexus/data/pos/sales_pos_2026-12-11.csv
# 2026-12-11|STxxx|SKU|qty|gross|discount|net|CLP|txn_count
```

---

## 3. Physical schemas

En ODI, un **physical schema** une un data server con un esquema/base y, opcionalmente, un directorio de trabajo. Se proponen estos:

| Physical schema | Data server | Esquema/base | Uso |
|---|---|---|---|
| `NEXUS_STG_PS` | `NEXUS_ORACLE` | `NEXUS_STG` | Tablas `S_*`, `STG_REJECT`; trabajo de ODI |
| `NEXUS_DW_PS` | `NEXUS_ORACLE` | `NEXUS_DW` | Dimensiones/hecho |
| `NEXUS_CTL_PS` | `NEXUS_ORACLE` | `NEXUS_CTL` | Auditoría, DQ, watermarks |
| `NEXUS_ODI_PS` | `NEXUS_ORACLE` | `NEXUS_ODI` | Work schema: `C$`, `I$`, `E$`, `J$`, tablas temporales |
| `NEXUS_ETL_PS` | `NEXUS_ORACLE` | `NEXUS_ETL` | Sólo si se ejecutan paquetes como ese usuario; no para DML directo |
| `NEXUS_CRM_PS` | `NEXUS_MYSQL` | `crm` | Fuente CRM |
| `NEXUS_ERP_PS` | `NEXUS_PG` | `erp` | Fuente ERP |
| `NEXUS_FILE_PS` | `NEXUS_FILE` | n/a | Directorio POS/landing |

El **work schema** de ODI (`NEXUS_ODI_PS`) es donde el agente crea las tablas temporales de integración y las tablas de error del CKM. Debe tener cuota y permisos de creación. No confundirlo con `NEXUS_STG`, que es el destino de negocio.

Si se usa el modo `DW_LOAD_IMPL=ODI`, el work schema también puede alojar las tablas de integración para `DIM_*` y `FCT_SALES`; los grants DML correspondientes están en el README principal.

---

## 4. Logical schemas

Los logical schemas son los nombres que usan los mappings y que se resuelven por contexto:

| Logical schema | Physical schema en `DEV` | Physical schema en `TEST/PROD` |
|---|---|---|
| `NEXUS_STG_LS` | `NEXUS_STG_PS` | el equivalente de cada entorno |
| `NEXUS_DW_LS` | `NEXUS_DW_PS` | idem |
| `NEXUS_CTL_LS` | `NEXUS_CTL_PS` | idem |
| `NEXUS_ODI_LS` | `NEXUS_ODI_PS` | idem |
| `NEXUS_CRM_LS` | `NEXUS_CRM_PS` | idem |
| `NEXUS_ERP_LS` | `NEXUS_ERP_PS` | idem |
| `NEXUS_FILE_LS` | `NEXUS_FILE_PS` | idem |

Regla: los mappings deben referenciar **logical schemas**, nunca nombres físicos hardcodeados. Así el mismo mapping corre en `DEV`, `TEST` y `PROD` cambiando sólo el contexto.

---

## 5. Contextos

Se proponen tres contextos. El código corto se pasa a `startscen.sh`/`startloadplan.sh` y al wrapper.

| Contexto | Uso | Oracle | MySQL | PostgreSQL | File | Agente |
|---|---|---|---|---|---|---|
| `DEV` | Desarrollo local | `NEXUS_ORACLE`/`localhost` | `NEXUS_MYSQL`/`localhost` | `NEXUS_PG`/`localhost` | `/opt/nexus/data` | `NEXUS_ODI_AGENT` |
| `TEST` | QA | servidor QA | servidor QA | servidor QA | `/srv/nexus/test` | agente QA |
| `PROD` | Producción | servidor productivo | servidor productivo | servidor productivo | `/srv/nexus/prod` | agente productivo |

Buenas prácticas:

- No reutilizar el contexto `GLOBAL` para producción; `GLOBAL` suele resolver a un entorno concreto y puede provocar accidentes.
- El contexto del load plan y el de cada Run Scenario step deben ser coherentes. Si un step no especifica contexto, hereda el del load plan.
- El agente que ejecuta el load plan debe resolver el contexto y tener conectividad a todas las fuentes.

---

## 6. Agentes

| Objeto | Nombre | Propósito |
|---|---|---|
| Physical agent | `NEXUS_ODI_AGENT` | Agente standalone que ejecuta sesiones y load plan |
| Logical agent | `NEXUS_ODI_LA` | Agente lógico usado por el load plan; se resuelve al physical en cada contexto |
| Agent URL | `http://<host>:20910/oraclediagent` | URL para `-AGENT_URL` |

Notas:

- Un load plan **no** se puede ejecutar con el agente interno de ODI Studio ("Local (No Agent)"); necesita un agente runtime. Ver la documentación de *Running Integration Processes*.
- `startloadplan.sh` en línea de comandos requiere `-AGENT_URL`; el load plan se ejecuta en ese agente.
- `startscen.sh` sin `-AGENT_URL` ejecuta un proceso Java local, no un agente real; ese proceso no se puede detener remotamente. Para operación real usar `-AGENT_URL`.
- `-NAME` en `startscen.sh` **no** es el nombre del agente físico: es una etiqueta para el agente local y se ignora si se usa `-AGENT_URL`. No confundir con `-AGENT_URL`. El wrapper lo documenta así.
- El agente debe tener los drivers JDBC en `userlib`/`drivers` y reiniciarse tras copiarlos. La ruta exacta depende de la instalación.
- El agente debe tener acceso de lectura/escritura a los directorios File y permisos para crear logs.

Prueba:

```bash
# En el host del agente, con ODI en el PATH o ruta absoluta
$ODI_INSTANCE/bin/startscen.sh -h
$ODI_INSTANCE/bin/startloadplan.sh -h
```

Y desde Studio/Topology, probar cada data server con la opción de test de conexión. Si el test de Studio funciona pero el agente falla, revisar drivers, variables de entorno del agente, firewall y resolución de nombres dentro del host del agente.

---

## 7. Credenciales por variable y seguridad

### 7.1 Variables de ejecución (no son credenciales de BD)

| Variable | Tipo | Uso |
|---|---|---|
| `RUN_ID` | numérica | ID de `NEXUS_CTL.ETL_RUN`; lo genera `PKG_ETL_AUDIT.START_RUN` |
| `RUN_MODE` | alfanumérica | `FULL` o `INCREMENTAL` |
| `RUN_DATE` | alfanumérica ISO | fecha POS `YYYY-MM-DD` |
| `RUN_TOKEN` | alfanumérica | token único para localizar el run recién creado |
| `DQ_CRITICAL` | numérica | cantidad de reglas DQ críticas fallidas |
| `POS_AVAILABLE` | alfanumérica | `Y/N` según exista archivo POS |
| `DW_LOAD_IMPL` | alfanumérica | `PACKAGE` (default) u `ODI` |
| `WM_*` | alfanumérica | watermarks leídos de `NEXUS_CTL.WATERMARK` |

### 7.2 Credenciales de data server

- Se almacenan cifradas en el master repository de ODI. En 12c/21c, usar la opción de credenciales/wallet disponible; los nombres exactos varían.
- No incluir contraseñas en descripciones, nombres de objetos, opciones de KM ni en el código de los mappings.
- Al exportar, si el export incluye datos cifrados, usar `-EXPORT_KEY` y custodiar la clave, o `-EXPORT_WITHOUT_CIPHER_DATA=YES` si se acepta que las credenciales no viajen. Verificar la sintaxis exacta de `OdiExportObject`/`OdiExportScen`.
- Para Oracle Wallet, las utilidades `orapki`/`mkstore` permiten crear y poblar la wallet; la ruta y el nombre del alias deben coincidir con la configuración del data server. No se incluyen comandos con contraseñas en este repo.

### 7.3 Usuarios de base de datos

- `NEXUS_ODI`: work schema y DML de staging. Password fuera del repo.
- `NEXUS_ETL`: usuario de ejecución existente, sólo SELECT/EXECUTE. No ampliarlo si se puede evitar.
- `nexus` (MySQL/PostgreSQL): usuario de aplicación creado por los contenedores; no usar `root`/`postgres`.
- `NEXUS_RO`: sólo lectura para dashboard; no usar para ODI.

### 7.4 Superficie de red

- El compose publica Oracle, MySQL y PostgreSQL en `127.0.0.1`; el agente ODI debe correr en el mismo host o usar un túnel/VPN. No exponer las bases a Internet.
- El agente ODI escucha en `20910` por defecto; si se publica, usar HTTPS y autenticación. No exponer el agente sin TLS.

---

## 8. Pruebas de conexión y aceptación de topología

### 8.1 Desde el agente

```bash
# Oracle
sqlplus -S NEXUS_ODI/"$NEXUS_ODI_PWD"@//localhost:1521/FREEPDB1 <<'SQL'
SELECT 1 FROM DUAL;
SELECT COUNT(*) FROM NEXUS_STG.S_CUSTOMER;
SQL

# MySQL
mysql -h 127.0.0.1 -P 3306 -u nexus -p"$MYSQL_PASSWORD" crm \
  -e "SELECT COUNT(*) AS customers FROM customers;"

# PostgreSQL
PGPASSWORD="$POSTGRES_PASSWORD" psql -h 127.0.0.1 -p 5432 -U nexus -d erp \
  -c "SELECT COUNT(*) AS orders FROM erp.orders;"

# File
test -r /opt/nexus/data/pos/sales_pos_2026-12-11.csv && echo OK
```

No pegar las contraseñas en el historial del shell; usar variables de entorno o `.pgpass`/wallet.

### 8.2 Desde ODI

1. Topology > Physical Architecture > Data Servers > seleccionar el servidor > Test Connection.
2. Repetir con el agente real (no sólo Studio). Si la UI no ofrece test desde agente, ejecutar un mapping trivial `SELECT 1 FROM DUAL` con el agente.
3. Probar reverse engineering de una tabla por modelo; si falla, revisar driver, permisos y `currentSchema`.
4. Probar un archivo POS con `head`/`wc -l`; si el agente no lo ve, el modelo File fallará aunque la conexión lógica exista.

### 8.3 Criterios de aceptación de topología

- [ ] Los cuatro data servers existen y prueban conexión desde el agente.
- [ ] Los siete logical schemas resuelven en `DEV`, `TEST` y `PROD`.
- [ ] `NEXUS_ODI` puede crear una tabla temporal y borrarla.
- [ ] `NEXUS_ODI` puede insertar y borrar en `NEXUS_STG.S_CUSTOMER` (sin tocar datos reales).
- [ ] `NEXUS_ODI` puede ejecutar `NEXUS_CTL.PKG_ETL_AUDIT`, `NEXUS_STG.PKG_DQ`, `NEXUS_STG.PKG_STG_ADMIN` y `NEXUS_DW.PKG_DWH_LOAD`.
- [ ] El agente ve el archivo POS y puede leerlo con la tecnología File.
- [ ] El agente tiene los tres drivers JDBC cargados y la versión correcta en el log.
- [ ] Las credenciales no aparecen en exports ni en logs.

---

## 9. Errores típicos y diagnóstico

| Síntoma | Causa probable | Acción |
|---|---|---|
| `ORA-00942` en un mapping | logical schema mal resuelto o grant faltante | Revisar contexto, physical schema y `GRANT` |
| `ORA-01031: insufficient privileges` al crear `C$` | `NEXUS_ODI` sin `CREATE TABLE`/cuota | Aplicar grants del README principal |
| MySQL `Public Key Retrieval is not allowed` | `allowPublicKeyRetrieval` ausente | Añadir en la URL sólo para lab local; en prod usar TLS |
| PostgreSQL `relation does not exist` | `currentSchema` ausente | Añadir `?currentSchema=erp` o calificar `erp.*` |
| File datastore no encuentra el archivo | ruta del contenedor Oracle vs host del agente | Montar/copiar a la ruta del agente |
| Load plan no arranca | se intentó con agente interno de Studio | Usar standalone agent y `-AGENT_URL` |
| `startscen.sh` no encuentra el repositorio | `odiparams.sh` del agente mal configurado | Revisar master/work repo, driver y credenciales |
| Error de driver | jar ausente o versión incompatible | Copiar driver certificado a `userlib`/`drivers` y reiniciar agente |

---

## 10. Lo que no se debe hacer

- No usar `SYSTEM`/`SYS` como usuario de ODI.
- No dar `DBA` a `NEXUS_ODI`; con los grants de objeto alcanza.
- No hardcodear contraseñas en mappings, KMs, load plans o scripts.
- No usar el contexto `GLOBAL` para producción.
- No asumir que el agente ve las mismas rutas que el contenedor Oracle.
- No afirmar que la topología fue probada si no se ejecutó el test desde el agente real.
