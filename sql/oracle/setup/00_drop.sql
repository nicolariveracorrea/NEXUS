-- NEXUS / Oracle 23ai - drop application schemas (DESTRUCTIVE)
-- Used only by `make db-reinstall`.
SET SERVEROUTPUT ON
SET DEFINE OFF

BEGIN
  FOR s IN (SELECT sid, serial#
              FROM v$session
             WHERE username LIKE 'NEXUS\_%' ESCAPE '\')
  LOOP
    EXECUTE IMMEDIATE 'ALTER SYSTEM KILL SESSION ''' || s.sid || ',' || s.serial# || ''' IMMEDIATE';
  END LOOP;

  FOR u IN (SELECT username
              FROM all_users
             WHERE username LIKE 'NEXUS\_%' ESCAPE '\')
  LOOP
    EXECUTE IMMEDIATE 'DROP USER ' || u.username || ' CASCADE';
    DBMS_OUTPUT.PUT_LINE('dropped user ' || u.username);
  END LOOP;
END;
/

-- The Free PDB ships without a USERS tablespace, so NEXUS uses its own.
-- Drop it after the schemas so a --force reinstall starts from a clean slate.
DECLARE
  v_count NUMBER;
BEGIN
  SELECT COUNT(*) INTO v_count
    FROM dba_tablespaces
   WHERE tablespace_name = 'NEXUS_DATA';

  IF v_count > 0 THEN
    EXECUTE IMMEDIATE 'DROP TABLESPACE NEXUS_DATA INCLUDING CONTENTS AND DATAFILES';
    DBMS_OUTPUT.PUT_LINE('dropped tablespace NEXUS_DATA');
  END IF;
END;
/
