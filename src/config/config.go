package config

import (
  "fmt"
  "github.com/juan-carlos-trimino/go-logger"
  "os"
  "strconv"
  "time"
)

func GetServer() string {
  if ev, exists := os.LookupEnv("APP_HOST"); exists {
    return ev
  }
  return "localhost"  //Default value.
}

func GetHttp(correlationId string) bool {
  if ev, exists := os.LookupEnv("HTTP"); exists {
    v, err := strconv.ParseBool(ev)
    if err == nil {
      return v
    } else {
      logger.LogInfo(fmt.Sprintf("%s - (Default: true).", err), correlationId)
    }
  }
  return true
}

func GetHttpPort(correlationId string) int {
  if ev, exists := os.LookupEnv("HTTP_PORT"); exists {
    v, err := strconv.Atoi(ev)
    if err == nil {
      return v
    } else {
      logger.LogInfo(fmt.Sprintf("%s - (Default: 8080).", err), correlationId)
    }
  }
  return 8080
}

func GetHttps(correlationId string) bool {
  if ev, exists := os.LookupEnv("HTTPS"); exists {
    v, err := strconv.ParseBool(ev)
    if err == nil {
      return v
    } else {
      logger.LogInfo(fmt.Sprintf("%s - (Default: false).", err), correlationId)
    }
  }
  return false
}

func GetHttpsPort(correlationId string) int {
  if ev, exists := os.LookupEnv("HTTPS_PORT"); exists {
    v, err := strconv.Atoi(ev)
    if err == nil {
      return v
    } else {
      logger.LogInfo(fmt.Sprintf("%s - (Default: 8443).", err), correlationId)
    }
  }
  return 8443
}

func GetK8s(correlationId string) bool {
  if ev, exists := os.LookupEnv("K8S"); exists {
    v, err := strconv.ParseBool(ev)
    if err == nil {
      return v
    } else {
      logger.LogInfo(fmt.Sprintf("%s - (Default: false).", err), correlationId)
    }
  }
  return false
}

func GetPostgresHost(correlationId string) string {
  if GetK8s(correlationId) {
    return "fin-postgres-master-headless"
  }
  return "localhost"
}

func GetPostgresPort() int {
  if ev, exists := os.LookupEnv("PGPORT"); exists {
    v, _ := strconv.Atoi(ev)
    return v
  }
  return 5432
}

func GetPostgresDefaultDb() string {
  if ev, exists := os.LookupEnv("POSTGRES_DB"); exists {
    return ev
  }
  return "postgres"  //Default value.
}

func GetPostgresDefaultUser() string {
  if ev, exists := os.LookupEnv("POSTGRES_USER"); exists {
    return ev
  }
  return "postgres"  //Default value.
}

func GetPostgresDefaultPassword() string {
  if ev, exists := os.LookupEnv("POSTGRES_PASSWORD"); exists {
    return ev
  }
  return "postgres"  //Default value.
}

func GetPostgresPathToAdminScript() string {
  if ev, exists := os.LookupEnv("POSTGRES_PATH_ADMIN_SCRIPT"); exists {
    return ev
  }
  return "../IaC-app/utilities/postgres/sql/baseline/admin/"  //Default value.
}

func GetPostgresAdminUser() string {
  if ev, exists := os.LookupEnv("POSTGRES_ADMIN_USER"); exists {
    return ev
  }
  return "admin_user"  //Default value.
}

func GetPostgresAdminPassword() string {
  if ev, exists := os.LookupEnv("POSTGRES_ADMIN_PASSWORD"); exists {
    return ev
  }
  return "12345"  //Default value.
}

func GetPostgresAdminDb() string {
  if ev, exists := os.LookupEnv("POSTGRES_ADMIN_DB"); exists {
    return ev
  }
  return "finances"  //Default value.
}






func GetServerShutdownTimeout(correlationId string) time.Duration {
  //Enforce a timeout during the Shutdown call.
  if ev, exists := os.LookupEnv("SERVER_SHUTDOWN_TIMEOUT"); exists {
    v, err := strconv.ParseInt(ev, 10/*base*/, 64/*size*/)
    if err == nil {
      return time.Duration(v) * time.Second
    } else {
      logger.LogInfo(fmt.Sprintf("SERVER_SHUTDOWN_TIMEOUT parsing error: %v", err), correlationId)
    }
  }
  return 15 * time.Second  //Seconds.
}

func GetPprof(correlationId string) bool {
  if ev, exists := os.LookupEnv("PPROF"); exists {
    v, err := strconv.ParseBool(ev)
    if err == nil {
      return v
    } else {
      logger.LogInfo(fmt.Sprintf("%s - (Default: false).", err), correlationId)
    }
  }
  return false
}

func GetLetsEncryptCert(correlationId string) bool {
  if ev, exists := os.LookupEnv("LE_CERT"); exists {
    v, err := strconv.ParseBool(ev)
    if err == nil {
      return v
    } else {
      logger.LogInfo(fmt.Sprintf("%s - (Default: false).", err), correlationId)
    }
  }
  return false
}

func GetEnvironmentVariableUser() string {
  //Read the process' environment variable.
  if ev, exists := os.LookupEnv("USER"); exists {
    return ev
  }
  return ""  //Default value.
}

func GetPreventProbesOutput(correlationId string) bool {
  if ev, exists := os.LookupEnv("PREVENT_PROBES_OUTPUT"); exists {
    v, err := strconv.ParseBool(ev)
    if err == nil {
      return v
    } else {
      logger.LogInfo(fmt.Sprintf("%s - (Default: false).", err), correlationId)
    }
  }
  return false
}

func GetAlwaysDbAdmin(correlationId string) bool {
  /***
  When set to true, the script is run whether the admin database exists or not. Otherwise, the script is run only when the
  database does not exist.
  ***/
  if ev, exists := os.LookupEnv("ALWAYS_DB_ADMIN"); exists {
    v, err := strconv.ParseBool(ev)
    if err == nil {
      return v
    } else {
      logger.LogInfo(fmt.Sprintf("%s - (Default: false).", err), correlationId)
    }
  }
  return false
}
