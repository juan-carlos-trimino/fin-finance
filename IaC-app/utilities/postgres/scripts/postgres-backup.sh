#!/bin/bash
set -euo pipefail

BACKUP_ROOT="/postgresbackup"
# Even if BACKUP_RETENTION_DAYS is ever left unset, it falls back safely to 7 days
RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-7}"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
RUN_DIR="${BACKUP_ROOT}/${TIMESTAMP}"

export PGUSER="${POSTGRES_USER}"
export PGPASSWORD="${POSTGRES_PASSWORD}"
export PGPORT="${PGPORT:-5432}"

printf "Starting PostgreSQL backup against host: %s\n" "${PGHOST}"
printf "Creating backup directory: %s\n\n" "${RUN_DIR}"
mkdir -p "${RUN_DIR}"

# 1. Dump cluster-wide roles and permissions (admin_role, admin_user, per-user roles)
printf "Backing up global roles and permissions...\n"
pg_dumpall -h "${PGHOST}" --globals-only -f "${RUN_DIR}/globals.sql"

# 2. Dynamically discover all non-template databases (finances + all per-user DBs)
DATABASES=$(psql -h "${PGHOST}" -d postgres -Atc \
  "SELECT datname FROM pg_database WHERE datistemplate = false AND datname <> 'postgres' ORDER BY datname;")

# 3. Dump each database in custom compressed format (-Fc)
for DB in ${DATABASES};
do
  printf "Backing up database: %s\n" "${DB}"
  pg_dump -h "${PGHOST}" -Fc -f "${RUN_DIR}/${DB}.dump" "${DB}"
done

# 4. Prune old timestamped backup directories beyond retention window
printf "\nCleaning up backups older than %s days...\n" "${RETENTION_DAYS}"
find "${BACKUP_ROOT}" -mindepth 1 -maxdepth 1 -type d -name "20*" -mtime "+${RETENTION_DAYS}" -exec rm -rf {} +

printf "Backup completed successfully at %s\n" "${RUN_DIR}"
