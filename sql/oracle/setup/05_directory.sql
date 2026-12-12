-- ===========================================================================
-- NEXUS / landing directory for external tables
-- The host ./data/landing folder is mounted read-write because Oracle creates
-- its external-table log/bad files in the default directory. Data files are
-- still produced by the trusted Bash extractor; the directory is local-only.
-- ===========================================================================
SET DEFINE OFF
WHENEVER SQLERROR EXIT SQL.SQLCODE

CREATE OR REPLACE DIRECTORY NEXUS_LANDING AS '/nexus/landing';
GRANT READ, WRITE ON DIRECTORY NEXUS_LANDING TO NEXUS_STG;
