-- ===========================================================================
-- NEXUS application tablespace (PDB FREEPDB1)
-- The Oracle Free "lite" image does not create a USERS tablespace in the PDB.
-- ===========================================================================
SET DEFINE OFF
WHENEVER SQLERROR EXIT SQL.SQLCODE

CREATE TABLESPACE NEXUS_DATA
  DATAFILE '/opt/oracle/oradata/FREE/FREEPDB1/nexus_data01.dbf'
  SIZE 100M
  AUTOEXTEND ON NEXT 50M MAXSIZE 8G;
