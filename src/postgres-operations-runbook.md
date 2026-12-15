**PostgreSQL Operations Runbook (`finances` Namespace)**

> **Environment Summary:**
>
> - **Namespace:** finances
> - **Pods:** fin-postgres-master-0 (primary), fin-postgres-replica-0 (standby replica)
> - **Directories:** /postgresdata/pgdata (data), /postgresarchive (WAL archive), /postgresbackup (backups)
> - **Container User:** postgres (UID 999)

### 1. Check Primary Installation (`fin-postgres-master-0`)

```
# Check pods, services, StatefulSets, and PVCs
kubectl get all,pvc -n finances

# Check initialization and database logs (replace init container name if needed)
kubectl logs fin-postgres-master-0 -c init-postgres-master -n finances
kubectl logs fin-postgres-master-0 -n finances
kubectl describe pod fin-postgres-master-0 -n finances

# Open a shell inside the primary pod
kubectl exec -it fin-postgres-master-0 -n finances -- /bin/bash

# Connect to PostgreSQL as superuser (or admin_user)
psql -U postgres -d finances

# List roles and replication status
\du
SELECT client_addr, state, sync_state FROM pg_stat_replication;

# Test write access
CREATE TABLE health_check (id serial PRIMARY KEY, created_at timestamptz DEFAULT now());
\dt
DROP TABLE health_check;
\q

# Verify data and archive directories inside the container
ls -la /postgresdata/pgdata
ls -la /postgresarchive
```

### 2. Check Standby Replica (`fin-postgres-replica-0`)

```
# Check initialization and replica logs
kubectl logs fin-postgres-replica-0 -c init-postgres-replica -n finances
kubectl logs fin-postgres-replica-0 -n finances
kubectl describe pod fin-postgres-replica-0 -n finances

# Open a shell and connect to PostgreSQL
kubectl exec -it fin-postgres-replica-0 -n finances -- /bin/bash
psql -U postgres -d finances

# Confirm replica is in recovery mode (returns 't') and rejects writes
SELECT pg_is_in_recovery();
CREATE TABLE should_fail (id int);
# Expected: ERROR: cannot execute CREATE TABLE in a read-only transaction

\q
ls -la /postgresdata/pgdata
```

### 3. Simulate Failover & Promote Replica to Primary

```
# 1. Scale down the primary StatefulSet to simulate an outage (do NOT delete the StatefulSet)
kubectl scale sts fin-postgres-master --replicas=0 -n finances

# 2. Verify replication disconnect in replica logs
kubectl logs fin-postgres-replica-0 -n finances

# 3. Promote fin-postgres-replica-0 directly via SQL (runs as UID 999 automatically)
kubectl exec -it fin-postgres-replica-0 -n finances -- psql -U postgres -c "SELECT pg_promote();"

# (Alternative from inside the container shell as UID 999:)
# pg_ctl -D /postgresdata/pgdata promote

# 4. Confirm the promoted instance now accepts writes (pg_is_in_recovery returns 'f')
kubectl exec -it fin-postgres-replica-0 -n finances -- psql -U postgres -d finances -c "SELECT pg_is_in_recovery();"
```

### 4. Reconfigure Promoted Replica & Restore Standby Topology (Terraform)

   1. **In Terraform (`fin-PostgresReplica`):** Update `STANDBY_MODE = "off"` and clear the primary host target so the promoted node stays primary across pod restarts, then run `terraform apply`.
   2. **Provision a New Standby Replica:** Deploy a replacement standby instance with `STANDBY_MODE = "on"` and `PGHOST` pointing to the new primary's headless service, then run `terraform apply`.
   3. **Or to Return to Original Topology After Testing:** Scale `fin-postgres-master` back to `1` (re-initializing its data directory as a standby first if split-brain writes occurred) and reset `fin-PostgresReplica` to `STANDBY_MODE = "on"`.

### 5. Manual `pg_dump` & `pg_restore` Commands

> **Important:**
>
> - Never pass -t (TTY) when redirecting binary/custom dump stdout (>), or terminal line-ending translation (\n -> \r\n) will corrupt the .dump archive.
> - Use pg_restore for custom-format .dump files (-Fc), and psql -f for plain-text .sql files.

#### Dump from Pod to Local Machine

```
# Custom compressed archive (.dump) — recommended
kubectl exec -i fin-postgres-master-0 -n finances -- \
  pg_dump -U postgres -Fc finances > finances.dump

# Global roles and permissions (.sql)
kubectl exec -i fin-postgres-master-0 -n finances -- \
  pg_dumpall -U postgres --globals-only > globals.sql
```

#### Copy Dump to Pod & Restore

```
# 1. Copy local archive into the pod's writable /tmp directory
kubectl cp finances.dump finances/fin-postgres-master-0:/tmp/finances.dump

# 2. Restore into an existing database (clean overwrite)
kubectl exec -it fin-postgres-master-0 -n finances -- \
  pg_restore -U postgres -d finances --clean --if-exists --no-owner --role=admin_user /tmp/finances.dump

# 3. Clean up the temporary file inside the pod
kubectl exec -it fin-postgres-master-0 -n finances -- rm -f /tmp/finances.dump
```
