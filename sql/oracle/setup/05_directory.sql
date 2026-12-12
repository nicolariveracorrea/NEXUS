-- ===========================================================================
-- NEXUS / landing directory for external tables
-- The host ./data/landing folder is mounted read-only at /nexus/landing.
-- ===========================================================================
SET DEFINE OFF
WHENEVER SQLERROR EXIT SQL.SQLCODE

CREATE OR REPLACE DIRECTORY NEXUS_LANDING AS '/nexus/landing';
GRANT READ ON DIRECTORY NEXUS_LANDING TO NEXUS_STG;
