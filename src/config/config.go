package config

import (
  "encoding/base64"
  "fmt"
  "os"
  "os/user"
  "strconv"
  "time"
)

var (
  //CurrentDbPwdKeyVersion is stamped into fin.tenants.db_pwd_key_version whenever a new tenant password is encrypted.
  CurrentDbPwdKeyVersion int16 = 1
  //DbPwdMasterKeys maps each key version number to its raw 32-byte AES-256 key.
  DbPwdMasterKeys map[int16][]byte
)

//decodeAes256Key decodes a base64 string and verifies it is exactly 32 bytes.
func decodeAes256Key(envName string, encoded string) []byte {
  key, err := base64.StdEncoding.DecodeString(encoded)
  if err != nil || len(key) != 32 {
    panic(fmt.Sprintf("%s must be base64 for exactly 32 bytes: %v", envName, err))
  }
  return key
}

/***
Call config.InitDbPwdMasterKeys() once at the top of main(). Put it right next to the DB singleton initialization so the app fails
fast on startup if TENANT_DB_PWD_KEY_V1 is missing or malformed.

Require TENANT_DB_PWD_KEY_V1 while optionally loading TENANT_DB_PWD_KEY_V2 when present -- so pods running with only V1 start
cleanly today, and adding V2 in Kubernetes later activates it automatically without breaking old rows.

Zero-downtime rotation order in Kubernetes
1. Add TENANT_DB_PWD_KEY_V2 to postgres-secret in Terraform while keeping TENANT_DB_PWD_KEY_V1 in place, then run terraform apply.
2. Roll the Go Deployment (kubectl rollout restart) -- new tenants immediately encrypt under version 2, while existing rows
   stamped with 1 still decrypt using DbPwdMasterKeys[1].
3. Re-encrypt existing db_pwd_key_version = 1 rows in fin.tenants to version 2 (no PostgreSQL ALTER ROLE needed), and only remove
   TENANT_DB_PWD_KEY_V1 once zero rows reference version 1.
***/
func InitDbPwdMasterKeys() {
  keys := map[int16][]byte{
    1: decodeAes256Key("TENANT_DB_PWD_KEY_V1", GetEnv[string]("TENANT_DB_PWD_KEY_V1")),
  }
  CurrentDbPwdKeyVersion = 1
  if encodedV2 := os.Getenv("TENANT_DB_PWD_KEY_V2"); encodedV2 != "" {
    keys[2] = decodeAes256Key("TENANT_DB_PWD_KEY_V2", encodedV2)
    CurrentDbPwdKeyVersion = 2
  }
  DbPwdMasterKeys = keys
}

/***
Call at the top of main() before environment variables are reqiored.

InitEnvDefaults sets missing environment variables in the process environment so both the Go app and child processes (like psql)
inherit them.

CALL InitEnvDefaults() BEFORE config.InitDbPwdMasterKeys().
***/
func InitEnvDefaults() error {
  defaults := map[string]string{
    "USER": defaultUser(),
    "APP_HOST": "localhost",
    "HTTP": "true",
    "HTTP_PORT": "8080",
    "HTTPS": "false",
    "HTTPS_PORT": "8443",
    "SERVER_SHUTDOWN_TIMEOUT": "15s",  //Enforce a timeout during the Shutdown call.
    "POSTGRES_DB": "postgres",
    "POSTGRES_USER": "postgres",
    "POSTGRES_PASSWORD": "postgres",
    "POSTGRES_PATH_ADMIN_SCRIPT": "../IaC-app/utilities/postgres/sql/baseline/admin/",
    "POSTGRES_PATH_TENANT_SCRIPT": "../IaC-app/utilities/postgres/sql/baseline/tenants/",
    "POSTGRES_ADMIN_DB": "finances",
    "POSTGRES_ADMIN_USER": "admin_user",
    "POSTGRES_ADMIN_PASSWORD": "12345",
    "PGPORT": "5432",
    "POSTGRES_SERVICE": "localhost",
    "POSTGRES_SSLMODE": "disable",
    "POSTGRES_CONNECT_TIMEOUT": "4",
    "POSTGRES_APP_NAME": "terminal",
    //Fixed dev-only key generated once via 'openssl rand -base64 32'.
    "TENANT_DB_PWD_KEY_V1": "3MvWCXYScyr3hHn5CjyIae217XH2+yUOV9P3MdgGHmk=",
    "REDIS_SERVICE": "localhost:6379",
    "REDIS_PASSWORD": "redis_test",
    "PPROF": "false",
    "PREVENT_PROBES_OUTPUT": "false",
    "RUNNING_K8S": "false",
    "S3_STORAGE": "false",
  }
  _, inK8s := os.LookupEnv("KUBERNETES_SERVICE_HOST")
  for key, defaultVal := range defaults {
    //Never fall back to the local dev encryption key inside a Kubernetes pod.
    if inK8s && key == "TENANT_DB_PWD_KEY_V1" {
      continue
    }
    //Only fills in keys that were neither set by Kubernetes nor baked into the image.
    if _, exists := os.LookupEnv(key); !exists {
      if err := os.Setenv(key, defaultVal); err != nil {
        return fmt.Errorf("Failed to set default environment variable %s: %w", key, err)
      }
    }
  }
  return nil
}

/***
GetEnv reads an environment variable as T (string, int, bool, or time.Duration).
Panics at startup if missing or invalid so misconfigurations fail fast.
***/
func GetEnv[T any](key string) T {
  val, exists := os.LookupEnv(key)
  if !exists {
    panic(fmt.Sprintf("Required environment variable %s is not set", key))
  }
  var zero T
  var parsed any
  var err error
  switch any(zero).(type) {
  case string:
    parsed = val
  case int:
    parsed, err = strconv.Atoi(val)
  case int32:
    var v int64
    /***
    strconv.ParseInt always returns int64 -- the 32 just tells ParseInt to return a range error if the number doesn't fit in 32
    bits (-2,147,483,648 to 2,147,483,647).
    Why int32 Is Useful Alongside int64
    * int32 matches libraries like pgxpool.Config (config.MaxConns and config.MinConns are int32).
    * int64 matches things like LOCK_ID for pg_advisory_lock(bigint) or file/byte sizes.
    ***/
    v, err = strconv.ParseInt(val, 10/*base*/, 32/*size*/)
    parsed = int32(v)
  case int64:
    parsed, err = strconv.ParseInt(val, 10, 64)
  case bool:
    parsed, err = strconv.ParseBool(val)
  case time.Duration:
    parsed, err = time.ParseDuration(val)
  default:
    panic(fmt.Sprintf("Unsupported type %T for environment variable %s", zero, key))
  }
  //
  if err != nil {
    panic(fmt.Sprintf("Invalid value for %s (%q): %v", key, val, err))
  }
  return parsed.(T)
}

func defaultUser() string {
  if u, err := user.Current(); err == nil && u.Username != "" {
    return u.Username
  }
  return strconv.Itoa(os.Getuid())
}
