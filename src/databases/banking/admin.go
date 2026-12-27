package banking

//To fold all block comments:
//  Ctrl+K and Ctrl+/
//To unfold all block comments:
//  Ctrl+K and Ctrl+J

import (
  "context"
  "errors"
  "finance/config"
  "fmt"
  "time"
  "github.com/jackc/pgx/v5"
  "github.com/jackc/pgx/v5/pgconn"
  "github.com/juan-carlos-trimino/go-logger"
  "golang.org/x/crypto/bcrypt"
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
const (
  //Use placeholder syntax (like $1, $2) to safely pass parameters to the function, preventing SQL injection.
  // SP_ADD_CUSTOMER = "CALL fin.add_customer($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, " +
  //                                         "$11, $12, $13, $14, $15, $16, $17, $18, $19, NULL, NULL, NULL)"
  SP_REGISTER_PENDING_TENANT = "CALL fin.register_pending_tenant($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, " +
    "$11, $12, $13, $14, $15, $16, $17, $18, $19, NULL, NULL, NULL)"
  //Pass null for OUT parameter in the call.
  SP_AUTHENTICATE_USER = "CALL fin.authenticate_user($1, $2, $3, NULL, NULL)"
  //Change password.
  SP_CHANGE_PASSWORD = "CALL fin.change_password($1, $2, $3, $4, NULL)"
  SP_FINALIZE_TENANT_DELETION = "CALL fin.finalize_tenant_deletion($1)"
  SP_PREPARE_TENANT_DELETION = "CALL fin.prepare_tenant_deletion($1, NULL)"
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
  QR_SELECT_DB_EXISTS = "SELECT EXISTS(SELECT 1 FROM pg_database WHERE datname = $1);"
  QR_SELECT_USER_DATA =
   `SELECT partition_data
    FROM fin.user_data_vault
    WHERE user_name = $1 AND partition_name = $2;`
  QR_DELETE_USER =//????????????????????
   `DELETE
    FROM fin.customers
    WHERE id = $1;`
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

type CustomersContactDetails struct {  //Struct tags.
  Id int32  `db:"id"`
  Birth_date *time.Time  `db:"birth_date"`
  Gender string  `db:"gender"`
  Address1 string  `db:"address1"`
  Address2 *string  `db:"address2"`
  City_name string  `db:"city_name"`
  State_name string  `db:"state_name"`
  Country_name string  `db:"country_name"`
  Zip_code *string  `db:"zip_code"`
  Email string  `db:"email"`
  Phone string  `db:"phone"`
  Created_at time.Time  `db:"created_at"`
  Updated_at time.Time  `db:"updated_at"`
}

// func DbAddCustomer(c *Customer, ctx context.Context, correlationId string) error {
//   db := GetBsInstance()
//   //Use Exec when the stored procedure does not return a result set.
//   _, err := db.bsPool.Exec(ctx, SP_REGISTER_PENDING_TENANT, c.User_name, c.Password, c.First_name, c.Middle_name,
//     c.Last_name, c.Birth_date, c.Gender, c.Address1, c.Address2, c.City, c.County, c.State, c.Country, c.Zip_code, c.Email,
//     c.Phone)
//   if err != nil {
//     logger.LogError(fmt.Sprintf("SP fin.register_pending_tenant: %v", err), correlationId)
//   } else {
//     logger.LogInfo(fmt.Sprintf("SP fin.register_pending_tenant succeeded. Username: %s", c.User_name), correlationId)
//   }
//   return err
// }

/***
Hash in the backend/application layer, if possible: Hashing within the database can expose plain-text passwords in query logs. Hashing
the password in your application code before sending it to the database is often a safer practice. This function should be used during
user registration.
***/
func HashAndSaltPassword(password, correlationId string) string {
  /***
  Use strong algorithms: Modern algorithms such as Argon2, bcrypt, or PBKDF2 are recommended over older ones like MD5 or SHA-1, which are
  considered broken for password hashing. Use GenerateFromPassword to hash & salt the password. The cost can be any value you want, but
  DefaultCost is a good starting point.
  ***/
  hash, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
  if err != nil {
    logger.LogError(fmt.Sprintf("Error on DbHashAndSaltPassword: %v", err), correlationId)
    return ""
  }
  /***
  The resulting hash string includes the salt and all necessary parameters, which should be stored in the database. GenerateFromPassword
  returns a byte slice, so convert it to a string for storage.
  ***/
  return string(hash)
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

func DbGetCustomersContactDetails(ctx context.Context, correlationId string) bool {
  db := GetBsInstance()
  var ok bool = true
  //Call the function returning SETOF/TABLE. Use to read data and inspect rows.
  rows, err := db.bsPool.Query(ctx, "SELECT * FROM fin.get_customers_contact_details()")
  if err != nil {
    logger.LogError(fmt.Sprintf("DbGetCustomersContactDetails: %v", err), correlationId)
    ok = false
  } else {
    var users []CustomersContactDetails
    //Automatically scans all rows into a slice of User structs.
    users, err := pgx.CollectRows(rows, pgx.RowToStructByName[CustomersContactDetails])
    if err != nil {
      logger.LogError(fmt.Sprintf("DbGetCustomersContactDetails: %v", err), correlationId)
      ok = false
    } else {
      for _, user := range users {
        fmt.Printf("Id: %d, Birth_date: %v, Gender: %s, Address1: %s, Address2: %s, City_name: %s, State_name: %s, Country_name: %s, Zip_code: %s, Email: %s, Phone: %s, Created_at: %v, Updated_at: %v\n", user.Id, user.Birth_date.Format("2006-01-02"), user.Gender, user.Address1, PtrString(user.Address2), user.City_name, user.State_name, user.Country_name, PtrString(user.Zip_code), user.Email, user.Phone, user.Created_at, user.Updated_at)
      }
    }
  }
  return ok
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

func DbDeleteUser(ctx context.Context, primaryKey int, correlationId string) bool {
  db := GetBsInstance()
  //It executes the command and returns a command tag indicating how many rows were affected, without expecting a result set.
  cmdTag, err := db.bsPool.Exec(ctx, QR_DELETE_USER, primaryKey)
  if err != nil {
    logger.LogError(fmt.Sprintf("DbDeleteUser: %v", err), correlationId)
    return false
  }
  //Optional: Verify that a row was actually found and deleted.
  if cmdTag.RowsAffected() == 0 {
    logger.LogInfo(fmt.Sprintf("DbDeleteUser: No customer found with id %d", primaryKey), correlationId)
  } else {
    logger.LogInfo(fmt.Sprintf("DbDeleteUser: Customer found with id %d", primaryKey), correlationId)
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
func DbSelectMigrationNames(sqlFiles int, targetUser, targetPw, targetDb, correlationId string) (bool, []string) {
  db := GetBsInstance()
  ctx := context.Background()
  adminDb := db.bsPool.Config().ConnConfig.Database
  var rows pgx.Rows
  var err error
  if targetDb == adminDb {
    rows, err = db.bsPool.Query(ctx, QR_SELECT_MIGRATION_NAME)
  } else {
    //Get a copy of the config from the already-initialized pool.
    targetCfg := db.bsPool.Config()
    //Point the copied connection config to the targetDb database.
    targetCfg.ConnConfig.Database = targetDb
    targetCfg.ConnConfig.User = targetUser
    targetCfg.ConnConfig.Password = targetPw
    targetConn, err := pgx.ConnectConfig(ctx, targetCfg.ConnConfig)
    if err != nil {
      var pgErr *pgconn.PgError
      if errors.As(err, &pgErr) && pgErr.Code == "3D000" {
        return false, []string{}  //Database does not exist yet; run 000_*.sql bootstrap.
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
    if errors.As(err, &pgErr) {
      //If the database does not exist, Postgres returns error code 3D000 (invalid_catalog_name).
      if pgErr.Code == "3D000" {
        return false, []string{}
      }
      //If the database exists but the table is missing, Postgres returns code 42P01 (undefined_table).
      if pgErr.Code == "42P01" {
        logger.LogError("DbSelectMigrationNames: Migration history table missing.", correlationId)
        return false, nil
      }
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
func DeleteUserAndTenantDB(ctx context.Context, userId int, correlationId string) bool {
  db := GetBsInstance()
  // Validate non-admin user, disable routing, and fetch db_name in one round-trip.
  var dbName *string
  err := db.bsPool.QueryRow(ctx, SP_PREPARE_TENANT_DELETION, userId).Scan(&dbName)
  if err != nil {
    logDbDeleteTenantError("Prepare tenant deletion failed", userId, err, correlationId)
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
        logDbDeleteTenantError(fmt.Sprintf("Drop tenant db %s failed", *dbName), userId, err, correlationId)
        return false
      }
    }
  }
  //Retire the current slug and cascade-delete fin.credentials atomically.
  if _, err := db.bsPool.Exec(ctx, SP_FINALIZE_TENANT_DELETION, userId); err != nil {
    logDbDeleteTenantError("Finalize tenant deletion failed", userId, err, correlationId)
    return false
  }
  return true
}

func logDbDeleteTenantError(stage string, userID int, err error, correlationID string) {
  var pgErr *pgconn.PgError
  if errors.As(err, &pgErr) {
    msg := fmt.Sprintf("%s for user_id=%d (sqlstate=%s): %s", stage, userID, pgErr.Code, pgErr.Message)
    logger.LogError(msg, correlationID)
    return
  }
  logger.LogError(fmt.Sprintf("%s for user_id=%d: %s", stage, userID, err.Error()), correlationID)
}

/***
***/
func ProvisionPendingTenant(ctx context.Context, tenant *PendingTenant, correlationId string) bool {
  if tenant == nil || tenant.DbName == "" {
    logger.LogError("Provision pending tenant failed: tenant or db_name is empty", correlationId)
    return false
  }
  db := GetBsInstance()
  //Create the physical tenant database outside any transaction (autocommit on pool).
  ok := ExecuteSqlScripts("000_tenant_db.sql", config.GetEnv[string]("POSTGRES_PATH_TENANT_SCRIPT"),
    config.GetEnv[string]("POSTGRES_ADMIN_DB"), config.GetEnv[string]("POSTGRES_ADMIN_USER"),
    config.GetEnv[string]("POSTGRES_ADMIN_PASSWORD"), correlationId)
  if !ok {
    return false
  }
  //Activate the tenant so live routing starts serving tenant.Slug.
  tag, err := db.bsPool.Exec(ctx,
    `UPDATE fin.tenants
     SET status = 'active',
     updated_at = CURRENT_TIMESTAMP
     WHERE id = $1 AND
           status IN ('pending', 'active');`, tenant.Id)
  if err != nil {
    logDbProvisionTenantError(fmt.Sprintf("Activate tenant %s failed", tenant.DbName), tenant.Id, err, correlationId)
    return false
  }
  //
  if tag.RowsAffected() == 0 {
    logger.LogError(fmt.Sprintf("Activate tenant failed for tenant_id=%d db_name=%s: no pending or active row found",
      tenant.Id, tenant.DbName), correlationId)
    return false
  }
  return true
}

func logDbProvisionTenantError(stage string, tenantId int, err error, correlationId string) {
  var pgErr *pgconn.PgError
  if errors.As(err, &pgErr) {
    logger.LogError(fmt.Sprintf("[sqlstate=%s] %s for tenant_id=%d: %s", pgErr.Code, stage, tenantId, pgErr.Message), correlationId)
    return
  }
  logger.LogError(fmt.Sprintf("%s for tenant_id=%d: %s", stage, tenantId, err.Error()), correlationId)
}
