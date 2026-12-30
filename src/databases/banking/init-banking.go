package banking

//To fold all block comments:
//  Ctrl+K and Ctrl+/
//To unfold all block comments:
//  Ctrl+K and Ctrl+J

import (
  "context"
  "crypto/aes"
  "crypto/cipher"
  "encoding/base64"
  "errors"
  "fmt"
  "finance/config"
  "github.com/jackc/pgx/v5"
  "github.com/jackc/pgx/v5/pgconn"
  "github.com/jackc/pgx/v5/pgxpool"
  "github.com/juan-carlos-trimino/go-logger"
  "regexp"
  "strconv"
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
  /***
  Restrict to lowercase ASCII identifiers up to PostgreSQL's 63-byte limit.
  Strict input validation: Allow only letters, numbers, and underscores.
  It stops malicious SQL characters (like ';', '--', '"') completely (preventing SQL injection).
  ***/
  isDbNameValid = regexp.MustCompile(`^[a-z_][a-z0-9_]{0,62}$`).MatchString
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

/***
SaveTenantDbPassword stores the AES-256-GCM encrypted PostgreSQL role password and key version for tenantsId.
***/
func SaveTenantDbPassword(ctx context.Context, tenantId int, ciphertext string, keyVersion int16) error {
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

/***
CreateAndStoreTenantDbPassword generates a new random DB password for tenantId, encrypts it with masterKey bound to tenantId,
persists the ciphertext and keyVersion via SaveTenantDbPassword, and returns the plaintext password in memory for immediate
psql provisioning.
***/
func CreateAndStoreTenantDbPassword(ctx context.Context, masterKey []byte, keyVersion int16, tenantId int) (string, error) {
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
  if err := SaveTenantDbPassword(ctx, tenantId, encrypted, keyVersion); err != nil {
    return "", fmt.Errorf("Store tenant %d db password: %w", tenantId, err)
  }
  return plainPwd, nil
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
    return LoadTenantDbPassword(key, tenantId, *storedCiphertext)
  }
  currentKey, ok := config.DbPwdMasterKeys[config.CurrentDbPwdKeyVersion]
  if !ok {
    return "", fmt.Errorf("Missing master key for current version %d (tenant %d)", config.CurrentDbPwdKeyVersion, tenantId)
  }
  return CreateAndStoreTenantDbPassword(ctx, currentKey, config.CurrentDbPwdKeyVersion, tenantId)
}




/***
LoadTenantDbPassword decrypts the stored ciphertext when opening a pool for tenantId.
***/
func LoadTenantDbPassword(masterKey []byte, tenantId int, storedCiphertext string) (string, error) {
  /***
  Bind aad to an immutable column: Pass something that never changes for that tenant row (like
  []byte(strconv.FormatInt(tenant.Id, 10))) rather than targetUser, so renaming targetUser later will not invalidate the stored
  ciphertext.
  ***/
  aad := []byte(strconv.Itoa(tenantId))
  plainPwd, err := DecryptTenantSecret(masterKey, storedCiphertext, aad)
  if err != nil {
    return "", fmt.Errorf("Load tenant %d db password: %w", tenantId, err)
  }
  return plainPwd, nil
}

/***
DecryptTenantSecret decodes and authenticates a value produced by EncryptTenantSecret using the same 32-byte key and aad.
***/
func DecryptTenantSecret(key []byte, encoded string, aad []byte) (string, error) {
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
