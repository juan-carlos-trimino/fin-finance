package banking

//To fold all block comments:
//  Ctrl+K and Ctrl+/
//To unfold all block comments:
//  Ctrl+K and Ctrl+J

import (
  "bytes"
  "context"
  "errors"
  "fmt"
  "finance/config"
  "github.com/jackc/pgx/v5"
  "github.com/jackc/pgx/v5/pgconn"
  "github.com/jackc/pgx/v5/pgxpool"
  "github.com/juan-carlos-trimino/go-logger"
  "hash/fnv"
  "os"
  "os/exec"
  "regexp"
  "sort"
  "strconv"
  "strings"
  "sync"
  "time"
)

/***
The Singleton pattern in Go ensures that a specific type has only one instance throughout the program's lifecycle and provides
a global access point to that instance. This pattern is commonly used for resources like database connections, loggers, or
configuration managers where a single, shared instance is desired.
bankingSystem represents the structure of the singleton instance.
***/
type banking struct {
  bsPool *pgxpool.Pool
}

var (
  // Global package level scope (compiled exactly once at startup)
  //Strict input validation: Allow only letters, numbers, and underscores.
  //It stops malicious SQL characters (like ';', '--', '"') completely (preventing SQL injection).
  isDbNameValid = regexp.MustCompile(`^[a-zA-Z0-9_]+$`).MatchString

  /***
  To avoid creating multiple connection pools, use the Singleton pattern.
  poolInstance holds the single instance of the singleton; it is initialized to nil.
  ***/
  bsInstance *banking = nil
  /***
  The sync.Once type is a way to implement a thread-safe Singleton, guaranteeing that a function
  is executed only once, even with multiple concurrent goroutines.
  ***/
  bsOnce sync.Once
)

//Initialize the connection pool.
func InitializeBsPool(ctx context.Context, correlationId string) *banking {
  pg_service := config.GetEnv[string]("POSTGRES_SERVICE")
  pg_port := config.GetEnv[int]("PGPORT")
  pg_admin_user := config.GetEnv[string]("POSTGRES_ADMIN_USER")
  pg_admin_pw := config.GetEnv[string]("POSTGRES_ADMIN_PASSWORD")
  pg_admin_db := config.GetEnv[string]("POSTGRES_ADMIN_DB")
  pg_sslmode := config.GetEnv[string]("POSTGRES_SSLMODE")
  pg_connect_timeout := config.GetEnv[int]("POSTGRES_CONNECT_TIMEOUT")
  pg_app_name := config.GetEnv[string]("POSTGRES_APP_NAME")
  connString := fmt.Sprintf("host=%s port=%d user=%s password=%s dbname=%s connect_timeout=%d sslmode=%s application_name=%s",
    pg_service, pg_port, pg_admin_user, pg_admin_pw, pg_admin_db, pg_connect_timeout, pg_sslmode, pg_app_name)
  // logger.LogInfo(fmt.Sprintf("Connection string: %s", connString), falseCorrelationId)
  /***
  The anonymous function passed to bsOnce.Do will be executed only once across all calls to
  InitializeBsPool(), even if multiple goroutines call it concurrently. This ensures thread-safe
  initialization.
  Lazy initialization: The Singleton instance is created only when InitializeBsPool() is first
  called, not when the program starts.
  ***/
  bsOnce.Do(func() {
    logger.LogInfo("Initializing connection pool...", correlationId)
    //The database connection string can be in URL or keyword/value format.
    config, err := pgxpool.ParseConfig(connString)
    if err != nil {
      logger.LogInfo(fmt.Sprintf("Unable to create the pgxpool.Config: %v", err), correlationId)
    } else {
      //https://pkg.go.dev/github.com/jackc/pgx/v4/pgxpool#Config
      config.MaxConns = 25  //The maximum size of the pool.
      config.MinConns = 5  //The minimum size of the pool.
      //The duration after which an idle connection will be automatically closed by the health check.
      config.MaxConnIdleTime = 15 * time.Minute
      //The duration since creation after which a connection will be automatically closed.
      config.MaxConnLifetime = 1 * time.Hour
      //The duration between checks of the health of idle connections.
      config.HealthCheckPeriod = 1 * time.Minute
      config.PrepareConn = func(ctx context.Context, conn *pgx.Conn) (bool, error) {
        logger.LogInfo("Before acquiring the connection pool.", correlationId)
        return true, nil
      }
      config.AfterRelease = func(conn *pgx.Conn) bool {
        logger.LogInfo("After a connection is released, but before it is returned to the pool.",
          correlationId)
        return true
      }
      config.BeforeClose = func(conn *pgx.Conn) {
        logger.LogInfo("Before a connection is closed and removed from the pool.", correlationId)
      }
      // Set default query execution timeout
      // config.ConnConfig.DefaultQueryExecMode = pgx.QueryExecModeSimpleProtocol
      //Set the notice handler to capture a RAISE NOTICE (or INFO, WARNING, LOG, DEBUG) message.
      config.ConnConfig.OnNotice = func(conn *pgconn.PgConn, notice *pgconn.Notice) {
        logger.LogInfo(notice.Message, notice.Detail)
      }
      pool, err := pgxpool.NewWithConfig(ctx, config)
      if err != nil {
        logger.LogInfo(fmt.Sprintf("Unable to create connection pool: %v", err), correlationId)
      } else {
        bsInstance = &banking{bsPool: pool}
      }
    }
  })
  //Return the single instance of the Singleton or nil.
  return bsInstance
}

func GetBsInstance() (*banking) {
  //Return the single instance of the Singleton.
  if bsInstance == nil {
    return nil
  } else {
    return bsInstance
  }
}

func ExecuteSqlScripts(bootstrapFile, dirPath, targetDb, targetUser, targetPw, correlationId string) bool {
  host := config.GetEnv[string]("POSTGRES_SERVICE")
  defaultUser := config.GetEnv[string]("POSTGRES_USER")
  defaultPw := config.GetEnv[string]("POSTGRES_PASSWORD")
  defaultDb := config.GetEnv[string]("POSTGRES_DB")
  port := config.GetEnv[int]("PGPORT")
  pg_sslmode := config.GetEnv[string]("POSTGRES_SSLMODE")
  pg_connect_timeout := config.GetEnv[int]("POSTGRES_CONNECT_TIMEOUT")
  pg_app_name := config.GetEnv[string]("POSTGRES_APP_NAME")
  if !isDbNameValid(targetDb) {
    logger.LogInfo("Invalid database name " + targetDb, correlationId)
    return false
  } else if !isDbNameValid(defaultDb) {
    logger.LogInfo("Invalid database name " + defaultDb, correlationId)
    return false
  }
  //Read all items in the target migration directory.
  files, err := os.ReadDir(dirPath)
  if err != nil {
    logger.LogError(fmt.Sprintf("Cannot read directory %q: %v", dirPath, err), correlationId)
    return false
  }
  //Pre-allocate slice capacity based on the directory size to prevent resize-copy loops.
  var sqlFiles []string = make([]string, 0, len(files))
  var doesDbExist bool = false
  //Filter out non-SQL files and save SQL file names.
  for _, file := range files {
    if file.IsDir() {
      continue
    }
    /***
    Return a read-only reference to the already-existing string block in memory (no new allocations).
    Go is strictly a pass-by-value language so returning a string from a function in Go really means passing a copy of the 16-byte
    structure representing the string.
    ***/
    name := file.Name()
    strLen := len(name)
    /***
    Ensure the filename is long enough to have a 4-character extension. If a file name is exactly 4 characters long and matches
    the condition, its name would literally be ".sql". A file named just ".sql" is a hidden file with no actual base name, which
    is almost certainly a user error or temporary system file -- not a valid migration script.

    Slicing a string in Go does not copy string data or allocate memory. It simply constructs a new lightweight header window
    pointing to the end of the existing string data.
    ***/
    if strLen > 4 && strings.EqualFold(name[strLen - 4:], ".sql") {
      sqlFiles = append(sqlFiles, name)
      //The string comparison only triggers until the file is found; case-insensitive check with 0 allocations.
      if (!doesDbExist && strings.EqualFold(name, bootstrapFile)) {
        doesDbExist = true
      }
    }
  }
  /***
  Why Mandating the Bootstrap/Migration Files be Present
  1. It Guarantees "Idempotency" and Reproducibility
     In modern DevOps (CI/CD pipelines, Kubernetes, local staging), you need to be able to tear down a database and recreate it
     exactly the same way every single time. If bootstrapFile is missing, you can never spin up a fresh local development
     environment or a temporary preview environment. Your code becomes dependent on a manual state (someone having created the
     database ahead of time).
  2. It Eliminates the "Ghost Migration" Danger
     If bootstrapFile is missing but the database exists, your program assumes everything is fine and proceeds to run the remaining
     migration files. However, you have no guarantee that the pre-existing database matches the state bootstrapFile was supposed to
     create (it might be missing required schemas, extensions, or system roles).
  3. It Enforces Directory Integrity
     A migration directory should be treated as a single, immutable unit of truth. If individual .sql files are missing, it usually
     means a deployment failed, a git merge went wrong, or a developer forgot to commit a file. Silent fallbacks can accidentally
     mask serious human errors.
  ***/
  if !doesDbExist {  //Enforce directory completeness up front.
    logger.LogError(fmt.Sprintf("The bootstrap script '%s' is missing from %s. Migrations cannot be safely verified or " +
      "executed without the root bootstrap file.", bootstrapFile, dirPath), correlationId)
    return false
  }
  /***
  Passing files into an external psql process just to have them hit an internal \if block and exit immediately is a massive waste
  of resources. Spawning an OS subprocess (exec.Command) consumes significant CPU cycles and operating system overhead.

  We can track an execution starting index using a variable (e.g., var unappliedMigrations int).
  * If the database is fresh, unappliedMigrations remains 0, running everything starting with bootstrapFile.
  * If the database is already up-to-date or partially migrated, unappliedMigrations will equal len(dbMigrations) + 1. This safely
    bypasses bootstrapFile (slot 0) plus all previously registered scripts, picking up exactly on the first unapplied file.
  ***/
  var unappliedMigrations int = 0
  //CRUCIAL: Sort files alphabetically so 000_admin_db runs before 001_admin_xxx.
  sort.Strings(sqlFiles)
  //Query all applied migrations from the database in ASC order.
  dbExists, dbMigrations := DbSelectMigrationNames(len(sqlFiles), targetUser, targetPw, targetDb, correlationId)
  if !dbExists && dbMigrations == nil {  //Fatal error; exit app.
    return false
  } else if dbExists {  //Check for possible migrations.
    /***
    Check once up front if the database records exceed the disk files. We use (len(sqlFiles) - 1) to account for the unlogged
    bootstrapFile.
    ***/
    if len(dbMigrations) > (len(sqlFiles) - 1) {
      logger.LogError("The database has more migrations recorded than files found on disk!", correlationId)
      return false
    }
    //Direct Slice Comparison (Skipping index 0 because 000_admin_db isn't in migrations).
    for idx, dbMig := range dbMigrations {
      //Offset the index by +1 because sqlFiles[0] is bootstrapFile.
      fileIdx := idx + 1
      //Strip the .sql extension so it matches the string stored in the database; using zero-allocation.
      strLen := len(sqlFiles[fileIdx])
      //Compare the file names at the exact same position.
      if !strings.EqualFold(dbMig, sqlFiles[fileIdx][: strLen - 4]) {
        logger.LogError(fmt.Sprintf("Database expected %q at position %d, but disk has %q. A file is missing!",
          dbMig, fileIdx, sqlFiles[fileIdx]), correlationId)
        return false
      }
    }
    //Save the next unapplied file position.
    unappliedMigrations = len(dbMigrations) + 1
    /***
    Check if the environment is fully caught up with no new files pending; we add 1 to dbMigrations to account for bootstrapFile
    which isn't logged in the migrations table.
    ***/
    if len(sqlFiles) == unappliedMigrations {
      logger.LogInfo("Database is fully up-to-date. No new migrations to process.", correlationId)
      return true
    }
  } else {
    //Initialize buffer with "001" right-aligned at the end of a 16-byte array.
    var buf = [16]byte{13: '0', 14: '0', 15: '1'}
    start := 13
    //Can support 9,999,999,999,999,999 files (16 digits).
    for idx, file := range sqlFiles {
      if idx == 0 {  //Baseline.
        continue
      }
      prefix := buf[start:]
      //Must be at least as long as prefix + '_'
      matched := len(file) > len(prefix) && file[len(prefix)] == '_'
      if matched {
        //Compare byte-by-byte (0 allocations).
        for i := range prefix {
          if file[i] != prefix[i] {
            matched = false
            break
          }
        }
      }
      //
      if !matched {
        logger.LogError("Migration files are not in order. File \"" + file + "\" is out of order.", correlationId)
        return false
      }
      //Increment the ASCII digits in-place for the next expected file.
      for i := 15;; i-- {
        if buf[i] < '9' {  //'9' has an ASCII value of 57.
          /***
          buf[i]++ adds 1 to the numeric ASCII code of the character stored at buf[i], turning a digit character into the next
          digit character (for example, '0' becomes '1').
          In Go, a byte is an alias for uint8 (an unsigned integer from 0 to 255), and ASCII digits '0' through '9' have
          consecutive numeric values from 48 to 57.
          ***/
          buf[i]++
          break
        }
        buf[i] = '0'
        if i == start {
          start--
          buf[start] = '1'
          break
        }
      }
    }
  }
  //Track patches 1 to N separate from the root infrastructure bootstrap script.
  totalMigrations := len(sqlFiles) - 1
  lockId := getMigrationLockId()
  //Iterate over the sorted files sequentially.
  for idx, fileName := range sqlFiles[unappliedMigrations:] {
    /***
    The range engine always starts counting its index from 0 for the elements it is actively iterating over, regardless of where
    the slice window began.
    ***/
    currentIdx := idx + unappliedMigrations
    if currentIdx == 0 {
      logger.LogInfo(fmt.Sprintf("Executing %s: creating DB %s", fileName, targetDb), correlationId)
    } else {
      logger.LogInfo(fmt.Sprintf("Executing migration step [%d/%d]: %s against DB %s", currentIdx, totalMigrations, fileName, targetDb), correlationId)
    }
    //Using key-value pairs.
    var cmd *exec.Cmd
    if currentIdx == 0 {
      /***
      Scenario A (First Deploy / New Environment):
      The database does not exist. bootstrapFile runs entirely. It creates the database shell and executes every single standard
      table layout or stored procedure inside it. It finishes successfully. Go then proceeds to look at your incremental patches
      (001_xxx.sql onwards).
      ***/
      connString := fmt.Sprintf("host=%s port=%d user=%s password=%s dbname=%s connect_timeout=%d sslmode=%s application_name=%s",
        host, port, defaultUser, defaultPw, defaultDb, pg_connect_timeout, pg_sslmode, pg_app_name)
      cmd = exec.Command("psql", "--quiet", "--tuples-only", "--no-align", "--echo-errors", connString,
        "-f", fileName,
        "-v", "ON_ERROR_STOP=1",
        "-v", fmt.Sprintf("DB_NAME=%s", targetDb),
        "-v", fmt.Sprintf("LOCK_ID=%s", getMigrationLockId()),
        "-v", "LOCK_TIMEOUT='5s'")  //Keep the single quotes in the string value.
    } else {
      /***
      Scenario B (Subsequent Application Boots):
      The database is already fully intact. Because it's alive, it implies that the baseline snapshot has already run completely on
      a previous startup. Running bootstrapFile again would be a waste of time and would error out trying to recreate existing
      tables. It hits the \q statement, exits gracefully with code 0, and allows Go to jump instantly to parsing the incremental
      patches.
      ***/
      connString := fmt.Sprintf("host=%s port=%d user=%s password=%s dbname=%s connect_timeout=%d sslmode=%s application_name=%s",
        host, port, targetUser, targetPw, targetDb, pg_connect_timeout, pg_sslmode, pg_app_name)
      cmd = exec.Command("psql", "--quiet", "--tuples-only", "--no-align", "--echo-errors", connString,
        "-f", fileName,
        "-v", "ON_ERROR_STOP=1",
        "-v", fmt.Sprintf("LOCK_ID=%s", getMigrationLockId()),
        "-v", "LOCK_TIMEOUT='5s'",  //Keep the single quotes in the string value.
        "-v", fmt.Sprintf("MIGRATION_NAME=%s", fileName[: len(fileName) - 4]))
    }
    //Tell the OS to run the psql process INSIDE the migration directory (0 new heap allocations).
    cmd.Dir = dirPath
    //Run the command and wait for it to finish; return its combined standard output and standard error.
    out, err := cmd.CombinedOutput()
    if err != nil {
      //Catch if the failure was specifically due to the 5s lock timeout.
      if bytes.Contains(out, []byte("55P03")) || bytes.Contains(bytes.ToLower(out), []byte("lock timeout")) {
        logger.LogError(fmt.Sprintf("Postgres could not acquire lock within 5 seconds via psql on step %s.", fileName), correlationId)
        return false
      }
      /***
      When psql throws an error, it doesn't print a clean, single line. It outputs a multi-line stack trace. Modern log aggregators
      (like Datadog, AWS CloudWatch, Splunk, or Grafana Loki) assume that "one log line = one distinct event". Hence, when they see
      the newlines inside the psql error output, they slice the single error report into multiple separate log messages in the
      dashboard. The first line gets tied to the correlationId, the other lines do not get timestamp, correlationId, etc.

      Replace actual newlines with a string representation so it stays on one physical line.
      ***/
      out = bytes.ReplaceAll(out, []byte("\n"), []byte(" | "))
      //Log the raw psql output alongside the error so you can see compile syntax errors.
      logger.LogError(fmt.Sprintf("SQL script failed at step %s: %v | Output: %s", fileName, err, out), correlationId)
      return false
    }
    /***
    In Go, sub-slicing a byte slice (slice[start:end]) merely creates a tiny 24-byte header containing a pointer, a length,
    and a capacity. It points right back to the exact same underlying memory block that was already allocated.

    The only line that allocates heap memory inside the loop is the conversion to a string for the logger.
    ***/
    out = bytes.TrimSpace(out)
    if len(out) > 0 {
      //The commented lines output one long line.
      // out = bytes.ReplaceAll(out, []byte("\n"), []byte(" | "))
      // logger.LogInfo(fmt.Sprintf("Migration step %s completed output: %s", fileName, out), correlationId)
      sep := []byte("\n")
      for {
        idx := bytes.Index(out, sep)
        if idx == -1 {
          //It prevents the system from emitting an empty log line if the output happened to end right on a trailing
          //newline character.
          out = bytes.TrimSpace(out)
          if len(out) > 0 {
            logger.LogInfo(string(out), correlationId)
          }
          break
        }
        line := out[:idx]
        line = bytes.TrimSpace(line)
        if len(line) > 0 {
          logger.LogInfo(string(line), correlationId)
        }
        //Advance past the separator.
        out = out[idx + len(sep):]
      }
    }
  }
  return true
}

/***
getMigrationLockId returns a deterministic signed 64-bit Postgres advisory lock key scoped to targetDb so unrelated tenant
signups run in parallel while concurrent runners targeting the same database serialize on the same lock.

Derive the 64-bit advisory lock ID deterministically from targetDb using FNV-1a (fnv.New64a()) from Go's standard library -- every
replica computes the exact same int64 for the same database name with zero coordination, while different tenant databases get
completely independent locks.

Why this works cleanly across replicas and psql
* Identical across pods without shared state: Because FNV-1a 64-bit is deterministic across architectures and Go versions (unlike
  maphash, which seeds randomly per process), two Kubernetes replicas migrating tenant_jdoe_42 at the same time compute the exact
  same LOCK_ID.
* No collisions with your int64(t.ID) lock: Adding the "migration:" namespace prefix separates migration script locks from any raw
  tenant-ID advisory locks (pg_try_advisory_lock(t.ID)).
* Valid SQL bigint literal (even when negative): Casting uint64 to int64 covers the full Postgres bigint range
  (-9223372036854775808 to 9223372036854775807). Inside your .sql script, SELECT pg_advisory_lock(:LOCK_ID); accepts both positive
  and negative integer literals directly without extra quoting.
***/
func getMigrationLockId(targetDb string) string {
  h := fnv.New64a()
  //Hashing "migration:" + targetDb gives a deterministic signed integer.
  _, _ = h.Write([]byte("migration:"))
  _, _ = h.Write([]byte(targetDb))
  return strconv.FormatInt(int64(h.Sum64()), 10)
}

//StringPtr is a helper function to return a pointer to a string.
func StringPtr(s string) *string {
  if s == "" {
    return nil
  } else {
    return &s
  }
}

func PtrString(s *string) string {
  if s == nil {
    return ""
  } else {
    return *s
  }
}

//TimePtr is a helper function to return a pointer to a time.Time.
func TimePtr(t time.Time) *time.Time {
  return &t
}

//BoolPtr is a helper function to return a pointer to a bool.
func BoolPtr(b bool) *bool {
  return &b
}

//BytePtr is a helper function to return a pointer to a byte.
func BytePtr(b byte) *byte {
  return &b
}

/***
The SQLSTATE 3D000 message is completely normal on a fresh deployment -- and it's actually a clean signal that the startup
bootstrap logic is working as intended.
"failed to connect to `user=admin_user database=finances`: 127.0.0.1:5432 (localhost): server error: FATAL: database \"finances\" does not exist (SQLSTATE 3D000)"
***/
func (bs *banking) VerifyConnection(ctx context.Context, correlationId string) bool {
  err := bs.bsPool.Ping(ctx)
  if err != nil {
    var pgErr *pgconn.PgError
    if errors.As(err, &pgErr) && (pgErr.Code == "3D000" || pgErr.Code == "28P01") {
      logger.LogInfo(fmt.Sprintf("banking.VerifyConnection: %+v - Database 'finances' or 'admin_user' not initialized yet...", err),
        correlationId)
    } else {
      logger.LogInfo(fmt.Sprintf("banking.VerifyConnection: %+v", err), correlationId)
    }
    return false
  }
  logger.LogInfo("Connected to PostgreSQL database!", correlationId)
  return true
}

func (bs *banking) Ping(ctx context.Context) error {
  return bs.bsPool.Ping(ctx)
}

func (bs *banking) Close() {
  bs.bsPool.Close()
}


/***

package main

import (
  "context"
  "fmt"
  "os/exec"
  "strings"
  "sync"
)

// 1. Thread-safe registry to store memory mutexes per tenant database
var tenantLockRegistry sync.Map

// 2. Thread-safe registry to cache which tenants are fully built
var provisionedTenants sync.Map

func ProvisionTenantDatabase(ctx context.Context, connectionString string, targetDb string, sqlFilePath string) bool {
  // ----------------------------------------------------
  // STEP 1: FAST LOCAL EARLY EXIT
  // ----------------------------------------------------
  // If this Go app already fully built this tenant, exit immediately.
  // Zero mutex contention, zero OS forks, zero network calls.
  if _, alreadyDone := provisionedTenants.Load(targetDb); alreadyDone {
    return true
  }

  // ----------------------------------------------------
  // STEP 2: SCOPED MUTEX (No cross-tenant bottlenecks)
  // ----------------------------------------------------
  // Fetch or create a specific mutex JUST for this tenant database string.
  actualLock, _ := tenantLockRegistry.LoadOrStore(targetDb, &sync.Mutex{})
  tenantMutex := actualLock.(*sync.Mutex)

  tenantMutex.Lock()
  // Re-verify the check under the safety of the lock (Double-Checked Locking)
  if _, alreadyDone := provisionedTenants.Load(targetDb); alreadyDone {
    tenantMutex.Unlock()
    return true
  }
  defer tenantMutex.Unlock()

  // ----------------------------------------------------
  // STEP 3: RUN THE PSQL COMMAND (Postgres takes the wheel)
  // ----------------------------------------------------
  // Go spins up the migration script. The script itself will execute
  // its lock logic (e.g., SET lock_timeout = '5s'; SELECT pg_advisory_lock(hash);)
  cmd := exec.Command("psql", connectionString, "-f", sqlFilePath)
  out, err := cmd.CombinedOutput()

  if err != nil {
    outStr := string(out)
    outLower := strings.ToLower(outStr)

    // Catch your 5s lock timeout string or error code returned by the script
    if strings.Contains(outStr, "55P03") || strings.Contains(outLower, "lock_timeout") || strings.Contains(outLower, "lock timeout") {
      logger.LogError(fmt.Sprintf("[DB Session] Postgres aborted: Script could not acquire advisory lock for %s.", targetDb), correlationId)
      return false
    }

    logger.LogError(fmt.Sprintf("Migration failed for tenant %s: %v\nOutput: %s", targetDb, err, outStr), correlationId)
    return false
  }

  // ----------------------------------------------------
  // STEP 4: MARK AS DONE LOCALLY
  // ----------------------------------------------------
  // Save to memory cache so subsequent goroutines bypass this entire process.
  provisionedTenants.Store(targetDb, true)
  return true
}



***/
