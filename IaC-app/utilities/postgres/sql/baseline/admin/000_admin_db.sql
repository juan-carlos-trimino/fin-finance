-- Online Admin.
-- FORCE psql to immediately exit and close the session if ANY error occurs.
-- This ensures the session lock is never left hanging on a dead connection!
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

/***
Execute the function and pipe the result to a psql variable.
For numbers, identifiers, and table names do not use single quotes (:var-name); for text strings, wrap the variable in single quotes
(:'var-name') to automatically escape text safely.
In PostgreSQL, TRUE and FALSE are both keywords and actual literal values of the boolean data type. However, PostgreSQL displays
boolean values as 't' and 'f' by default in query outputs (such as in the command-line client psql). To assign a proper boolean
value using \gset, explicitly cast the function call to 'text' or 'varchar' in the SQL statement. This ensures psql stores the
string "t" or "f" instead of a raw boolean type.
***/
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
/***
A Postgres cluster refers to the individual server/instance that's running and hosting (a cluster of) databases. It does not mean
that multiple servers are setup in a multi-node environment.

A ROLE exists at the cluster level. By convention, a ROLE that allows login is considered a user, and a role that is not allowed
to login is a group.

In highly concurrent environments, checking for a role's existence right before creating it can cause a race condition. You can
instead try to create the user unconditionally and safely intercept the duplicate_object error.
***/
DO $$  -- A DO block executes entirely on the PostgreSQL database server.
BEGIN
  -- Since CREATE ROLE defaults to NOLOGIN, this role can't connect to the database, which is perfect for a group role.
  -- CONNECTION LIMIT -1 (unlimited, bounded by PostgreSQL's global max_connections).
  CREATE ROLE admin_role WITH NOLOGIN NOINHERIT NOSUPERUSER CREATEROLE NOCREATEDB CONNECTION LIMIT -1;
EXCEPTION
  WHEN duplicate_object THEN
    RAISE NOTICE 'Role "admin_role" already exists, skipping...';
END
$$;

-- Read the environment variable directly into a psql variable (no CLI args needed).
\getenv USER_PWD POSTGRES_ADMIN_PASSWORD
-- Interpolate the psql variable OUTSIDE the DO block into a session setting (Do Not Substitute Inside DO $$ ... $$ Blocks).
SET session.user_pwd = :'USER_PWD';
-- Create individual users.
DO $$  -- The anonymous block executes procedural logic directly on the server.
BEGIN
  EXECUTE format(
    'CREATE ROLE admin_user WITH LOGIN INHERIT PASSWORD %L NOSUPERUSER NOCREATEROLE NOCREATEDB CONNECTION LIMIT -1 IN ROLE admin_role;',
    -- Read and safely quote it INSIDE the DO block using format('%L', ...)
    current_setting('session.user_pwd')
  );
EXCEPTION
  WHEN duplicate_object THEN
    RAISE NOTICE 'Role "admin_user" already exists, skipping...';
END
$$;
-- Ensures the plaintext password does not sit in the session's custom GUC settings for the rest of the script.
RESET session.user_pwd;
-- Required on both brand-new installs and re-runs so every session starts as admin_role.
ALTER ROLE admin_user SET role = 'admin_role';

/********************************************************************************************************************************
                                                     *** DATABASE ***
********************************************************************************************************************************/
CREATE DATABASE :"TARGET_DB_NAME"
WITH
  OWNER = admin_role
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
GRANT CONNECT ON DATABASE :"TARGET_DB_NAME" TO admin_user;

-- Connect to the database; instantly unlocks Lock 1.
\c :"TARGET_DB_NAME"

/***
LOCK 2: Protect baseline schema actions inside the target database.
Lock 1 lived in the postgres database (defaultDb), and Lock 2 lives inside :"TARGET_DB_NAME".

What happens in the brief gap during \c :"TARGET_DB_NAME"
* Between Lock 1 release and Lock 2 acquire: When \c :"TARGET_DB_NAME" closes the session on postgres and opens a new session on
  :"TARGET_DB_NAME", there is a tiny window before Lock 2 is acquired. If a second runner for the same database sneaks in during
  that window:
  * If runner B is also running 000_*.sql, it acquires Lock 1 on postgres, sees does_db_exist(:'TARGET_DB_NAME') is already true,
    and exits cleanly with \q.
  * If runner B is already running 001_*.sql against :"TARGET_DB_NAME", it either grabs :'LOCK_ID'::bigint first (making runner A
    wait up to 5s on Lock 2, or exit with 55P03 on timeout) or waits until runner A finishes Lock 2. Making the baseline DDL
    inside 000_*.sql idempotent (CREATE SCHEMA IF NOT EXISTS fin;, CREATE TABLE IF NOT EXISTS fin.migration_history ...;) ensures
    even that rare overlap leaves the database in the exact same state.
***/
SET lock_timeout = :LOCK_TIMEOUT;
SELECT pg_advisory_lock(:'LOCK_ID'::bigint);

/***
Notice that you removed ALL privileges from 'public' at the database level, but not at the schema level of the database. If you
remove all privileges from the schema as well, then normal Postgres commands would not work for many users without resetting
additional privileges.
Note that starting with Postgres 15 the 'public' role can NO longer create anything by default, regardless of the schema.

Lock down public while still connected as the bootstrap superuser.
***/
REVOKE CREATE ON SCHEMA public FROM public;

/***
Set the session to the new role. The role that is in force at the time of an object creation will own the object. Essentially,
the owner of an object is analogous to a superuser of that object.
***/
SET ROLE admin_role;

/********************************************************************************************************************************
                                                       *** EXTENSION ***
*********************************************************************************************************************************
To use bcrypt in Postgres, you can utilize the pgcrypto extension. This extension provides the crypt() and gen_salt() functions
necessary for secure password hashing and verification within SQL. Enable the extension in your specific database by running
the following SQL command.
***/
CREATE EXTENSION IF NOT EXISTS pgcrypto;

/********************************************************************************************************************************
                                                       *** SCHEMAS ***
********************************************************************************************************************************/
CREATE SCHEMA IF NOT EXISTS fin;
/********************************************************************************************************************************
                             *** DATABASE ROLES AND PRIVILEGES (Schema-level privileges) ***
********************************************************************************************************************************/
GRANT USAGE ON SCHEMA fin TO admin_role;
/***
Set the search path to look for objects in your schema.
The role must have been granted USAGE privileges on your schema, otherwise the path will be ignored for your schema.
Setting the search path at the role level will override the database-wide defaults set by ALTER DATABASE.
If you need all users in a group to share the same search_path, use the following:
 Set at the Database Level: Apply the search_path to the database itself, so every new connection defaults to it.
***/
--ALTER ROLE admin_role SET search_path = fin;
ALTER DATABASE :"TARGET_DB_NAME" SET search_path TO fin, public;

/********************************************************************************************************************************
                                                       *** COLLATIONS ***
********************************************************************************************************************************/
/***
It allows Postgres to compare and sort text while completely ignoring both uppercase/lowercase differences and accent marks
(like e, é, è, and Ê will all be treated as the exact same letter).

-------------------
Parameter Breakdown
-------------------
* PROVIDER = icu
  This tells Postgres to use the ICU (International Components for Unicode) library instead of the standard operating system
  (libc). ICU is required here because standard OS collations usually cannot handle complex rules like advanced case-and-accent
  insensitivity.
* LOCALE = 'und-u-ks-level1'
  This is a special Unicode locale string that defines the sorting strength:
    * und: Short for "undetermined" (or root). It means it uses generic, universal Unicode sorting rules rather than rules tied
      to a specific country or language (like French or German).
    * -u-: Signals the start of Unicode locale extensions. Everything that comes after -u- overrides the default sorting and
       formatting behavior of the base locale.
    * ks-level1: Sets the Collation Strength to Level 1 (Primary). At Level 1, ICU only looks at the base alphabet letters. It
      ignores Level 2 (accents) and Level 3 (case).
* DETERMINISTIC = false
  By default, Postgres collations are deterministic, meaning strings are only equal if their exact byte-by-byte data is identical.
  Setting this to false allows Postgres to say that 'Cafe' and 'café' are deterministically equal, even though their underlying
  bytes are different. This is what enables you to use standard operators like = or LIKE for case/accent-insensitive matching.
***/
-- Create the non-deterministic ICU collation.
CREATE COLLATION IF NOT EXISTS fin.euro_case_insensitive(
  PROVIDER = icu,
  LOCALE = 'und-u-ks-level1',  -- Ignore both case and accents.
  DETERMINISTIC = false
);

/********************************************************************************************************************************
                                                      *** TABLES ***
********************************************************************************************************************************/
/***
Postgres requires the referenced parent table to exist before any child table defines a FOREIGN KEY pointing to it.

Make fin.credentials the parent identity table and let fin.customers and fin.tenants be optional 1:0..1 child tables referencing
fin.credentials(id). That way, a system admin account only needs a row in fin.credentials, with zero fake 'n/a' names or dummy
birth_date values polluting fin.customers.
***/
CREATE TABLE IF NOT EXISTS fin.credentials(
  /***
  Do Not Duplicate the Primary Key: If id is already your PRIMARY KEY, Postgres automatically maintains a unique B-tree index
  on (id).
  Upgrade Instead of Duplicating: Instead of keeping both a plain PRIMARY KEY (id) index and a separate covering index on
  (id) INCLUDE (col1, col2), you can define the INCLUDE columns directly on the primary key constraint so Postgres only
  maintains one index for both lookups and deletes, updates, inserts.
  ***/
  id               INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_name        TEXT NOT NULL
                     CONSTRAINT uq_credentials_user_name UNIQUE
                     CONSTRAINT check_user_name
                       CHECK(TRIM(user_name) <> ''),
  password_hash    TEXT NOT NULL
                     CONSTRAINT check_password_hash
                       CHECK(TRIM(password_hash) <> ''),
  email            TEXT NOT NULL
                     CONSTRAINT uq_credentials_email UNIQUE
                     CONSTRAINT check_email
                       CHECK(TRIM(email) <> ''),
  is_admin         BOOLEAN NOT NULL DEFAULT FALSE,
  -- Store only failed attempts to save space and speed up queries. This is effective for simple
  -- throttling.
  failed_attempts  INT NOT NULL DEFAULT 0,
  -- When tracking the last attempt time for a task, the initial value should generally be set to
  -- NULL to represent that an attempt has not yet occurred.
  created_at       TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP,
  last_attempt     TIMESTAMP WITH TIME ZONE DEFAULT NULL
);

-- Seed default admin.
INSERT INTO fin.credentials(
  user_name,
  password_hash,
  is_admin,
  email)
VALUES(
  'admin',
  crypt('admin', gen_salt('bf', 10)),
  TRUE,
  'admin@admin.com')
ON CONFLICT (user_name) DO NOTHING;

CREATE INDEX IF NOT EXISTS idx_credentials_users_slider_pagination
  ON fin.credentials
  USING btree(user_name COLLATE fin.euro_case_insensitive ASC,
              user_name ASC,
              id ASC);
ANALYZE fin.credentials;

-- fin.customers has a one-to-zero or one-to-one (1:0..1) relationship with fin.credentials; technically a credentials row can exist
-- before its customers row is inserted.
CREATE TABLE IF NOT EXISTS fin.customers(
  /***
  A column can be both a primary key (PK) and a foreign key (FK) in a database table. This design is used to represent a
  one-to-one or one-to-zero relationship between two tables, ensuring that for every row in the child table there is exactly one
  corresponding row in the parent table.
  ***/
  id            INT  -- PK and FK.
                  CONSTRAINT fk_customers_to_credentials
                    REFERENCES fin.credentials(id)
                    ON DELETE CASCADE,
  first_name    TEXT NOT NULL
                  -- Block empty strings ('') and strings with only blanks (' ').
                  CONSTRAINT check_first_name
                    CHECK(TRIM(first_name) <> ''),
  middle_name   TEXT,
  last_name     TEXT NOT NULL
                  CONSTRAINT check_last_name
                    CHECK(TRIM(last_name) <> ''),
  birth_date    DATE NOT NULL  --YYYY-MM-DD
                  CONSTRAINT check_birth_date
                    CHECK(birth_date > '1899-12-31'),
  gender        TEXT NOT NULL,
  address1      TEXT NOT NULL
                  CONSTRAINT check_address1
                    CHECK(TRIM(address1) <> ''),
  address2      TEXT,
  city          TEXT NOT NULL
                  CONSTRAINT check_city
                    CHECK(TRIM(city) <> ''),
  county        TEXT,
  state         TEXT NOT NULL
                  CONSTRAINT check_state
                    CHECK(TRIM(state) <> ''),
  country       TEXT NOT NULL
                  CONSTRAINT check_country
                    CHECK(TRIM(country) <> ''),
  zip_code      TEXT,
  phone         TEXT NOT NULL
                  CONSTRAINT check_phone
                    CHECK(TRIM(phone) <> ''),
  /***
  https://www.postgresql.org/docs/current/datatype-datetime.html
  This stores date and time along with time zone information. PostgreSQL automatically converts the
  timestamp to UTC for storage and adjusts it back based on the current time zone settings when
  queried. 8 bytes in length.
  ***/
  created_at    TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at    TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP,
  -- Postgres creates automatically one unique covering B-tree index named idx_customer_covering.
  CONSTRAINT idx_customer_covering
    PRIMARY KEY (id)
    INCLUDE(first_name, middle_name, last_name)
);

-- fin.tenants has a one-to-zero or one-to-one (1:0..1) relationship with fin.customers; technically a customer row can exist
-- before its tenants row is inserted.
CREATE TABLE IF NOT EXISTS fin.tenants(
  /***
  A foreign key is a column or a set of columns in a database table (the child table) that refers a unique constraint in another
  table (the parent table) establishing a link between the two.
  ***/
  id                 INT PRIMARY KEY  -- PK and FK.
                       CONSTRAINT fk_tenants_to_credentials
                         REFERENCES fin.credentials(id)
                         ON DELETE CASCADE,
  /***
  A column defined with a DEFAULT value and a CHECK constraint still needs an explicit NOT NULL constraint if you want to prevent
  NULL values.
  Here's why:
  DEFAULT Constraint: This constraint only applies if no value is provided during an INSERT operation. If you explicitly INSERT a
  NULL value into a column, the default value is bypassed, and the NULL is inserted (unless NOT NULL is present).
  CHECK Constraint: In SQL, any comparison involving a NULL value evaluates to UNKNOWN, not TRUE or FALSE. A CHECK constraint
  only fails if the condition evaluates to FALSE. If it evaluates to TRUE or UNKNOWN (due to a NULL value), the constraint is
  satisfied and the NULL is accepted.
  NOT NULL Constraint: This is the only constraint specifically designed to enforce the presence of data and prohibit NULL values
  in a column.
  ***/
  slug                TEXT NOT NULL
                        -- Length between 3 and 63 characters.
                        CONSTRAINT check_tenants_slug_length
                          -- Cap slugs at 63 characters because DNS limits every individual subdomain label to 63 octets
                          -- (RFC 1035 / RFC 1123).
                          CHECK(char_length(slug) BETWEEN 3 AND 63)
                        -- Lowercase alphanumeric + single hyphens, cannot start/end with hyphen.
                        CONSTRAINT check_tenants_slug_format
                          CHECK(slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$')
                        -- Cannot be purely numeric.
                        CONSTRAINT check_tenants_slug_not_numeric
                          CHECK(slug !~ '^[0-9]+$'),
                        -- Block Punycode and reserved environment prefixes/suffixes directly.
                        CONSTRAINT check_tenants_slug_blocked_patterns
                          CHECK(slug !~ '^(xn--|staging-|dev-|test-|prod-|internal-)' AND slug !~ '(-admin|-system)$'),
  db_name             TEXT NOT NULL
                        CONSTRAINT uq_tenants_db_name
                          UNIQUE
                        CONSTRAINT check_tenants_db_name
                          CHECK(TRIM(db_name) <> ''),
  db_user             TEXT NOT NULL
                        CONSTRAINT uq_tenants_db_user
                          UNIQUE
                        CONSTRAINT check_tenants_db_user
                          CHECK(db_user ~ '^[a-z_][a-z0-9_]{0,62}$' AND db_user NOT LIKE 'pg\_%' ESCAPE '\'),
  display_name        TEXT NOT NULL,
  status              TEXT NOT NULL DEFAULT 'pending'
                        CONSTRAINT check_tenants_status
                          CHECK(status IN ('pending', 'active', 'suspended', 'disabled')),
  db_pwd_ciphertext   TEXT,
  db_pwd_key_version  SMALLINT NOT NULL DEFAULT 1
                        CONSTRAINT check_tenants_db_pwd_key_version
                          CHECK(db_pwd_key_version > 0),
  /***
  https://www.postgresql.org/docs/current/datatype-datetime.html
  This stores date and time along with time zone information. PostgreSQL automatically converts the timestamp to UTC for storage
  and adjusts it back based on the current time zone settings when queried. 8 bytes in length.
  Postgres applies DEFAULT CURRENT_TIMESTAMP exclusively during INSERT statements and never re-evaluates it on UPDATE.
  ***/
  created_at          TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at          TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP,
  -- Postgres only allows the INCLUDE clause on table-level UNIQUE (or PRIMARY KEY) constraints or standalone CREATE UNIQUE INDEX
  -- statements -- not inline on a column definition.
  CONSTRAINT idx_tenants_slug_covering
    UNIQUE (slug)
    INCLUDE (id, db_name, db_user, status),
  -- An 'active' row can never exist without an encrypted role password.
  CONSTRAINT check_tenants_active_requires_db_pwd
    CHECK(status <> 'active' OR (db_pwd_ciphertext IS NOT NULL AND db_pwd_ciphertext <> ''))
);

/***
Lookup table for exact reserved words and retired tenant slugs.

If you allow tenants to change their slug later, immediately insert their old slug into reserved_slugs (or a tenant_slug_history
table checked by the same trigger) inside the update transaction. This prevents another tenant from claiming an abandoned slug
and intercepting bookmarks, webhooks, or emails meant for the original tenant.
***/
CREATE TABLE IF NOT EXISTS fin.reserved_slugs(
  slug        TEXT PRIMARY KEY
                CONSTRAINT check_reserved_slug_lowercase
                  CHECK(slug = lower(slug)),
  reason      TEXT NOT NULL
                CONSTRAINT check_reserved_slug_reason
                  CHECK(
                    reason IN (
                      'infrastructure',
                      'auth_security',
                      'admin_billing',
                      'brand_legal',
                      'retired_tenant'
                    )
                  ),
  created_at  TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- Seed initial reserved words.
INSERT INTO fin.reserved_slugs(
  slug,
  reason)
VALUES
  -- Infrastructure & DNS
  ('abuse', 'infrastructure'),
  ('api', 'infrastructure'),
  ('app', 'infrastructure'),
  ('assets', 'infrastructure'),
  ('cdn', 'infrastructure'),
  ('files', 'infrastructure'),
  ('ftp', 'infrastructure'),
  ('health', 'infrastructure'),
  ('hostmaster', 'infrastructure'),
  ('imap', 'infrastructure'),
  ('mail', 'infrastructure'),
  ('media', 'infrastructure'),
  ('metrics', 'infrastructure'),
  ('noreply', 'infrastructure'),
  ('pop', 'infrastructure'),
  ('postmaster', 'infrastructure'),
  ('smtp', 'infrastructure'),
  ('ssh', 'infrastructure'),
  ('static', 'infrastructure'),
  ('status', 'infrastructure'),
  ('webmaster', 'infrastructure'),
  ('ws', 'infrastructure'),
  ('wss', 'infrastructure'),
  ('www', 'infrastructure'),
   -- Auth & Security
  ('auth', 'auth_security'),
  ('callback', 'auth_security'),
  ('login', 'auth_security'),
  ('logout', 'auth_security'),
  ('oauth', 'auth_security'),
  ('password', 'auth_security'),
  ('register', 'auth_security'),
  ('reset', 'auth_security'),
  ('root', 'auth_security'),
  ('saml', 'auth_security'),
  ('security', 'auth_security'),
  ('signin', 'auth_security'),
  ('signout', 'auth_security'),
  ('signup', 'auth_security'),
  ('sso', 'auth_security'),
  ('system', 'auth_security'),
  ('token', 'auth_security'),
  ('verify', 'auth_security'),
  /***
  It's lowercase, so it passes CHECK(slug = lower(slug)) on fin.reserved_slugs. Even though
  check_tenants_slug_format (^[a-z0-9]+(?:-[a-z0-9]+)*$) already rejects dots on tenants, keeping .well-known in the table
  documents why it's blocked if you ever loosen that regex later.
  ***/
  ('.well-known', 'auth_security'),
  -- Admin & Billing
  ('admin', 'admin_billing'),
  ('administrator', 'admin_billing'),
  ('billing', 'admin_billing'),
  ('checkout', 'admin_billing'),
  ('enterprise', 'admin_billing'),
  ('help', 'admin_billing'),
  ('invoices', 'admin_billing'),
  ('payments', 'admin_billing'),
  ('plans', 'admin_billing'),
  ('pricing', 'admin_billing'),
  ('root', 'admin_billing'),
  ('support', 'admin_billing'),
  ('sysadmin', 'admin_billing'),
  ('system', 'admin_billing'),
  -- Brand & Legal
  ('about', 'brand_legal'),
  ('account', 'brand_legal'),
  ('blog', 'brand_legal'),
  ('careers', 'brand_legal'),
  ('contact', 'brand_legal'),
  ('dashboard', 'brand_legal'),
  ('docs', 'brand_legal'),
  ('documentation', 'brand_legal'),
  ('home', 'brand_legal'),
  ('index', 'brand_legal'),
  ('jobs', 'brand_legal'),
  ('legal', 'brand_legal'),
  ('orgs', 'brand_legal'),
  ('press', 'brand_legal'),
  ('privacy', 'brand_legal'),
  ('profile', 'brand_legal'),
  ('settings', 'brand_legal'),
  ('terms', 'brand_legal'),
  ('tenants', 'brand_legal'),
  ('tos', 'brand_legal'),
  ('users', 'brand_legal')
ON CONFLICT (slug) DO NOTHING;

/***
fin.tenant_slug_redirects has a one-to-many (1:N) relationship with fin.tenants.
Because tenant_id is only marked NOT NULL (not PRIMARY KEY or UNIQUE), one row in fin.tenants can match many rows in
fin.tenant_slug_redirects. That's what you want here: if tenant 42 renames from 'acme' to 'acme-labs' and later to 'acme-global',
both 'acme' and 'acme-labs' can point back to tenant_id = 42.
***/
CREATE TABLE IF NOT EXISTS fin.tenant_slug_redirects(
  old_slug    TEXT PRIMARY KEY
                CONSTRAINT check_tenant_slug_redirects_lowercase
                  CHECK (old_slug = lower(old_slug)),
  tenant_id   INT NOT NULL  -- FK
                CONSTRAINT fk_tenant_slug_redirects_to_tenants
                  REFERENCES fin.tenants(id)
                  ON DELETE CASCADE,
  retired_at  TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE INDEX IF NOT EXISTS idx_tenant_slug_redirects_tenant_id
  ON fin.tenant_slug_redirects(tenant_id);

CREATE TABLE IF NOT EXISTS fin.migration_history(
  migration_name  TEXT PRIMARY KEY,
  applied_at      TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP
);

/********************************************************************************************************************************
                             *** DATABASE ROLES AND PRIVILEGES (Table-level privileges) ***
********************************************************************************************************************************/
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA fin TO admin_role;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA fin TO admin_role;

/***
Privileges are only granted/revoked for objects in existence at the time of the GRANT/REVOKE. ALTER DEFAULT PRIVILEGES allows you
to set the privileges that will be applied to objects created in the future. (It does not affect privileges assigned to
already-existing objects.) Privileges can be set globally (i.e., for all objects created in the current database), or just for
objects created in specified schemas.
***/
ALTER DEFAULT PRIVILEGES IN SCHEMA fin
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO admin_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA fin
GRANT USAGE, SELECT ON SEQUENCES TO admin_role;

/********************************************************************************************************************************
                                             *** FUNCTIONS/STORED PROCEDURES ***
********************************************************************************************************************************/
CREATE OR REPLACE PROCEDURE fin.register_pending_tenant(
  IN p_user_name TEXT,
  IN p_password TEXT,
  IN p_first_name TEXT,
  IN p_middle_name TEXT,
  IN p_last_name TEXT,
  IN p_birth_date DATE,
  IN p_gender CHAR,
  IN p_address1 TEXT,
  IN p_address2 TEXT,
  IN p_city TEXT,
  IN p_county TEXT,
  IN p_state TEXT,
  IN p_country TEXT,
  IN p_zip_code TEXT,
  IN p_email TEXT,
  IN p_phone TEXT,
  IN p_base_slug TEXT,
  IN p_db_prefix TEXT,
  IN p_correlation_id TEXT DEFAULT '-1',
  INOUT o_tenant_id INT DEFAULT NULL,
  INOUT o_slug TEXT DEFAULT NULL,
  INOUT o_db_name TEXT DEFAULT NULL,
  INOUT o_db_user TEXT DEFAULT NULL
)
LANGUAGE PLPGSQL
/***
This delimits the SP body using dollar-quoted string constants, which avoids the need to escape single quotes within the code.
***/
AS $$
DECLARE
  v_attempt INT := 0;
  v_candidate TEXT := p_base_slug;
  v_pwd_hash TEXT;
  v_suffix TEXT;
  v_err_cname TEXT;
  v_err_state TEXT;
  v_db_part TEXT;
--This block encloses the executable logic of the stored procedure's body.
BEGIN
  /***
  When the first signup run inserts into fin.credentials, fin.customers, and fin.tenants (status = 'pending') and commits, a later
  failure inside EnsureOrLoadTenantDbPassword or ProvisionPendingTenant leaves those rows committed. Calling
  fin.register_pending_tenant a second time then hits the UNIQUE constraints on user_name or email in fin.credentials.
  ***/
  SELECT
    t.id,
    t.slug,
    t.db_name,
    t.db_user
  INTO
    o_tenant_id,
    o_slug,
    o_db_name,
    o_db_user
  FROM fin.credentials AS c
  JOIN fin.tenants AS t
  ON t.id = c.id
  WHERE c.user_name = p_user_name AND
        c.email = p_email AND
        t.status = 'pending' AND
        -- The submitted password matches the stored password hash so a stranger cannot hijack someone else's pending signup.
        c.password_hash = crypt(p_password, c.password_hash)
  LIMIT 1;
  -- If a matching pending tenant was found with the same password, return its existing identifiers so ProvisionPendingTenant can
  -- resume without re-inserting.
  IF FOUND THEN
    RETURN;
  END IF;
  /***
  No matching pending row to resume: hash the password once for a fresh signup.

  How control flows on a duplicate username or email: INSERT INTO fin.credentials sits outside the inner block, so its 23505
  (unique_violation) jumps straight to the outer EXCEPTION block, rolls back fin.customers too, and preserves ERRCODE = '23505'
  and CONSTRAINT for pgx.
  ***/
  v_pwd_hash := crypt(p_password, gen_salt('bf', 10));
  -- First, insert into the 'credentials' table and return the new id.
  INSERT INTO fin.credentials(
    user_name,
    password_hash,
    email)
  VALUES(
    p_user_name,
    v_pwd_hash,
    p_email)
  RETURNING id INTO o_tenant_id;  -- This makes the new 'id' available to the next statements.
  --
  INSERT INTO fin.customers(
    id,
    first_name,
    middle_name,
    last_name,
    birth_date,
    gender,
    address1,
    address2,
    city,
    county,
    state,
    country,
    zip_code,
    phone)
  VALUES(
    o_tenant_id,
    p_first_name,
    p_middle_name,
    p_last_name,
    p_birth_date,
    p_gender,
    p_address1,
    p_address2,
    p_city,
    p_county,
    p_state,
    p_country,
    p_zip_code,
    p_phone);
  /***
  Postgres' default NAMEDATALEN is 64 bytes including the C null terminator ('\0'), which leaves 63 usable bytes for
  unquoted (lowercase)/quoted (case-sensitive) identifiers like a database name.
  Build an immutable, unquoted identifier <= 63 bytes:
    'tenant_' (7) + prefix (<= 45) + '_' (1) + INT id (<= 10) = 63 bytes max.
  ***/
  v_db_part := RTRIM(LEFT(LOWER(REGEXP_REPLACE(COALESCE(p_db_prefix, ''), '[^a-z0-9_]+', '_', 'g')), 45), '_');
  IF v_db_part = '' THEN
    o_db_name := CONCAT('t_', CAST(o_tenant_id AS TEXT));
    o_db_user := CONCAT('u_', CAST(o_tenant_id AS TEXT));
  ELSE
    o_db_name := 't_' || v_db_part || '_' || o_tenant_id::TEXT;
    o_db_user := 'u_' || v_db_part || '_' || o_tenant_id::TEXT;
  END IF;
  /***
  All three inserts run inside the exact same transaction, and if any of them ultimately fails, Postgres rolls back all three
  together.

  An inner BEGIN ... EXCEPTION ... END; block doesn't start a separate transaction or commit anything early -- it only creates an
  internal savepoint inside the single outer transaction.

  Inner loop with its own subtransaction/EXCEPTION block for fin.tenants only.
  Reserve slug and db_name with status = 'pending', retrying only slug collisions/reserved words.
  ***/
  LOOP
    /***
    How control flows on a slug collision: INSERT INTO fin.tenants raises 23505 (unique_violation) or 23514 (check_violation),
    the inner EXCEPTION block rolls back only that failed fin.tenants insert (leaving fin.customers and fin.credentials
    untouched), appends the 4-character hex suffix to v_candidate, and loops to try again.
    ***/
    v_attempt := v_attempt + 1;
    BEGIN
      INSERT INTO fin.tenants(
        id,
        slug,
        db_name,
        db_user,
        display_name,
        status)
      VALUES(
        o_tenant_id,
        v_candidate,
        o_db_name,
        o_db_user,
        p_first_name,
        'pending');
      o_slug := v_candidate;
      EXIT;  -- Succeeds and leaves the loop without hitting either EXCEPTION block.
    /***
    An inner EXCEPTION block catches only errors raised inside its own BEGIN ... END; block and never jumps to the outer EXCEPTION
    block unless it explicitly runs RAISE;. Each BEGIN ... EXCEPTION ... END; block creates its own subtransaction (savepoint).
    ***/
    EXCEPTION
      WHEN unique_violation OR check_violation THEN
        GET STACKED DIAGNOSTICS
          v_err_state = RETURNED_SQLSTATE,
          v_err_cname = CONSTRAINT_NAME;
        --
        IF v_attempt > 4 OR NOT (  -- OR errors other than these two.
          (v_err_state = '23505' AND v_err_cname = 'idx_tenants_slug_covering') OR
          (v_err_state = '23514' AND v_err_cname = 'check_tenants_slug_reserved')
        ) THEN
          RAISE;  -- Hands the error off to the outer EXCEPTION block.
        END IF;
        /***
        The check_tenants_slug_length constraint on fin.tenants enforces char_length(slug) BETWEEN 3 AND 63, so
        rtrim(left(p_base_slug, 58), '-') || '-' || v_suffix reserves 1 byte for '-' plus 4 bytes for the hex suffix
        (58 + 1 + 4 = 63) and never violates the table check on retry.
        ***/
        v_suffix := encode(gen_random_bytes(2), 'hex');
        v_candidate := RTRIM(LEFT(p_base_slug, 58), '-') || '-' || v_suffix;
        -- Logs each slug collision as it happens without firing on fatal errors that are about to re-raise.
        RAISE NOTICE 'Slug collision on attempt % (sqlstate=%, constraint=%), retrying with %',
          v_attempt,
          COALESCE(v_err_state, ''),
          COALESCE(v_err_cname, ''),
          v_candidate
          USING DETAIL = p_correlation_id;
    END;
  END LOOP;
EXCEPTION  -- https://www.postgresql.org/docs/current/errcodes-appendix.html
  WHEN unique_violation THEN
    GET STACKED DIAGNOSTICS v_err_cname = CONSTRAINT_NAME;
    --
    CASE v_err_cname
      WHEN 'idx_tenants_slug_covering' THEN
        RAISE EXCEPTION 'Could not reserve a unique slug based on (%).', p_base_slug
          USING ERRCODE = '23505',
          CONSTRAINT = v_err_cname;
      --
      WHEN 'uq_credentials_email' THEN
        RAISE EXCEPTION 'Email (%) is already registered. Please use another email.', p_email
          USING ERRCODE = '23505',
          CONSTRAINT = v_err_cname;
      --
      WHEN 'uq_credentials_user_name' THEN
        -- Re-raise the exception to inform the caller and ensure rollback of the transaction.
        RAISE EXCEPTION 'Username (%) is already taken. Please choose another one.', p_user_name
          USING ERRCODE = '23505',
          CONSTRAINT = v_err_cname;
      --
      ELSE
        RAISE;
    END CASE;
  --
  WHEN check_violation THEN
    RAISE EXCEPTION '% -- %', SQLSTATE, SQLERRM
      USING ERRCODE = '23514';
  --
  WHEN OTHERS THEN
    RAISE EXCEPTION '% -- %', SQLSTATE, SQLERRM;
END;
$$;

CREATE OR REPLACE PROCEDURE fin.finalize_tenant_deletion(
  IN p_user_id INT
)
LANGUAGE PLPGSQL
AS $$
DECLARE
  v_is_admin BOOLEAN;
  v_current_slug TEXT;
BEGIN
  -- Lock the credential row and verify it exists and is not an admin.
  SELECT
    is_admin
  INTO
    v_is_admin
  FROM fin.credentials
  WHERE id = p_user_id
  FOR UPDATE;
  --
  IF NOT FOUND THEN
    RAISE EXCEPTION 'User (%) not found.', p_user_id
      USING ERRCODE = 'P0002'; -- no_data_found
  END IF;
  --
  IF v_is_admin THEN
    RAISE EXCEPTION 'Cannot delete protected admin account (%).', p_user_id
      USING ERRCODE = '42501';  -- insufficient_privilege
  END IF;
  -- Retire the tenant's current slug (if a tenant row exists) before cascade deletion.
  SELECT
    slug
  INTO
    v_current_slug
  FROM fin.tenants
  WHERE id = p_user_id;
  --
  IF FOUND AND v_current_slug IS NOT NULL AND v_current_slug <> '' THEN
    INSERT INTO fin.reserved_slugs(
      slug,
      reason)
    VALUES(
      v_current_slug,
      'retired_tenant')
    ON CONFLICT (slug) DO NOTHING;
  END IF;
  -- Delete the parent row; ON DELETE CASCADE cleans up customers, tenants, and redirects.
  DELETE FROM fin.credentials
  WHERE id = p_user_id AND is_admin = FALSE;
END;
$$;

CREATE OR REPLACE PROCEDURE fin.prepare_tenant_deletion(
  IN p_user_id INT,
  INOUT o_db_name TEXT DEFAULT NULL,
  INOUT o_db_user TEXT DEFAULT NULL
)
LANGUAGE PLPGSQL
AS $$
DECLARE
  v_is_admin BOOLEAN;
BEGIN
  -- Lock the credential row and verify it exists and is not an admin.
  SELECT
    is_admin
  INTO
    v_is_admin
  FROM fin.credentials
  WHERE id = p_user_id
  FOR UPDATE;
  --
  IF NOT FOUND THEN
    RAISE EXCEPTION 'User (%) not found.', p_user_id
      USING ERRCODE = 'P0002';  -- no_data_found
  END IF;
  --
  IF v_is_admin THEN
    RAISE EXCEPTION 'Cannot delete protected admin account (%).', p_user_id
      USING ERRCODE = '42501';  -- insufficient_privilege
  END IF;
  -- Disable routing and return db_name (NULL if no tenant row exists yet).
  UPDATE fin.tenants
  SET
    status = 'disabled',
    updated_at = CURRENT_TIMESTAMP
  WHERE id = p_user_id
  RETURNING db_name, db_user
  INTO o_db_name, o_db_user;
END;
$$;

CREATE OR REPLACE PROCEDURE fin.authenticate_user(
  IN p_user_name TEXT,
  IN p_password TEXT,
  IN p_correlation_id TEXT,
  -- -2 -- Invalid (unknown) user.
  -- -1 -- Authentication failed.
  --  0 -- User authenticated.
  OUT o_out INT,
  OUT o_is_admin BOOL
)
LANGUAGE PLPGSQL
AS $$
DECLARE
  v_max_attempts CONSTANT INT := 3;
  v_base_delay CONSTANT NUMERIC := 1;  -- Seconds.
  v_min_delay CONSTANT NUMERIC := 0.5;  -- Seconds (500ms).
  v_max_delay CONSTANT NUMERIC := 30;  -- Seconds.
  v_unknown_user_delay CONSTANT NUMERIC := 5;  -- Seconds.
  v_sleep_time NUMERIC := 0;
  v_failed_attempts INT;
  v_hash TEXT;
BEGIN
  o_is_admin := false;
  SELECT
    password_hash
  INTO
    v_hash
  FROM fin.credentials
  WHERE user_name = p_user_name;
  /***
  The SELECT INTO statement in Postgres (without the STRICT keyword) sets a special variable
  called FOUND to TRUE if a row is returned, and FALSE if no row is found. No exception is raised
  automatically in this case, allowing you to check the condition and handle it gracefully.
  ***/
  IF NOT FOUND THEN  -- User not found; password can't be valid.
    o_out := -2;
    RAISE NOTICE 'Unknown user (%); sleeping for % seconds', p_user_name, v_unknown_user_delay USING DETAIL = p_correlation_id;
    -- Pause the current session for the specified number of seconds (can be a decimal).
    PERFORM pg_sleep(v_unknown_user_delay);
  /***
  Use the crypt function to compare the provided password against the stored hash;
  the crypt function uses the salt from the stored hash to perform the comparison.
  ***/
  ELSIF v_hash = crypt(p_password, v_hash) THEN  -- User authenticated.
    o_out := 0;
    UPDATE fin.credentials
    SET
      failed_attempts = 0,
      last_attempt = CURRENT_TIMESTAMP
    WHERE user_name = p_user_name
    RETURNING is_admin INTO o_is_admin;
  ELSE  -- Authentication failed.
    o_out := -1;
    UPDATE fin.credentials
    SET
      failed_attempts = failed_attempts + 1,
      last_attempt = CURRENT_TIMESTAMP
    WHERE user_name = p_user_name
    RETURNING failed_attempts INTO v_failed_attempts;
    IF v_failed_attempts > v_max_attempts THEN
      /***
      The basic algorithm increases the wait time between each retry attempt, often calculated as
      base_delay * (2 ^ failed_attempts).
      Exponential backoff: Delay doubles each time (e.g., 1s, 2s, 4s, 8s, 16s etc.), usually up to
      a defined maximum.
      Add random noise (jitter) to the exponential backoff time to prevent multiple clients from
      retrying simultaneously, which can cause a "thundering herd."
      The random() function supports a (min, max) syntax for integers and numeric types, returning
      a random value within the specified INCLUSIVE range.
      ***/
      v_sleep_time := RANDOM(v_min_delay, LEAST(v_max_delay, CAST(v_base_delay * POWER(2, v_failed_attempts) AS NUMERIC)));
      RAISE NOTICE 'Attempt % failed; blocking for % seconds...', v_failed_attempts, v_sleep_time USING DETAIL = p_correlation_id;
      PERFORM pg_sleep(v_sleep_time);
    END IF;
  END IF;
END;
$$;

CREATE OR REPLACE PROCEDURE fin.change_password(
  IN p_user_name TEXT,
  IN p_old_password TEXT,
  IN p_new_password TEXT,
  IN p_correlation_id TEXT,
  OUT o_ret BOOL
)
LANGUAGE PLPGSQL
/***
This delimits the SP body using dollar-quoted string constants, which avoids the need to escape single quotes within the code.
***/
AS $$
DECLARE
  v_pwd_hash TEXT;
--This block encloses the executable logic of the stored procedure's body.
BEGIN
  o_ret := false;
  SELECT
    password_hash
  INTO
    v_pwd_hash
  FROM fin.credentials
  WHERE user_name = p_user_name;
  IF NOT FOUND THEN  -- User not found; password can't be valid.
    RAISE NOTICE 'Unknown user (%); password not changed.', p_user_name
      USING DETAIL = p_correlation_id;
  ELSIF v_pwd_hash = crypt(p_old_password, v_pwd_hash) THEN  -- User authenticated.
    v_pwd_hash := crypt(p_new_password, gen_salt('bf', 10));
    UPDATE fin.credentials
    SET
      password_hash = v_pwd_hash
    WHERE user_name = p_user_name;
    o_ret := true;
  END IF;
END;
$$;

/********************************************************************************************************************************
                                        *** TRIGGER FUNCTIONS/STORED PROCEDURES ***
********************************************************************************************************************************/
CREATE OR REPLACE FUNCTION fin.credentials_protect_admin()
RETURNS TRIGGER
LANGUAGE PLPGSQL
AS $$
BEGIN
  -- In a DELETE trigger, NEW is always NULL; read the row being removed from OLD.
  IF TG_OP = 'DELETE' AND OLD.is_admin THEN
    RAISE EXCEPTION 'Deletion not allowed: This row is protected.'
      USING ERRCODE = '42501';
  END IF;
  -- IS DISTINCT FROM TRUE handles both FALSE and NULL.
  IF TG_OP = 'UPDATE' AND OLD.is_admin AND NEW.is_admin IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'Demotion not allowed: Cannot clear is_admin on a protected admin row.'
      USING ERRCODE = '42501';
  END IF;
  --
  IF TG_OP = 'DELETE' THEN
    -- Return OLD so Postgres proceeds with deleting non-protected rows.
    RETURN OLD;
  END IF;
  -- Return NEW so Postgres proceeds with updating non-protected rows.
  RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER trg_credentials_protect_admin
  BEFORE UPDATE OF is_admin OR DELETE ON fin.credentials
  FOR EACH ROW
  EXECUTE FUNCTION fin.credentials_protect_admin();

-- Block reserved slugs on INSERT/UPDATE, while allowing a tenant to reclaim its own old slug.
CREATE OR REPLACE FUNCTION fin.enforce_reserved_slugs()
RETURNS TRIGGER
LANGUAGE PLPGSQL
AS $$
DECLARE
  v_reason TEXT;
  v_owner_id INT;
BEGIN
  NEW.slug := LOWER(TRIM(NEW.slug));
  SELECT reason INTO v_reason
  FROM fin.reserved_slugs
  WHERE slug = NEW.slug;
  --
  IF FOUND THEN
    -- Allow reclaim only when updating the same tenant that retired this slug.
    IF TG_OP = 'UPDATE' AND v_reason = 'retired_tenant' THEN
      SELECT tenant_id INTO v_owner_id
      FROM fin.tenant_slug_redirects
      WHERE old_slug = NEW.slug;
      --
      IF v_owner_id = NEW.id THEN
        DELETE FROM fin.reserved_slugs
        WHERE slug = NEW.slug;
        --
        RETURN NEW;
      END IF;
    END IF;
    --
    RAISE EXCEPTION 'Slug "%" is reserved and cannot be used', NEW.slug
      USING ERRCODE = '23514',
        CONSTRAINT = 'check_tenants_slug_reserved';
  END IF;
  --
  RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER trg_tenants_enforce_reserved_slugs
  BEFORE INSERT OR UPDATE OF slug ON fin.tenants
  FOR EACH ROW
  EXECUTE FUNCTION fin.enforce_reserved_slugs();

-- Retire OLD.slug and point redirects straight to NEW.id on slug rename.
CREATE OR REPLACE FUNCTION fin.retire_old_tenant_slug()
RETURNS TRIGGER
LANGUAGE PLPGSQL
AS $$
BEGIN
  -- Record OLD.slug in fin.reserved_slugs so no other tenant can claim it.
  INSERT INTO fin.reserved_slugs(slug, reason)
  VALUES(OLD.slug, 'retired_tenant')
  ON CONFLICT (slug) DO NOTHING;
  -- Map OLD.slug to the immutable tenant ID (avoids redirect chains)
  INSERT INTO fin.tenant_slug_redirects(old_slug, tenant_id, retired_at)
  VALUES(OLD.slug, NEW.id, CURRENT_TIMESTAMP)
  ON CONFLICT (old_slug) DO UPDATE
    SET tenant_id = EXCLUDED.tenant_id,
        retired_at = EXCLUDED.retired_at;
  -- If this tenant reclaimed one of their own previous slugs, remove its redirect.
  DELETE FROM fin.tenant_slug_redirects
  WHERE old_slug = NEW.slug
    AND tenant_id = NEW.id;
  --
  RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER trg_tenants_retire_old_slug
  AFTER UPDATE OF slug ON fin.tenants
  FOR EACH ROW
  WHEN (OLD.slug IS DISTINCT FROM NEW.slug)
  EXECUTE FUNCTION fin.retire_old_tenant_slug();

/***
Session-level advisory locks (pg_advisory_lock) are automatically released when the psql session closes, so both \q (early exit)
and normal script completion release the lock without needing an explicit pg_advisory_unlock.
***/
SELECT pg_advisory_unlock(:'LOCK_ID'::bigint);

\qecho Creation of the database :'TARGET_DB_NAME' and its objects was successful.

SELECT CONCAT('*** Output from script, run ended at: ', NOW(), ' ***') AS msg \gset
\qecho :msg
