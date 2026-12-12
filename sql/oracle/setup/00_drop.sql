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
