-- Online Banking System.
\set ON_ERROR_STOP on

SELECT CONCAT('*** Output from script, run began at: ', NOW(), ' ***') AS msg \gset
\qecho :msg

SELECT CONCAT('*** PostgreSQL version: ', (SELECT version()), ' ***') AS msg \gset
\qecho :msg

-- LOCK 1: Protect Cluster Actions (Roles & Database Creation)
SET lock_timeout = :LOCK_TIMEOUT;
SELECT 'Confirmation: lock_timeout is set to ' || current_setting('lock_timeout') || '.';
SELECT pg_advisory_lock(:'LOCK_ID'::bigint);
\qecho Lock (:LOCK_ID) successfully acquired.

-- Define a temporary function in the pg_temp schema.
CREATE OR REPLACE FUNCTION pg_temp.does_db_exist(db_name TEXT)
RETURNS BOOLEAN
LANGUAGE PLPGSQL
AS $$
BEGIN
  -- Check if the database exists.
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_database WHERE datname = db_name) THEN
    RETURN true;
  ELSE
    RETURN false;
  END IF;
END;
$$;

SELECT pg_temp.does_db_exist(:'TARGET_DB_NAME')::TEXT AS db_exists \gset
\if :db_exists
  \qecho Database :'TARGET_DB_NAME' exists. Halting script execution...
  \q
\else
  -- Drop the temporary function; optional, it drops automatically when the session ends.
  DROP FUNCTION IF EXISTS pg_temp.does_db_exist;
\endif

/********************************************************************************************************************************
                                            *** DATABASE ROLES AND PRIVILEGES ***
********************************************************************************************************************************/
-- Read the tenant role name and password into session settings OUTSIDE the DO block (psql variables are not interpolated inside
-- $$ ... $$ bodies).
SET session.db_user = :'TARGET_USER';
\getenv USER_PWD TENANT_USER_PWD
SET session.db_user_pwd = :'USER_PWD';

-- DROP ROLE IF EXISTS :"TARGET_USER";
DO $$  -- A DO block executes entirely on the PostgreSQL database server.
DECLARE
  v_user TEXT := current_setting('session.db_user');
  v_pwd TEXT := current_setting('session.db_user_pwd');
BEGIN
  -- Dedicated least-privilege login role for this tenant database.
  EXECUTE format(
    'CREATE ROLE %I WITH LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE CONNECTION LIMIT -1 PASSWORD %L', v_user, v_pwd
  );
EXCEPTION
  WHEN duplicate_object THEN
    -- Keep password aligned on retries if the role already exists from a partial run.
    EXECUTE format(
      'ALTER ROLE %I WITH LOGIN PASSWORD %L', v_user, v_pwd);
    RAISE NOTICE 'Role "%" already exists, updated password...', v_user;
END
$$;
--
RESET session.db_user;
RESET session.db_user_pwd;

-- Grant the tenant role to admin_role with ADMIN so admin_user can both drop the DB and drop the role.
GRANT :"TARGET_USER" TO admin_role WITH ADMIN TRUE, INHERIT TRUE, SET TRUE;

/********************************************************************************************************************************
                                                     *** DATABASE ***
********************************************************************************************************************************/
CREATE DATABASE :"TARGET_DB_NAME"
WITH
  OWNER = :"TARGET_USER"
  ALLOW_CONNECTIONS = TRUE
  CONNECTION_LIMIT = -1  -- Unlimited connections.
  ENCODING = 'UTF8'
  LC_COLLATE = 'C.UTF8'  -- Determine the sort order of strings.
  LC_CTYPE = 'C.UTF8'  -- Define character classification rules.
  IS_TEMPLATE = FALSE  -- Only superusers or the database owner can clone the database.
  TEMPLATE = 'template0';
/********************************************************************************************************************************
                             *** DATABASE ROLES AND PRIVILEGES (Database-level privileges) ***
********************************************************************************************************************************/
-- Revoke default PUBLIC privileges first, then grant CONNECT to the admin_user role.
REVOKE ALL ON DATABASE :"TARGET_DB_NAME" FROM public;
GRANT CONNECT ON DATABASE :"TARGET_DB_NAME" TO :"TARGET_USER";

-- Connect to the database.
\c :TARGET_DB_NAME

SET lock_timeout = :LOCK_TIMEOUT;
SELECT pg_advisory_lock(:'LOCK_ID'::bigint);

-- Lock down public while still connected as the bootstrap superuser.
REVOKE CREATE ON SCHEMA public FROM public;

-- Switch to the tenant role so fin and all objects created below are owned by it.
SET ROLE :"TARGET_USER";

/********************************************************************************************************************************
                                                       *** SCHEMAS ***
********************************************************************************************************************************/
CREATE SCHEMA IF NOT EXISTS fin;

/********************************************************************************************************************************
                             *** DATABASE ROLES AND PRIVILEGES (Schema-level privileges) ***
********************************************************************************************************************************/
GRANT USAGE ON SCHEMA fin TO :"TARGET_USER";
ALTER DATABASE :"TARGET_DB_NAME" SET search_path TO fin, public;

/********************************************************************************************************************************
                                                      *** TABLES ***
********************************************************************************************************************************/

CREATE TABLE IF NOT EXISTS fin.migration_history(
  migration_name  TEXT PRIMARY KEY,
  applied_at      TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP
);




/***
Session-level advisory locks (pg_advisory_lock) are automatically released when the psql session closes, so both \q (early exit)
and normal script completion release the lock without needing an explicit pg_advisory_unlock.
***/
SELECT pg_advisory_unlock(:'LOCK_ID'::bigint);

\qecho Creation of the database :'TARGET_DB_NAME' and its objects was successful.

SELECT CONCAT('*** Output from script, run ended at: ', NOW(), ' ***') AS msg \gset
\qecho :msg
