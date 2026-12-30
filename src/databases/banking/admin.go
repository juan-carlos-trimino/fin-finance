package banking

//To fold all block comments:
//  Ctrl+K and Ctrl+/
//To unfold all block comments:
//  Ctrl+K and Ctrl+J

import (
  "bytes"
  "context"
  "crypto/aes"
  "crypto/cipher"
  "crypto/rand"
  "encoding/base64"
  "encoding/hex"
  "errors"
  "finance/config"
  "fmt"
  "hash/fnv"
  "io"
  "strings"
  "time"
  "github.com/jackc/pgx/v5"
  "github.com/jackc/pgx/v5/pgconn"
  "github.com/juan-carlos-trimino/go-logger"
  "golang.org/x/text/unicode/norm"
  "golang.org/x/text/runes"
  "golang.org/x/text/transform"
  "os"
  "os/exec"
  "sort"
  "strconv"
  "unicode"
)

/***
In Postgres' wire protocol, RAISE EXCEPTION sends an ErrorResponse packet and aborts the call immediately, whereas
(config.ConnConfig.)OnNotice only listens for non-fatal NoticeResponse packets (RAISE NOTICE, INFO, WARNING, LOG, DEBUG).

Who receives each message
* When called from Go (pgx/v5): pgx decodes the ErrorResponse into *pgconn.PgError (pgErr.Code, pgErr.Message, pgErr.Detail,
  pgErr.Hint, pgErr.ConstraintName) and returns it in err.
* When called in isolation from psql or a SQL client: psql receives that same ErrorResponse and prints ERROR:... (along with
  DETAIL: if set) to stderr.
***/
const (//????????????????
  minSlugLen = 3
  maxSlugLen = 63
  //Use placeholder syntax (like $1, $2) to safely pass parameters to the function, preventing SQL injection.
  SP_REGISTER_PENDING_TENANT = "CALL fin.register_pending_tenant($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, " +
    "$11, $12, $13, $14, $15, $16, $17, $18, $19, NULL, NULL, NULL, NULL)"
  //Pass null for OUT parameter in the call.
  SP_AUTHENTICATE_USER = "CALL fin.authenticate_user($1, $2, $3, NULL, NULL)"
  //Change password.
  SP_CHANGE_PASSWORD = "CALL fin.change_password($1, $2, $3, $4, NULL)"
  SP_FINALIZE_TENANT_DELETION = "CALL fin.finalize_tenant_deletion($1)"
  SP_PREPARE_TENANT_DELETION = "CALL fin.prepare_tenant_deletion($1, NULL, NULL)"
  QR_UPSERT_USER_DATA =
   `INSERT INTO fin.user_data_vault(user_name, partition_name, partition_data)
    VALUES($1, $2, $3)
    ON CONFLICT(user_name, partition_name)
    DO UPDATE SET
      -- The EXCLUDED pseudo-table holds the values that would have been inserted.
      partition_data = EXCLUDED.partition_data,
      updated_at = CURRENT_TIMESTAMP;`
  QR_SELECT_MIGRATION_NAME =
   `SELECT migration_name
    FROM fin.migration_history
    ORDER BY migration_name ASC;`
  QR_SELECT_USER_DATA =
   `SELECT partition_data
    FROM fin.user_data_vault
    WHERE user_name = $1 AND partition_name = $2;`
  QR_SELECT_USERS =
   `SELECT
     cc.id,
     cc.user_name,
     c.first_name,
     c.middle_name,
     c.last_name
    FROM fin.credentials AS cc
    INNER JOIN fin.customers AS c ON c.id = cc.id
    -- Seamless international case-insensitive range checks
    WHERE cc.user_name COLLATE fin.euro_case_insensitive >= $1  --Lower
      AND ($2::text IS NULL OR cc.user_name COLLATE fin.euro_case_insensitive < $2::text)  --Upper
    -- Sort linguistically across international alphabets
    ORDER BY cc.user_name COLLATE fin.euro_case_insensitive ASC,
             cc.user_name ASC,
             cc.id ASC
    LIMIT $3;`
  /***
  $1: Upper slider range bound (unchanged)
  $2: Last seen user_name string from the previous page (used for the collation boundary evaluation)
  $3: Last seen exact literal user_name from the previous page (handles raw byte tie-breaking)
      Evaluates the exact same string ($2) using the standard binary/byte rules to break casing ties
  $4: Last seen id integer from the previous page (handles absolute primary key tie-breaking)
  $5: The page limit value
  The row-comparison syntax ((col1, col2, col3) > ($2, $2, $3)) and the explicit ORDER BY expression are perfectly aligned to
  match the physical dimensions of the composite B-Tree index. This ensures Postgres can execute a pure Index Scan or Index Only
  Scan, completely avoiding disastrous filesorts.
  ***/
  QR_SELECT_USERS_WITH_CURSOR =  //Next-page keyset query.
   `SELECT
     cc.user_name,
     cc.id,
     c.first_name,
     c.middle_name,
     c.last_name
    FROM fin.credentials AS cc
    INNER JOIN fin.customers AS c ON cc.id = c.id
    WHERE ($1::text IS NULL OR cc.user_name COLLATE fin.euro_case_insensitive < $1::text)  -- upper slider range bound
      -- Keyset pagination seek matching the composite index dimensions exactly
      AND ((cc.user_name COLLATE fin.euro_case_insensitive, cc.user_name, cc.id) > ($2, $2, $3))
    ORDER BY cc.user_name COLLATE fin.euro_case_insensitive ASC,
             cc.user_name ASC,
             cc.id ASC
    LIMIT $4;`
)

var (
  ErrEmailTaken = errors.New("email is already registered")
  ErrUsernameTaken = errors.New("username is already taken")
  ErrSlugExhausted = errors.New("could not reserve a unique slug")
  blockedPrefixes = []string{"xn--", "staging-", "dev-", "test-", "prod-", "internal-"}
  blockedSuffixes = []string{"-admin", "-system"}
  /***
  Letters with strokes, slashes, or ligatures (ø, ł, đ, ß, æ, œ, þ) are standalone code points in Unicode with no canonical
  decomposition, so after NFD they remain non-ASCII bytes and fall into your else if b.Len() > 0 separator branch (turning søren
  into s-ren).
  ***/
  latinReplacer = strings.NewReplacer(
    "ß", "ss", "ẞ", "ss",
    "æ", "ae", "Æ", "ae",
    "œ", "oe", "Œ", "oe",
    "ø", "o", "Ø", "o",
    "ł", "l", "Ł", "l",
    "đ", "d", "Đ", "d",
    "ð", "d", "Ð", "d",
    "þ", "th", "Þ", "th")
)

type Customer struct {
  User_name, Password, First_name, Last_name, Gender, Address1, City, State, Country, Email, Phone, Base_slug, Db_prefix,
  CorrelationId string
  //Nullable types.
  Address2, Middle_name, County, Zip_code *string
  Birth_date *time.Time
}

type Users struct{
  UserName string `db:"user_name"`
  Id int `db:"id"`
  LastName string `db:"last_name"`
  /***
  The most common and idiomatic way to handle nullable columns in Go is to use a pointer to a string (*string). If the value in the
  database is NULL, Go will scan it as a nil pointer.
  ***/
  MiddleName *string `db:"middle_name"`
  FirstName string `db:"first_name"`
}

type PendingTenant struct{
  Id int
  Slug string
  DbName string
  DbUser string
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
  dbExists, dbMigrations := dbSelectMigrationNames(len(sqlFiles), targetUser, targetPw, targetDb, correlationId)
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
  lockId := getMigrationLockId(targetDb)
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
    env := os.Environ()
    if currentIdx == 0 {
      /***
      Scenario A (First Deploy / New Environment):
      The database does not exist. bootstrapFile runs entirely. It creates the database shell and executes every single standard
      table layout or stored procedure inside it. It finishes successfully. Go then proceeds to look at your incremental patches
      (001_xxx.sql onwards).
      ***/
      connString := fmt.Sprintf("host=%s port=%d user=%s password=%s dbname=%s connect_timeout=%d sslmode=%s application_name=%s",
        host, port, defaultUser, defaultPw, defaultDb, pg_connect_timeout, pg_sslmode, pg_app_name)
      args := []string{
        connString,
        "--quiet",
        "--tuples-only",
        "--no-align",
        "--echo-errors",
        "-f", fileName,
        "-v", "ON_ERROR_STOP=1",
        "-v", fmt.Sprintf("TARGET_DB_NAME=%s", targetDb),
        "-v", fmt.Sprintf("TARGET_USER=%s", targetUser),
        "-v", fmt.Sprintf("LOCK_ID=%s", lockId),
        "-v", "LOCK_TIMEOUT='5s'",  //Keep the single quotes in the string value.
      }
      cmd = exec.Command("psql", args...)
      //TENANT_USER_PWD supplies the new tenant role password without exposing it in argv.
      env = append(env, "TENANT_USER_PWD=" + targetPw)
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
      args := []string{
        connString,
        "--quiet",
        "--tuples-only",
        "--no-align",
        "--echo-errors",
        "-f", fileName,
        "-v", "ON_ERROR_STOP=1",
        //"-v", fmt.Sprintf("TARGET_DB_NAME=%s", targetDb),
        //"-v", fmt.Sprintf("TARGET_USER=%s", targetUser),
        "-v", fmt.Sprintf("LOCK_ID=%s", lockId),
        "-v", "LOCK_TIMEOUT='5s'",  //Keep the single quotes in the string value.
        "-v", fmt.Sprintf("MIGRATION_NAME=%s", fileName[: len(fileName) - 4]),
      }
      cmd = exec.Command("psql", args...)
    }
    cmd.Env = env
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
Connecting directly to targetDb and checking for SQLSTATE 3D000 (invalid_catalog_name) handles both the existence check and the
fin.migration_history query in a single round-trip.

Why connecting straight to targetDb works for both cases
* When targetDb already exists (normal migration or retry): pgx.ConnectConfig connects straight to targetDb in one round-trip,
  queries fin.migration_history, and returns true, dbMigrations without ever touching postgres.
* When targetDb doesn't exist yet (first-time bootstrap before 000_*.sql runs): pgx.ConnectConfig fails immediately with
  *pgconn.PgError where pgErr.Code == "3D000", which returns false, []string{} so ExecuteSqlScripts starts at index 0
  (000_admin_db.sql or 000_tenant_db.sql) and creates it.
***/
func dbSelectMigrationNames(sqlFiles int, targetUser, targetPw, targetDb, correlationId string) (bool, []string) {
  db := GetBsInstance()
  ctx := context.Background()
  adminDb := config.GetEnv[string]("POSTGRES_ADMIN_DB")
  var rows pgx.Rows
  var err error
  if targetDb == adminDb {
    rows, err = db.bsPool.Query(ctx, QR_SELECT_MIGRATION_NAME)
  } else {
    //Clone ConnConfig deeply so overriding Database/User/Password never shares mutable state with the finances pool.
    targetCfg := db.bsPool.Config().ConnConfig.Copy()
    //Point the copied connection config to the targetDb database.
    targetCfg.Database = targetDb
    targetCfg.User = targetUser
    targetCfg.Password = targetPw
    targetConn, connErr := pgx.ConnectConfig(ctx, targetCfg)
    if connErr != nil {
      var pgErr *pgconn.PgError
      //3D000 = tenant DB does not exist yet; 28P01 = tenant role does not exist yet.
      if (errors.As(connErr, &pgErr) && (pgErr.Code == "3D000" || pgErr.Code == "28P01")) ||
        strings.Contains(connErr.Error(), "SQLSTATE 3D000") || strings.Contains(connErr.Error(), "SQLSTATE 28P01") {
        return false, []string{}  //Database or role does not exist yet; run 000_*.sql bootstrap.
      }
      logger.LogError(fmt.Sprintf("DbSelectMigrationNames: Error connecting to %s: %v", targetDb, err), correlationId)
      return false, nil
    }
    defer targetConn.Close(ctx)
    rows, err = targetConn.Query(ctx, QR_SELECT_MIGRATION_NAME)
  }
  //
  if err != nil {
    var pgErr *pgconn.PgError
    //If the database does not exist, Postgres returns error code 3D000 (invalid_catalog_name).
    if (errors.As(err, &pgErr) && (pgErr.Code == "3D000" || pgErr.Code == "28P01")) ||
      strings.Contains(err.Error(), "SQLSTATE 3D000") || strings.Contains(err.Error(), "SQLSTATE 28P01") {
      //Database or role (including admin_user on db.bsPool) does not exist yet; run 000_*.sql bootstrap.
      return false, []string{}
    }
    //If the database exists but the table is missing, Postgres returns code 42P01 (undefined_table).
    if errors.As(err, &pgErr) && pgErr.Code == "42P01" {
      logger.LogError("DbSelectMigrationNames: Migration history table missing.", correlationId)
      return false, nil
    }
    logger.LogError(fmt.Sprintf("DbSelectMigrationNames: Query failed: %v", err), correlationId)
    return false, nil
  }
  /***
  Pre-allocate a string slice matching the maximum possible local files. By passing 0 for length and len(sqlFiles) for capacity,
  the slice starts empty but guarantees ZERO heap allocations from resizing as it populates.
  ***/
  dbMigrations := make([]string, 0, sqlFiles)
  /***
  AppendRows automatically handles loop iterations, column parsing, and connection cleanup. Instead of creating a fresh slice
  from scratch, it takes an already allocated slice, fills it directly from the database row stream, and returns the result.
  ***/
  dbMigrations, err = pgx.AppendRows(dbMigrations, rows, pgx.RowTo[string])
  if err != nil {
    logger.LogError(fmt.Sprintf("DbSelectMigrationNames: Cannot parse migration history rows: %v", err), correlationId)
    return false, nil
  }
  return true, dbMigrations
}

/***
GenerateTenantDbPassword creates a random 64-character lowercase hex password (256 bits of entropy) safe for PostgreSQL roles and
libpq without escaping.
***/
func generateTenantDbPassword() (string, error) {
  buf := make([]byte, 32)
  if _, err := rand.Read(buf); err != nil {
    return "", fmt.Errorf("Generate tenant db password: %w", err)
  }
  return hex.EncodeToString(buf), nil
}

/***
EncryptTenantSecret encrypts plaintext with a 32-byte AES-256 key and binds the ciphertext to aad (for example, the tenant Id) so
a stored value cannot be copied onto another tenant's row. Returns base64(nonce || ciphertext).
***/
func EncryptTenantSecret(key []byte, plaintext string, aad []byte) (string, error) {
  if len(key) != 32 {
    return "", errors.New("Encryption key must be exactly 32 bytes for AES-256")
  }
  block, err := aes.NewCipher(key)
  if err != nil {
    return "", fmt.Errorf("Create aes cipher: %w", err)
  }
  gcm, err := cipher.NewGCM(block)
  if err != nil {
    return "", fmt.Errorf("Create gcm: %w", err)
  }
  //Generate a fresh random 12-byte nonce on every encryption call.
  nonce := make([]byte, gcm.NonceSize())
  if _, err := io.ReadFull(rand.Reader, nonce); err != nil {
    return "", fmt.Errorf("Generate nonce: %w", err)
  }
  sealed := gcm.Seal(nonce, nonce, []byte(plaintext), aad)
  return base64.StdEncoding.EncodeToString(sealed), nil
}

func DbAuthenticateUser(ctx context.Context, userName, password, correlationId string) (bool, bool) {
  db := GetBsInstance()
  var status int
  var isAdmin bool = false
  var ok bool = true
  err := db.bsPool.QueryRow(ctx, SP_AUTHENTICATE_USER, userName, password, correlationId).Scan(&status, &isAdmin)
  if err != nil {
    logger.LogError(fmt.Sprintf("DbAuthenticateUser: %v", err), correlationId)
    ok = false
  } else if status < 0 {
    ok = false
  }
  return ok, isAdmin
}

func DbChangePassword(ctx context.Context, userName, oldPassword, newPassword, correlationId string) bool {
  db := GetBsInstance()
  var ok bool = true
  err := db.bsPool.QueryRow(ctx, SP_CHANGE_PASSWORD, userName, oldPassword, newPassword, correlationId).Scan(&ok)
  if err != nil {
    logger.LogError(fmt.Sprintf("DbChangePassword: %v", err), correlationId)
    ok = false
  }
  return ok
}

/***
DeleteUserAndTenantDB prepares deletion (blocking admin accounts and disabling routing), drops the physical tenant database outside
any transaction, and delegates slug retirement plus deletion of the parent row from fin.credentials (cascading to fin.customers,
fin.tenants, and fin.tenant_slug_redirects).

Postgres forbids DROP DATABASE inside any transaction block -- and every procedure call or function runs inside a transaction
context unless you run top-level SQL from the client. Split the deletion into two steps: remove the parent row in fin.credentials
(returning db_name), then run DROP DATABASE from Go outside any transaction.

Idempotent retry on failure: If DROP DATABASE or fin.finalize_tenant_deletion fails midway, re-running DeleteUserAndTenantDB succeeds
cleanly -- fin.prepare_tenant_deletion updates status = 'disabled' again and returns the same db_name, DROP DATABASE IF EXISTS ignores
3D000 if the database is already gone, and fin.finalize_tenant_deletion finishes retiring the slug and deleting the parent row.
***/
func DbDeleteUserAndTenant(ctx context.Context, userId int, correlationId string) bool {
  db := GetBsInstance()
  // Validate non-admin user, disable routing, and fetch db_name in one round-trip.
  var dbName, dbUser *string
  err := db.bsPool.QueryRow(ctx, SP_PREPARE_TENANT_DELETION, userId).Scan(&dbName, &dbUser)
  if err != nil {
    logDbDeleteUserAndTenant("Prepare tenant deletion failed", userId, err, correlationId)
    return false
  }
  //Drop the physical tenant DB outside any transaction (autocommit on pool).
  if dbName != nil && *dbName != "" {
    /***
    DROP DATABASE ... WITH (FORCE) terminates any lingering pooled connections to that tenant database before dropping it
    (supported in PostgreSQL 13+), and pgx.Identifier{*dbName}.Sanitize() safely quotes the identifier since DROP DATABASE cannot
    take $1 bind parameters.
    ***/
    dropSQL := fmt.Sprintf("DROP DATABASE IF EXISTS %s WITH (FORCE);", pgx.Identifier{*dbName}.Sanitize())
    if _, err := db.bsPool.Exec(ctx, dropSQL); err != nil {
      var pgErr *pgconn.PgError
      if !errors.As(err, &pgErr) || pgErr.Code != "3D000" {
        logDbDeleteUserAndTenant(fmt.Sprintf("Drop tenant db %s failed", *dbName), userId, err, correlationId)
        return false
      }
    }
    logger.LogInfo(fmt.Sprintf("Dropped tenant db %s.", *dbName), correlationId)
  }
  //Dropping a database never drops its owner role automatically, because roles live at the cluster level.
  if dbUser != nil && *dbUser != "" {
    dropRoleSQL := fmt.Sprintf("DROP ROLE IF EXISTS %s;", pgx.Identifier{*dbUser}.Sanitize())
    if _, err := db.bsPool.Exec(ctx, dropRoleSQL); err != nil {
      var pgErr *pgconn.PgError
      if !errors.As(err, &pgErr) || pgErr.Code != "42704" {
        logDbDeleteUserAndTenant(fmt.Sprintf("Drop tenant role %s failed", *dbUser), userId, err, correlationId)
        return false
      }
    }
    logger.LogInfo(fmt.Sprintf("Dropped tenant role %s.", *dbUser), correlationId)
  }
  //Retire the current slug and cascade-delete fin.credentials atomically.
  if _, err := db.bsPool.Exec(ctx, SP_FINALIZE_TENANT_DELETION, userId); err != nil {
    logDbDeleteUserAndTenant("Finalize tenant deletion failed", userId, err, correlationId)
    return false
  }
  logger.LogInfo("Finalize tenant deletion.", correlationId)
  return true
}

func logDbDeleteUserAndTenant(stage string, userID int, err error, correlationID string) {
  var pgErr *pgconn.PgError
  if errors.As(err, &pgErr) {
    msg := fmt.Sprintf("%s for user_id=%d (sqlstate=%s): %s", stage, userID, pgErr.Code, pgErr.Message)
    logger.LogError(msg, correlationID)
    return
  }
  logger.LogError(fmt.Sprintf("%s for user_id=%d: %s", stage, userID, err.Error()), correlationID)
}

/***
Invokes fin.register_pending_tenant in a single round-trip and maps 23505 unique violations to typed sentinel errors.
***/
func DbRegisterPendingTenant(ctx context.Context, c *Customer) (*PendingTenant, error) {
  baseSlug := normalizeSlug(c.User_name)
  dbPrefix := strings.ReplaceAll(baseSlug, "-", "_")
  var out PendingTenant
  db := GetBsInstance()
  err := db.bsPool.QueryRow(ctx, SP_REGISTER_PENDING_TENANT, c.User_name, c.Password, c.First_name, c.Middle_name, c.Last_name,
    c.Birth_date, c.Gender, c.Address1, c.Address2, c.City, c.County, c.State, c.Country, c.Zip_code, c.Email, c.Phone, baseSlug,
    dbPrefix, c.CorrelationId).Scan(&out.Id, &out.Slug, &out.DbName, &out.DbUser)
  if err != nil {
    logDbRegisterTenantError(c.User_name, err, c.CorrelationId)
    return nil, err
  }
  return &out, nil
}

func logDbRegisterTenantError(userName string, err error, correlationID string) {
  var pgErr *pgconn.PgError
  if errors.As(err, &pgErr) {
    if pgErr.Code == "23505" {
      switch pgErr.ConstraintName {
      case "uq_credentials_user_name",
           "uq_credentials_email",
           "idx_tenants_slug_covering":
        logger.LogError(fmt.Sprintf("[sqlstate=%s constraint=%s] %s", pgErr.Code, pgErr.ConstraintName, pgErr.Message), correlationID)
        return
      }
    }
    logger.LogError(fmt.Sprintf("[sqlstate=%s] register pending tenant failed for user_name=%s: %s", pgErr.Code, userName,
      pgErr.Message), correlationID)
    return
  }
  logger.LogError(fmt.Sprintf("Register pending tenant failed for user_name=%s: %s", userName, err.Error()), correlationID)
}

/***
Converts a raw username or organization name into a DNS-safe base slug that satisfies fin.tenants CHECK constraints (3..63 chars,
[a-z0-9-], non-numeric).
***/
func normalizeSlug(raw string) string {
  raw = latinReplacer.Replace(raw)
  //Decompose accents (NFD) and drop combining marks, then lowercase.
  t := transform.Chain(norm.NFD, runes.Remove(runes.In(unicode.Mn)), norm.NFC)
  ascii, _, err := transform.String(t, raw)
  if err != nil {
    ascii = raw
  }
  ascii = strings.ToLower(ascii)
  //Keep only ASCII [a-z0-9]; collapse everything else into a single '-'.
  var b strings.Builder
  b.Grow(len(ascii))
  pendingHyphen := false
  for idx := 0; idx < len(ascii); idx++ {
    c := ascii[idx]
    isAlphaNum := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
    if isAlphaNum {
      if pendingHyphen && b.Len() > 0 {
        b.WriteByte('-')
      }
      b.WriteByte(c)
      pendingHyphen = false
    } else if b.Len() > 0 {
      pendingHyphen = true
    }
  }
  slug := b.String()
  //Guard blocked prefixes/suffixes and purely numeric or too-short values.
  for _, pf := range blockedPrefixes {
    if strings.HasPrefix(slug, pf) {
      slug = "s-" + slug
      break
    }
  }
  //
  if slug == "" || len(slug) < minSlugLen || isAllDigits(slug) {
    if slug == "" {
      slug = "slug"
    } else {
      slug = "s-" + slug
    }
    //len(slug) is already at least 3 whenever slug is non-empty; this branch is now purely a safety net. But if the minSlugLen
    //is raised later (say to 4 or 5), then the branch will sastify the minimum.
    if len(slug) < minSlugLen {
      slug += strings.Repeat("0", minSlugLen - len(slug))
    }
  }
  //Cap at 63 bytes without leaving a trailing hyphen.
  if len(slug) > maxSlugLen {
    slug = strings.TrimRight(slug[:maxSlugLen], "-")
  }
  //
  for _, sf := range blockedSuffixes {
    if strings.HasSuffix(slug, sf) {
      if len(slug) + 2 > maxSlugLen {
        slug = strings.TrimRight(slug[:maxSlugLen - 2], "-")
      }
      slug += "-s"
      break
    }
  }
  return slug
}

func isAllDigits(s string) bool {
  for idx := 0; idx < len(s) /* Reads the length from the string header */; idx++ {
    if s[idx] < '0' || s[idx] > '9' {
      return false
    }
  }
  return len(s) > 0  //If empty, returns false.
}

/***
EnsureOrLoadTenantDbPassword returns the plaintext PostgreSQL role password for tenantId. If db_pwd_ciphertext is already stored
on fin.tenants (for example, when retrying a failed provisioning run), it looks up the matching key version in masterKeys and
decrypts it. Otherwise, it generates, encrypts, and saves a new password under currentKeyVersion.
***/
func EnsureOrLoadTenantDbPassword(ctx context.Context, tenantId int) (string, error) {
  const query = `
    SELECT
      db_pwd_ciphertext,
      db_pwd_key_version
    FROM fin.tenants
    WHERE id = $1;
  `
  var storedCiphertext *string
  var storedKeyVersion int16
  db := GetBsInstance()
  if err := db.bsPool.QueryRow(ctx, query, tenantId).Scan(&storedCiphertext, &storedKeyVersion); err != nil {
    return "", fmt.Errorf("Load db_pwd_ciphertext for tenant %d: %w", tenantId, err)
  }
  //Reuse the persisted password on retry so we never drift from a role password that 000_tenant_db.sql already applied.
  if storedCiphertext != nil && *storedCiphertext != "" {
    key, ok := config.DbPwdMasterKeys[storedKeyVersion]
    if !ok {
      return "", fmt.Errorf("Missing master key for version %d (tenant %d)", storedKeyVersion, tenantId)
    }
    return loadTenantDbPassword(key, tenantId, *storedCiphertext)
  }
  currentKey, ok := config.DbPwdMasterKeys[config.CurrentDbPwdKeyVersion]
  if !ok {
    return "", fmt.Errorf("Missing master key for current version %d (tenant %d)", config.CurrentDbPwdKeyVersion, tenantId)
  }
  return createAndStoreTenantDbPassword(ctx, currentKey, config.CurrentDbPwdKeyVersion, tenantId)
}

/***
loadTenantDbPassword decrypts the stored ciphertext when opening a pool for tenantId.
***/
func loadTenantDbPassword(masterKey []byte, tenantId int, storedCiphertext string) (string, error) {
  /***
  Bind aad to an immutable column: Pass something that never changes for that tenant row (like
  []byte(strconv.FormatInt(tenant.Id, 10))) rather than targetUser, so renaming targetUser later will not invalidate the stored
  ciphertext.
  ***/
  aad := []byte(strconv.Itoa(tenantId))
  plainPwd, err := decryptTenantSecret(masterKey, storedCiphertext, aad)
  if err != nil {
    return "", fmt.Errorf("Load tenant %d db password: %w", tenantId, err)
  }
  return plainPwd, nil
}

/***
decryptTenantSecret decodes and authenticates a value produced by EncryptTenantSecret using the same 32-byte key and aad.
***/
func decryptTenantSecret(key []byte, encoded string, aad []byte) (string, error) {
  if len(key) != 32 {
    return "", errors.New("Encryption key must be exactly 32 bytes for AES-256")
  }
  raw, err := base64.StdEncoding.DecodeString(encoded)
  if err != nil {
    return "", fmt.Errorf("Decode ciphertext: %w", err)
  }
  block, err := aes.NewCipher(key)
  if err != nil {
    return "", fmt.Errorf("Create aes cipher: %w", err)
  }
  gcm, err := cipher.NewGCM(block)
  if err != nil {
    return "", fmt.Errorf("Create gcm: %w", err)
  }
  nonceSize := gcm.NonceSize()
  if len(raw) < nonceSize {
    return "", errors.New("Ciphertext too short")
  }
  nonce, ciphertext := raw[:nonceSize], raw[nonceSize:]
  plaintext, err := gcm.Open(nil, nonce, ciphertext, aad)
  if err != nil {
    return "", fmt.Errorf("Decrypt tenant secret: %w", err)
  }
  return string(plaintext), nil
}

/***
createAndStoreTenantDbPassword generates a new random DB password for tenantId, encrypts it with masterKey bound to tenantId,
persists the ciphertext and keyVersion via SaveTenantDbPassword, and returns the plaintext password in memory for immediate
psql provisioning.
***/
func createAndStoreTenantDbPassword(ctx context.Context, masterKey []byte, keyVersion int16, tenantId int) (string, error) {
  plainPwd, err := generateTenantDbPassword()
  if err != nil {
    return "", err
  }
  //Bind ciphertext to the immutable tenant Id so rows cannot be swapped.
  aad := []byte(strconv.Itoa(tenantId))
  encrypted, err := EncryptTenantSecret(masterKey, plainPwd, aad)
  if err != nil {
    return "", fmt.Errorf("Encrypt tenant %d db password: %w", tenantId, err)
  }
  //Save before running psql so a mid-run crash never leaves an orphaned role whose password was discarded.
  if err := saveTenantDbPassword(ctx, tenantId, encrypted, keyVersion); err != nil {
    return "", fmt.Errorf("Store tenant %d db password: %w", tenantId, err)
  }
  return plainPwd, nil
}

/***
saveTenantDbPassword stores the AES-256-GCM encrypted PostgreSQL role password and key version for tenantsId.
***/
func saveTenantDbPassword(ctx context.Context, tenantId int, ciphertext string, keyVersion int16) error {
  /***
  Practical notes when wiring it into your tenant table
  * Bind aad to an immutable column. Pass something that never changes for that tenant row (like
    []byte(strconv.FormatInt(tenant.ID, 10))) rather than targetUser, so renaming targetUser later will not invalidate the
    stored ciphertext.
  * Store a key version column alongside it: Adding a small integer column (such as db_pwd_key_version SMALLINT NOT NULL
    DEFAULT 1) lets you introduce key 2, re-encrypt rows in the background without touching PostgreSQL roles, and retire key 1
    once no rows reference it.
  * Column sizing: A 64-character hex password plus a 12-byte nonce and 16-byte GCM authentication tag totals 92 raw bytes,
    which base64-encodes to 124 ASCII characters—TEXT holds it with no length limit to maintain.
  ***/
  //Concurrency: The WHERE ... AND (... OR ...) predicate stops a second worker from overwriting the first worker's ciphertext.
  const query = `
    UPDATE fin.tenants
    SET
      db_pwd_ciphertext = $1,
      db_pwd_key_version = $2
    WHERE id = $3 AND (db_pwd_ciphertext IS NULL OR db_pwd_ciphertext = '');
  `
  db := GetBsInstance()
  tag, err := db.bsPool.Exec(ctx, query, ciphertext, keyVersion, tenantId)
  if err != nil {
    return fmt.Errorf("Update db_pwd_ciphertext for tenant %d: %w", tenantId, err)
  }
  //
  if tag.RowsAffected() != 1 {
    return fmt.Errorf("Update db_pwd_ciphertext for tenant %d: expected 1 row, updated %d", tenantId, tag.RowsAffected())
  }
  return nil
}

func DbSaveUserData(ctx context.Context, userName, partitionName, correlationId string, jsonBytes []byte) bool {
  db := GetBsInstance()
  //Use to modify data or database state.
  result, err := db.bsPool.Exec(ctx, QR_UPSERT_USER_DATA, userName, partitionName, jsonBytes)
  if err != nil {
    logger.LogError(fmt.Sprintf("DbSaveUserData: %v", err), correlationId)
    return false
  }
  logger.LogInfo(fmt.Sprintf("DbSaveUserData: Succeeded. Rows affected %d", result.RowsAffected()), correlationId)
  return true
}

func DbFetchUserData(ctx context.Context, userName, partitionName, correlationId string) []byte {
  db := GetBsInstance()
  var jsonBytes []byte
  //Use if expecting exactly one row (or zero if not found).
  err := db.bsPool.QueryRow(ctx, QR_SELECT_USER_DATA, userName, partitionName).Scan(&jsonBytes)
  if err != nil {
    if errors.Is(err, pgx.ErrNoRows) {
      logger.LogInfo("DbFetchUserData: Succeeded. No record found.", correlationId)
      return []byte{}  //Empty slice.
    }
    logger.LogError(fmt.Sprintf("DbFetchUserData: %v", err), correlationId)
    return nil
  }
  return jsonBytes
}

func DbFetchUsers(ctx context.Context, lowerBound string, upperBound *string, limit, lastId int, lastUserName , correlationId string) []Users {
  db := GetBsInstance()
  var err error = nil
  var rows pgx.Rows = nil
  /***
  The industry-standard, most reliable way to implement this pattern with pgx is to pass the fully formed regular expression
  string directly as a single argument from Go, rather than attempting string concatenation inside the database layer.
  Completely case-insensitive: The database engine treats the range as case-blind automatically using the regex operator.
  ***/
  if lastUserName == "" {
    //Zero, one, or many rows.
    rows, err = db.bsPool.Query(ctx, QR_SELECT_USERS, lowerBound, upperBound, limit)
  } else {
    rows, err = db.bsPool.Query(ctx, QR_SELECT_USERS_WITH_CURSOR, upperBound, lastUserName, lastId, limit)
  }
  if err != nil {
    logger.LogError(fmt.Sprintf("DbFetchUsers: %v", err), correlationId)
    return nil
  }
  /***
  CollectRows infers the type, allocates the slice, and appends rows efficiently.
  rows.Close() is automatically called by CollectRows.
  ***/
  users, err := pgx.CollectRows(rows, pgx.RowToStructByName[Users])
  if err != nil {
    logger.LogError(fmt.Sprintf("DbFetchUsers - collecting rows failed: %v", err), correlationId)
    return nil
  }
  //Go always passes and returns slices by value, which means it copies and returns the slice header.
  return users
}
