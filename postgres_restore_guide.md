# PostgreSQL Restore Guide (`psql` & `pg_restore`)

> **Important:** Always target the writable primary instance (`fin-postgres-master-headless`), never the read-only replica.

---

## 1. Restore Global Roles & Permissions (`globals.sql`)

Run this **first** when recovering onto a fresh cluster or replacing an accidentally dropped role so role ownership and permissions exist before restoring any `.dump` file:

```bash
psql -h fin-postgres-master-headless -U postgres -d postgres \
  -f /postgresbackup/<TIMESTAMP>/globals.sql
```

*(Note: If `postgres`, `admin_role`, or `admin_user` already exist on the target server, `psql` prints harmless `role "..." already exists` notices and continues applying the remaining roles and grants.)*

---

## 2. Restore a Single User's Database (`<user_db>.dump`)

### Option A: Restore into a New / Empty Database

1. **Create the empty database:**
   ```bash
   psql -h fin-postgres-master-headless -U postgres -d postgres \
     -c "CREATE DATABASE <user_db> OWNER admin_user;"
   ```

2. **Restore the custom-format dump (`-Fc`):**
   ```bash
   pg_restore -h fin-postgres-master-headless -U postgres -d <user_db> \
     --no-owner --role=admin_user \
     /postgresbackup/<TIMESTAMP>/<user_db>.dump
   ```

### Option B: Overwrite an Existing Database In-Place

If `<user_db>` already exists and you want to replace its schema and data from the backup:

```bash
pg_restore -h fin-postgres-master-headless -U postgres -d <user_db> \
  --clean --if-exists --no-owner --role=admin_user \
  /postgresbackup/<TIMESTAMP>/<user_db>.dump
```

*(Ensure no active application sessions hold locks on `<user_db>` during an in-place `--clean` restore.)*

---

## 3. Useful `pg_restore` Verification & Selective Restore Flags

* **Inspect dump contents without modifying the database (dry run):**
  ```bash
  pg_restore -l /postgresbackup/<TIMESTAMP>/<user_db>.dump
  ```

* **Restore a single table from a dump:**
  ```bash
  pg_restore -h fin-postgres-master-headless -U postgres -d <user_db> \
    --data-only -t <table_name> \
    /postgresbackup/<TIMESTAMP>/<user_db>.dump
  ```

* **Speed up large restores with parallel workers (`-j`):**
  ```bash
  pg_restore -h fin-postgres-master-headless -U postgres -d <user_db> \
    -j 2 --no-owner --role=admin_user \
    /postgresbackup/<TIMESTAMP>/<user_db>.dump
  ```
