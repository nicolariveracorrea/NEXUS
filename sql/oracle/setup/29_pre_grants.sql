-- ===========================================================================
-- NEXUS / grants required to COMPILE cross-schema packaged SQL.
-- Run after 12_dw_ddl.sql and 20_pkg_etl_audit.sql, before 21..24.
-- 30_grants.sql repeats these for the runtime users on purpose.
-- ===========================================================================
SET DEFINE OFF
WHENEVER SQLERROR EXIT SQL.SQLCODE

-- NEXUS_DW.PKG_DWH_LOAD (definer rights) reads staging.
GRANT SELECT ON NEXUS_STG.S_CUSTOMER   TO NEXUS_DW;
GRANT SELECT ON NEXUS_STG.S_PRODUCT    TO NEXUS_DW;
GRANT SELECT ON NEXUS_STG.S_STORE      TO NEXUS_DW;
GRANT SELECT ON NEXUS_STG.S_ORDER      TO NEXUS_DW;
GRANT SELECT ON NEXUS_STG.S_ORDER_LINE TO NEXUS_DW;
GRANT SELECT ON NEXUS_STG.S_POS_SALES  TO NEXUS_DW;

-- NEXUS_STG.PKG_DQ (definer rights) compares against current dimensions
-- and writes its audit trail through the control package.
GRANT SELECT ON NEXUS_DW.DIM_CUSTOMER TO NEXUS_STG;
GRANT SELECT ON NEXUS_DW.DIM_PRODUCT  TO NEXUS_STG;
GRANT SELECT ON NEXUS_DW.DIM_STORE    TO NEXUS_STG;
GRANT EXECUTE ON NEXUS_CTL.PKG_ETL_AUDIT TO NEXUS_STG;
