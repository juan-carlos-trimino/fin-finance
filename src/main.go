//To fold all block comments:
//  Ctrl+K and Ctrl+/
//To unfold all block comments:
//  Ctrl+K and Ctrl+J
//
//Build constraint: Only include this file in the build if the target OS is Linux and NOT Windows.
//Note: There must be a blank line between the build constraints and the 'package' keyword.
//go:build linux && !windows

// HTTP server.
package main

import (
  admin "finance/webfinances/wfadmin"  //Importing a package and assigning it a local alias.
  bank "finance/databases/banking"  //Importing a package and assigning it a local alias.
  banking "finance/webfinances/wfbanking"  //Importing a package and assigning it a local alias.
  "context"
  "crypto/ecdsa"
  "crypto/elliptic"
  "crypto/rand"
  "crypto/tls"
  "crypto/x509"
  "crypto/x509/pkix"
  "embed"
  "errors"
  "finance/config"
  "finance/renderer"
  "finance/webfinances"
  "fmt"
  "io/fs"
  "math/big"
  "net"
  "net/http"
  "net/http/pprof"
  /***
  In Go, it is an error to import a package but not refer any of its exported identifiers directly. However, on occasion you must import a
  package merely for the side effects of doing so; e.g.; evaluation of the initializer expressions of its package-level variables and
  execution of its init functions. To suppress the "unused import" error you would otherwise encounter, you must use an alias import in
  which the alternative name is _, the blank identifier. As usual, the blank identifier can never be referenced. This is known as a blank
  import.

  The package is typically only imported for the side effect of registering its HTTP handlers. However, if you use the `blank import`,
  the profile package will only register its handlers with the default multiplexer (http.DefaultServeMux).
  ***/
  // _ "net/http/pprof" //Blank import of pprof.
  "github.com/juan-carlos-trimino/go-logger"
  "github.com/juan-carlos-trimino/go-middlewares"
  "github.com/juan-carlos-trimino/go-os"
  "github.com/juan-carlos-trimino/go-s3storage"
  sess "github.com/juan-carlos-trimino/go-sessions"
  "github.com/redis/go-redis/v9"
  "mime"
  "os"
  "os/signal"
  "path/filepath"
  "strconv"
  "strings"
  "sync"
  "syscall"
  "time"
)

const (
  bucketName string = "fin-finances"
  falseCorrelationId string = "-1"
)

var (
  /***
  Embed the folder safely from the project root where main.go lives.
  Because you are using //go:embed, Go isn't reading files off a slow hard drive or SSD. It is reading strings directly from your
  computer's RAM.
  ***/
  //go:embed all:webfinances/templates
  GlobalTemplateFS embed.FS
)

/***
In Go, a handler is an interface (type Handler interface) that has a method named ServeHTTP with two parameters: an http.ResponseWriter
interface and a pointer to an http.Request struct. Hence, any type that has a method called ServeHTTP with this method signature is a
handler: ServeHTTP(http.ResponseWriter, *http.Request)

ServeMux is an HTTP request multiplexer; it accepts an HTTP request and redirects it to the correct handler according to the URL in the
request. ServeMux is a struct with a map of entries that maps a URL to a handler, and it is also a handler because it implements the
ServeHTTP method. The ServeHTTP method finds the URL most closely mathing the requested one and calls the corresponding handler.

Since ServeMux is a struct, DefaultServeMux is an instance of ServeMux.

Go has a function type named HandlerFunc, which will adapt a function f with the appropriate signature into a Handler with a method f.
***/
type handlers struct {
  /***
  The 'type HandlerFunc func(ResponseWriter, *Request)' is a function type that has methods
  ('func (f HandlerFunc) ServeHTTP(w ResponseWriter, r *Request)') and satisfies an interface, http.Handler. The behavior of its ServeHTTP
  method is to call the underlying function. HandlerFunc is thus an adapter that lets a function value satisfy an interface, where the
  function and the interface's sole method have the same signature.
  ***/
  mux map[string]http.HandlerFunc  //Multiplexer.
}

/***
A Handler responds to an HTTP request.
'ServeHTTP' is the only method of the 'type Handler interface'.

The ServeHTTP function takes two parameters -- the ResponseWriter interface and a pointer to a Request struct. Since changes to Request by
the handler need to be visible to the server, it is passed by reference. But why is ResponseWriter passed by value? ResponseWriter is an
interface to a nonexported struct response; we're passing the struct by reference (we're passing in a pointer to response) and not by value.
***/
func (h *handlers) ServeHTTP(res http.ResponseWriter, req *http.Request) {
  ctxKey := middlewares.MwContextKey{}
  correlationId, _ := ctxKey.GetCorrelationId(req.Context())
  if correlationId == "" {
    correlationId = falseCorrelationId
  }
  var prevent_probes bool = !((strings.EqualFold("/liveness", req.URL.Path) ||
                            strings.EqualFold("/readiness", req.URL.Path)) && config.GetEnv[bool]("PREVENT_PROBES_OUTPUT"))
  if prevent_probes {
    logger.LogInfo("Entering ServeHTTP/main.", correlationId)
    logger.LogInfo("Method: " + req.Method + ", Request URI: " + req.RequestURI, correlationId)
  }
  //Implement route forwarding.
  if handler, ok := h.mux[req.URL.Path]; ok {
    handler(res, req)
    return
  }
  http.NotFound(res, req)  //404 - page not found.
}

func init() {
  /***
  On certain server environments (especially Linux docker containers or Windows), Go cannot find the system's database of file
  extensions. When that happens, Go falls back to guessing, sees text inside your .js or .css files, and serves them with a header
  of Content-Type: text/plain.

  The moment a browser sees text/plain combined with nosniff, it completely blocks the JavaScript from running for security
  reasons. To fix the Go MIME registry on startup, force Go to map the extensions correctly once at server startup.
  ***/
  _ = mime.AddExtensionType(".js", "text/javascript; charset=UTF-8")
  _ = mime.AddExtensionType(".css", "text/css; charset=UTF-8")
}

func main() {
  //Initialize the async logger infrastructure immediately.
  logger.InitLogger()
  defer logger.CloseLogger()  //Ensure all logs flush gracefully on shutdown.
  if err := config.InitEnvDefaults(); err != nil {
    panic(err)
  }
  //
  if !config.GetEnv[bool]("RUNNING_K8S") {
    logger.LogInfo("You can run only HTTP (default), only HTTPS (set environment variables to:" +
      " HTTP=false and HTTPS=true), or both (set environment variable to: HTTPS=true).", falseCorrelationId)
    if !config.GetEnv[bool]("HTTP") && !config.GetEnv[bool]("HTTPS") {
      return
    }
  }
  //
  if config.GetEnv[bool]("HTTP") {
    logger.LogInfo("Using HTTP PORT: " + config.GetEnv[string]("HTTP_PORT"), falseCorrelationId)
  }
  logger.LogInfo("Server: " + config.GetEnv[string]("APP_HOST"), falseCorrelationId)
  if !config.GetEnv[bool]("RUNNING_K8S") {
    if config.GetEnv[bool]("HTTPS") {
      logger.LogInfo("Using HTTPS PORT: " + config.GetEnv[string]("HTTPS_PORT"), falseCorrelationId)
    }
  }
  logger.LogInfo(fmt.Sprintf("To enforce a timeout during the Shutdown call, using SERVER_SHUTDOWN_TIMEOUT: %v",
    config.GetEnv[time.Duration]("SERVER_SHUTDOWN_TIMEOUT")), falseCorrelationId)
  logger.LogInfo("Host OS: " + osu.GetOS(), falseCorrelationId)
  homeDir, err := os.UserHomeDir()
  if err != nil {
    panic("home" + err.Error())
  }
  buffer := strings.Builder{}
  //Grow to a larger size to reduce future resizes of the buffer.
  buffer.Grow(1024)
  logger.LogInfo("Host OS home directory: " + homeDir, falseCorrelationId)
  if homeDir[len(homeDir) - 1] != '/' {
    buffer.WriteString(homeDir)
    buffer.WriteByte('/')
  } else {
    buffer.WriteString(homeDir)
  }
  numCpus, maxProcs := osu.CpusAvailable()
  logger.LogInfo("Number of Logical CPU cores: " + strconv.Itoa(numCpus), falseCorrelationId)
  logger.LogInfo("Number of OS threads (GOMAXPROCS): " + strconv.Itoa(maxProcs), falseCorrelationId)
  if userName, err := osu.GetUsername(); err != nil {
    logger.LogError(fmt.Sprintf("%+v", err), falseCorrelationId)
  } else {
    logger.LogInfo("Currently logged-in OS user: " + userName, falseCorrelationId)
  }
  logger.LogInfo("Process' environment variable user: " + config.GetEnv[string]("USER"), falseCorrelationId)
  //
  if ok, err := osu.IsRoot(); err != nil {
    logger.LogError(fmt.Sprintf("%+v", err), falseCorrelationId)
  } else if ok {
    logger.LogInfo("The current user is running as root.", falseCorrelationId)
  } else {
    logger.LogInfo("The current user is not running as root.", falseCorrelationId)
  }
  //InitDbPwdMasterKeys loads TENANT_DB_PWD_KEY_V1 at startup and panics if missing or invalid.
  config.InitDbPwdMasterKeys()
  dbInstance := bank.InitializeBsPool(context.Background(), falseCorrelationId)
  if dbInstance == nil {
    panic("Call to InitializeBsPool failed.")
  }
  defer dbInstance.Close()
  dbInstance.VerifyConnection(context.Background(), falseCorrelationId)
  //Database.
  ok := bank.ExecuteSqlScripts("000_admin_db.sql", config.GetEnv[string]("POSTGRES_PATH_ADMIN_SCRIPT"),
    config.GetEnv[string]("POSTGRES_ADMIN_DB"), config.GetEnv[string]("POSTGRES_ADMIN_USER"),
    config.GetEnv[string]("POSTGRES_ADMIN_PASSWORD"), falseCorrelationId)
  if !ok {
    panic("Call to ExecuteSqlScripts failed.")
  }
  /***
  Compile all templates from all sub-directories into memory.
  Pass the root virtual filesystem into te renderer initialization function.
  ***/
  renderer.InitTemplates(GlobalTemplateFS)
  //Connect to the Redis. Using a non-nil completely empty context.Context.
  sess.GetRedisClient(&redis.Options{
    Addr: config.GetEnv[string]("REDIS_SERVICE"),  //Redis Server address.
    DB: 0,  //Default DB.
    Password: config.GetEnv[string]("REDIS_PASSWORD"),  //No password for local development.
    //Assign a custom name to the connection, making debugging easier when running CLIENT LIST on the Redis server.
    ClientName: "redis-finances",
    DialTimeout: 5 * time.Second,  //Maximum time allowed to establish a new TCP socket connection.
    ReadTimeout: 3 * time.Second,  //Maximum time allowed to wait for a command response.
    WriteTimeout: 3 * time.Second,  //Maximum time allowed to send a command packet.
    //The absolute maximum number of open socket connections allowed in the pool. Default is 10 connections per CPU core as
    //reported by runtime.GOMAXPROCS.
    PoolSize: 100,
    //The minimum number of idle connections to keep open and active in the background, even when traffic drops. This prevents
    //latency spikes caused by reconnecting under sudden bursts of requests.
    MinIdleConns: 30,
    MaxIdleConns: 70,  //The maximum number of idle connections allowed to sit inactive in the pool.
    //Amount of time after which an idle connection will be automatically reaped and closed by the driver.
    ConnMaxIdleTime: 5 * time.Minute,
    //The maximum age of a connection. Once reached, the connection is closed and rotated out, preventing stale socket memory issues.
    ConnMaxLifetime: 30 * time.Minute,
    //The number of times a failed command will automatically attempt to execute again before failing completely. Default is 3.
    //Pass -1 to turn off retries.
    MaxRetries: 3,
    //Minimum randomized pause duration between command retries (defaults to 8 * time.Millisecond).
    MinRetryBackoff: 10 * time.Millisecond,
    //Maximum randomized pause duration between command retries (defaults to 512 * time.Millisecond).
    MaxRetryBackoff: 530 * time.Millisecond,
  })
  if err := sess.VerifyHealthRedis(); err != nil {
    panic(err)
  }
  logger.LogInfo("Connected to the Redis Server.", falseCorrelationId)
  logger.LogInfo("The session timeout is " + sess.GetSessionTimeoutString(), falseCorrelationId)
  /***
  When Shutdown is called, Serve, ListenAndServe, and ListenAndServeTLS immediately return ErrServerClosed.
  Make sure the program doesn't exit and waits instead for Shutdown to return.
  ***/
  var wg sync.WaitGroup = sync.WaitGroup{}
  var httpServer *http.Server
  if config.GetEnv[bool]("HTTP") {
    if config.GetEnv[bool]("RUNNING_K8S") && config.GetEnv[bool]("S3_STORAGE") {
      httpServer = makeServer(config.GetEnv[int]("HTTP_PORT"), makeHandlersS3(makeHandlers()))
    } else {
      httpServer = makeServer(config.GetEnv[int]("HTTP_PORT"), makeHandlers())
    }
  }
  //
  if !config.GetEnv[bool]("RUNNING_K8S") && config.GetEnv[bool]("HTTPS") {
    wg.Add(1)
    /***
    A channel is a communication mechanism that lets one goroutine send values to another goroutine. Each
    channel is a conduit for values of a particular type, called the channel's element type.

    As with maps, a channel is a reference to the data structure created by make. When we copy a channel or
    pass one as an argument to a function, we are copying a reference, so caller and callee refer to the same
    data structure. As with other reference types, the zero value of a channel is nil.
    ***/
    //Buffered channel capacity 1; notifier will not block.
    var signalChan2 chan os.Signal = make(chan os.Signal, 1)
    if config.GetEnv[bool]("HTTP") {
      httpServer.Handler = makeHttpToHttpsRedirectHandler(config.GetEnv[int]("HTTPS_PORT"))
    }
    go func() {
      var httpsServer *http.Server = nil
      httpsServer = makeServer(config.GetEnv[int]("HTTPS_PORT"), makeHandlers())
      go waitForServer(httpsServer, signalChan2, &wg)
      logger.LogInfo("Starting the server at port " + httpsServer.Addr + "...", falseCorrelationId)
      tlsCfg, tlsErr := NewSelfSignedTLSConfig()
      if tlsErr != nil {
        logger.LogError(fmt.Sprintf("Failed to generate self-signed TLS config: %v", tlsErr), falseCorrelationId)
        return
      }
      httpsServer.TLSConfig = tlsCfg
      //Because the paths of the key and cert were set in the TLSConfig field, set the certFile and keyFile arguments to empty strings.
      err := (*httpsServer).ListenAndServeTLS("", "")
      if errors.Is(err, http.ErrServerClosed) {
        logger.LogInfo("Server has been closed at port " + httpsServer.Addr, falseCorrelationId)
      } else if err != nil {
        logger.LogError(fmt.Sprintf("Server error: %+v", err), falseCorrelationId)
        signalChan2 <- syscall.SIGINT //Let the goroutine finish.
      }
    }()
  }
  //
  if config.GetEnv[bool]("HTTP") {
    wg.Add(1)
    signalChan1 := make(chan os.Signal, 1)
    /***
    When Shutdown is called, Serve, ListenAndServe, and ListenAndServeTLS immediately return ErrServerClosed.
    Make sure the program doesn't exit and waits instead for Shutdown to return.
    ***/
    go waitForServer(httpServer, signalChan1, &wg)
    /*** env
    //Print all env variables.
    fmt.Println("*********** env ***************")
    envs := os.Environ()
    for _, e := range envs {
      fmt.Println(e)
    }
    fmt.Println("*********** env ***************")
    env ***/
    logger.LogInfo("Starting the server at port " + httpServer.Addr + "...", falseCorrelationId)
    /***
    ListenAndServe runs forever, or until the server fails (or fails to start) with an error, always non-nil,
    which it returns.

    The web server invokes each handler in a new goroutine, so handlers must take precautions such as locking
    when accessing variables that other goroutines, including other requests to the same handler, may be accessing.
    ***/
    err := (*httpServer).ListenAndServe()
    if errors.Is(err, http.ErrServerClosed) {
      logger.LogInfo("Server has been closed at port " + httpServer.Addr, falseCorrelationId)
    } else if err != nil {
      logger.LogError(fmt.Sprintf("Server error: %+v", err), falseCorrelationId)
      signalChan1 <- syscall.SIGINT //Let the goroutine finish.
    }
  }
  /***
  In Go, when the main thread of execution terminates, the entire process also terminates, even if
  other threads are still running.
  ***/
  wg.Wait() //Block until shutdown is done.
}

func faviconHandler(res http.ResponseWriter, req *http.Request) {
  /***
  If you want to give the browser a valid icon without uploading a physical file, you can write a tiny inline SVG image
  directly to the response writer.
  ***/
  res.Header().Set("Content-Type", "image/svg+xml")
  /***
  The xmlns string must always be exactly http://www.w3.org/2000/svg, no matter what symbol, emoji, shape, or text you decide
  to place inside the <svg> tags.
  ***/
  svg := `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">
    <!-- Rounded rectangle backdrop -->
    <rect width="100%" height="100%" rx="20" fill="#bbf7d0"/>
    <text x="50%" y="53%" font-size="105" font-family="Georgia, 'Times New Roman', serif" font-weight="900" text-anchor="middle"
    dominant-baseline="middle" fill="#15803d">$</text>
    </svg>`
  res.Write([]byte(svg))
}

func makeHandlers() *handlers {
  var wfbankPages = banking.WfBankingPages{}
  var wfbankMngAcctsPages = banking.WfBankingMngAcctsPages{}
  var wfpages = webfinances.WfPages{}
  var wfadcp = webfinances.WfAdCpPages{}
  var wfadepp = webfinances.WfAdEppPages{}
  var wfadfv = webfinances.WfAdFvPages{}
  var wfadpv = webfinances.WfAdPvPages{}
  var wfoainterest = webfinances.WfOaInterestRatePages{}
  var wfoapv = webfinances.WfOaPvPages{}
  var wfoafv = webfinances.WfOaFvPages{}
  var wfoacp = webfinances.WfOaCpPages{}
  var wfoaepp = webfinances.WfOaEppPages{}
  var wfoaga = webfinances.WfOaGaPages{}
  var wfoaperpetuity = webfinances.WfOaPerpetuityPages{}
  var wfmortgage = webfinances.WfMortgagePages{}
  var wfbonds = webfinances.WfBondsPages{}
  var wfsia = webfinances.WfSiAccuratePages{}
  var wfsio = webfinances.WfSiOrdinaryPages{}
  var wfsib = webfinances.WfSiBankersPages{}
  var wfmisc = webfinances.WfMiscellaneousPages{}
  var wfadmin = admin.WfAdminPages{}
  var wfadminusers = admin.WfAdminUsersPages{}
  var wfadminsettings = admin.WfAdminSettingsPages{}
  /***
  The Go web server will route requests to different functions depending on the requested URL.
  ***/
  h := &handlers{}
  /***
  With a map, we can give the built-in function make only an initial size and not a capacity, as with slices: hence, a single argument.
  Just like with slices, if we know up front the number of elements a map will contain, we should create it by providing an initial size.
  Doing this avoids potential map growth, which is quite heavy computation-wise because it requires reallocating enough space and
  rebalancing all the elements. Also, specifying a size n doesn't mean making a map with a maximum number of n elements. We can still add
  more than n elements if needed. (Instead, it means asking the Go runtime to allocate a map with room for at least n elements, which is
  helpful if we already know the size up front.)

  Maps and memory usage
  ---------------------
  A map is composed of eight-element buckets. Under the hood, a Go map is a pointer to a runtime.hmap struct. The number of buckets in a
  map cannot shrink. Therefore, removing elements from a map doesn't impact the number of existing buckets; it just zeroes the slots in the
  buckets. A map can only grow and have more buckets; it never shrinks.

  If we don't want to manually restart our service to clean the amount of memory consumed by the map, a solution would be to change the map
  type to store an array pointer; e.g., change map[int][128]byte to map[int]*[128]byte. It doesn't solve the fact that we will have a
  significant number of buckets; however, each bucket entry will reserve the size of a pointer for the value instead of 128 bytes (8 bytes
  on 64-bit systems and 4 bytes on 32-bit systems). Of course, with this solution the array of [128]byte will be stored on the heap; this
  can lead to fragmentation of the heap as well as putting pressure on the GC.
  ***/
  h.mux = make(map[string]http.HandlerFunc, 128)
  h.mux["/readiness"] = func (res http.ResponseWriter, req *http.Request) {
    res.WriteHeader(http.StatusOK)
    ck := middlewares.MwContextKey{}
    correlationId, _ := ck.GetCorrelationId(req.Context())
    if !config.GetEnv[bool]("PREVENT_PROBES_OUTPUT") {
      startTime := time.Now()
      logger.LogInfo(fmt.Sprintf("Readiness probe. Request took %vms", time.Since(startTime).Microseconds()), correlationId)
    }
  }
  h.mux["/liveness"] = func (res http.ResponseWriter, req *http.Request) {
    ck := middlewares.MwContextKey{}
    correlationId, _ := ck.GetCorrelationId(req.Context())
    prevent_probes := !config.GetEnv[bool]("PREVENT_PROBES_OUTPUT")
    if prevent_probes {
      startTime := time.Now()
      logger.LogInfo("Created correlationId at " + startTime.UTC().Format(time.RFC3339Nano), correlationId)
    }
    res.WriteHeader(http.StatusOK)
    if prevent_probes {
      startTime := time.Now()
      logger.LogInfo(fmt.Sprintf("Liveness probe. Request took %vms", time.Since(startTime).Microseconds()), correlationId)
    }
  }
  /***
  Serve static files; i.e., the server will serve them as they are, without processing it first.
  Scan the entire public folder, find every single file inside it, and add its URL path to h.mux automatically.
  ***/
  rootDir := "./webfinances/public"  //The starting directory.
  /***
  filepath.WalkDir works by recursively stepping through a root directory tree, reading the contents of every directory it encounters,
  and executing a custom callback function for every single file or folder found.

  It executes sequentially (on a single goroutine) and uses an efficient depth-first traversal strategy to explore directories to their
  deepest level before moving to the next sibling folder.

  * path string: The complete relative or absolute path to the file from the starting root (e.g., "./src/utils/math.go").
  * d fs.DirEntry: A lightweight descriptor containing the file's basic identity. This is why WalkDir is fast; it only contains the
  name (d.Name()), type (d.Type()), and whether it is a folder (d.IsDir()). It does not fetch heavy metadata like file size or modified
  dates unless you explicitly ask it to by running d.Info().
  * err error: It informs the function if Go encountered an OS error (like a permission denied error) trying to read that specific file
  before your code could look at it.
  ***/
  err := filepath.WalkDir(rootDir, func(path string, d fs.DirEntry, err error) error {
    if err != nil {
      return err  //Prevent panic if there is a permission error accessing a file.
    }
    //Check if the current path is a directory; skip directories, only files.
    if !d.IsDir() {
      /***
      Convert the local disk path (e.g., "webfinances/public/css/home.css") into a clean URL path
      (e.g., "/public/css/home.css").
      ***/
      urlPath := "/" + filepath.ToSlash(path)
      /***
      Remove the "./webfinances" prefix if the project folder structure requires it so that the key becomes
      exactly "/public/css/home.css".
      ***/
      urlPath = strings.TrimPrefix(urlPath, "/webfinances")
      //Map it directly to the universal file server handler.
      h.mux[urlPath] = wfpages.ServeStaticFiles
    }
    return nil
  })
  //
  if err != nil {
    errMsg := fmt.Sprintf("Error auto-loading public static files: %v", err)
    logger.LogError(errMsg, falseCorrelationId)
    panic(errMsg)
  }
  h.mux["/favicon.ico"] = faviconHandler
  h.mux["/"] = wfpages.IndexPage
  h.mux["/login"] = wfpages.LoginPage
  h.mux["/verify_login"] = wfpages.VerifyLogin
  h.mux["/logout"] = wfpages.LogoutPage
  h.mux["/welcome"] = wfpages.WelcomePage
  h.mux["/contact"] = wfpages.ContactPage
  h.mux["/about"] = wfpages.AboutPage
  h.mux["/admin/welcome"] = middlewares.AdminVerification(wfadmin.WelcomePage)
  h.mux["/admin/users"] = middlewares.AdminVerification(wfadminusers.AdminUsersPages)
  h.mux["/admin/settings"] = middlewares.AdminVerification(wfadmin.AdminSettingsPage)
  h.mux["/admin/settings/security"] = middlewares.AdminVerification(wfadminsettings.AdminSettingsPages)
  h.mux["/banking"] = wfbankPages.BankingPage
  h.mux["/banking/manageaccounts"] = wfbankMngAcctsPages.ManageAccountsPages
  h.mux["/finances"] = wfpages.ServeFinancePages
  h.mux["/fin/ordinaryannuity"] = wfpages.ServeFinancePages
  h.mux["/fin/ordinaryannuity/interestrate"] = wfoainterest.OaInterestRatePages
  h.mux["/fin/ordinaryannuity/fv"] = wfoafv.OaFvPages
  h.mux["/fin/ordinaryannuity/pv"] = wfoapv.OaPvPages
  h.mux["/fin/ordinaryannuity/cp"] = wfoacp.OaCpPages
  h.mux["/fin/ordinaryannuity/epp"] = wfoaepp.OaEppPages
  h.mux["/fin/ordinaryannuity/ga"] = wfoaga.OaGaPages
  h.mux["/fin/ordinaryannuity/perpetuity"] = wfoaperpetuity.OaPerpetuityPages
  h.mux["/fin/annuitydue"] = wfpages.ServeFinancePages
  h.mux["/fin/annuitydue/cp"] = wfadcp.AdCpPages
  h.mux["/fin/annuitydue/epp"] = wfadepp.AdEppPages
  h.mux["/fin/annuitydue/fv"] = wfadfv.AdFvPages
  h.mux["/fin/annuitydue/pv"] = wfadpv.AdPvPages
  h.mux["/fin/bonds"] = wfbonds.BondsPages
  h.mux["/fin/mortgage"] = wfmortgage.MortgagePages
  h.mux["/fin/simpleinterest"] = wfpages.ServeFinancePages
  h.mux["/fin/simpleinterest/accurate"] = wfsia.SimpleInterestAccuratePages
  h.mux["/fin/simpleinterest/bankers"] = wfsib.SimpleInterestBankersPages
  h.mux["/fin/simpleinterest/ordinary"] = wfsio.SimpleInterestOrdinaryPages
  h.mux["/fin/miscellaneous"] = wfmisc.MiscellaneousPages
  if config.GetEnv[bool]("PPROF") {
    h.mux["/debug/pprof/"] = pprof.Index
    h.mux["/debug/pprof/heap"] = pprof.Handler("heap").ServeHTTP
    h.mux["/debug/pprof/block"] = pprof.Handler("block").ServeHTTP
    h.mux["/debug/pprof/goroutine"] = pprof.Handler("goroutine").ServeHTTP
    h.mux["/debug/pprof/cmdline"] = pprof.Cmdline
    h.mux["/debug/pprof/profile"] = pprof.Profile
    h.mux["/debug/pprof/symbol"] = pprof.Symbol
    h.mux["/debug/pprof/trace"] = pprof.Trace
  }
  commonMiddlewares := []middlewares.Middleware{
    middlewares.CorrelationId,
    middlewares.ValidateSessions,
    middlewares.SecurityHeaders,
  }
  //
  for idx, f := range h.mux{
    h.mux[idx] = middlewares.ChainMiddlewares(f, commonMiddlewares)
  }
  return h
}

func makeHandlersS3(h *handlers) *handlers {
  config, s3Client := s3_storage.NewCreateOracleClient()
  s3s := s3_storage.S3_Storage{
    Config: config,
    S3Client: s3Client,
    BucketName: bucketName,
  }
  muxs := len(h.mux)
  h.mux["/storage/s3/ListBuckets"] = middlewares.ValidateSessions(s3s.ListBuckets)
  h.mux["/storage/s3/CreateBucket"] = middlewares.ValidateSessions(s3s.CreateBucket)
  h.mux["/storage/s3/DeleteBucket"] = middlewares.ValidateSessions(s3s.DeleteBucket)
  h.mux["/storage/s3/ListItemsInBucket"] = middlewares.ValidateSessions(s3s.ListItemsInBucket)
  h.mux["/storage/s3/DeleteItemFromBucket"] = middlewares.ValidateSessions(s3s.DeleteItemFromBucket)
  h.mux["/storage/s3/DownloadItemFromBucket"] = middlewares.ValidateSessions(s3s.DownloadItemFromBucket)
  h.mux["/storage/s3/UploadItemToBucket"] = middlewares.ValidateSessions(s3s.UploadItemToBucket)
  commonMiddlewares := []middlewares.Middleware{
    middlewares.SecurityHeaders,
    middlewares.CorrelationId,
    //middlewares.ValidateSessions,
  }
  var id int = 0
  for idx, f := range h.mux{
    if id < muxs {
      id++
      continue
    }
    h.mux[idx] = middlewares.ChainMiddlewares(f, commonMiddlewares)
  }
  return h
}

func makeHttpToHttpsRedirectHandler(port int) *handlers {
  /***
  The Go web server will route requests to different functions depending on the requested URL.
  ***/
  h := &handlers{}
  h.mux = make(map[string]http.HandlerFunc, 1)
  h.mux["/"] = func(res http.ResponseWriter, req *http.Request) {
    host, _, _ := net.SplitHostPort(req.Host)
    u := req.URL
    u.Host = net.JoinHostPort(host, strconv.Itoa(port))
    u.Scheme = "https"
    logger.LogInfo("Redirecting to " + u.String(), falseCorrelationId)
    http.Redirect(res, req, u.String(), http.StatusMovedPermanently)
  }
  return h
}

func waitForServer(server *http.Server, signalChan chan os.Signal, wg *sync.WaitGroup) {
  logger.LogInfo("Waiting for notification to shut down the server at " + server.Addr + "...", falseCorrelationId)
  /***
  signal.Notify disables the default behavior for a given set of asynchronous signals and instead
  delivers them over one or more registered channels.
  https://pkg.go.dev/os/signal#hdr-Default_behavior_of_signals_in_Go_programs
  ***/
  signal.Notify(
    signalChan,
    syscall.SIGINT, //Ctrl-C
    syscall.SIGTERM, //Kubernetes sends a SIGTERM.
  )
  <- signalChan  //Waiting for the signal; signal is discarded.
  ctx, cancel := context.WithTimeout(context.Background(), config.GetEnv[time.Duration]("SERVER_SHUTDOWN_TIMEOUT"))
  defer func() {
    //Extra handling goes here...
    close(signalChan)
    //Calling cancel() releases the resources associated with the context.
    cancel()
    //wg.Done() decrements the sync.WaitGroup counter by one.
    wg.Done() //Shutdown is done; let the main goroutine terminate.
  }()
  //https://pkg.go.dev/net/http#Server.Shutdown
  if err := server.Shutdown(ctx); err != nil {
    //https://pkg.go.dev/fmt
    logger.LogError(fmt.Sprintf("Server shutdown failed: %+v", err), falseCorrelationId)
  }
}

func makeServer(port int, h *handlers) *http.Server {
  server := &http.Server{  //https://pkg.go.dev/net/http#ServeMux
    /***
    By not specifying an IP address before the colon, the server will listen on every IP address
    associated with the computer, and it will listen on port PORT.
    ***/
    Addr: config.GetEnv[string]("APP_HOST") + ":" + strconv.Itoa(port),
    /***
    Set timeouts so that a slow or malicious client doesn't hold resources forever.

      Connection accepted
      │
      │  Wait for the client to send the request
      │  │
      │  │        If enabled (The TLS handshake doesn't have to be repeated with an already established connection.)
      │  │        │
      │  │        │           Read the headers
      │  │        │           │
      │  │        │           │        Read the body
      │  │        │           │        │
      │  │        │           │        │          Write the response
      │  │        │           │        │          │
      │  │        │           │        │          │
      ╔══════╦═══════════╦═════════╦═════════╦══════════╦════════╗
      ║ Wait ║   TLS     ║ Request ║ Request ║ Response ║  Idle  ║
      ║      ║ handshake ║ headers ║  body   ║          ║        ║
      ╚══════╩═══════════╩═════════╩═════════╩══════════╩════════╝
                                   <-------------------->
                                         HTTP handler
                                                        <-------->
                                                        IdleTimeout
                                                     (Keep-alive only)
                         <--------->
                 http.Server.ReadHeaderTimeout
      <-------------------------------------->
              http.Server.ReadTimeout
                                   <-------------------->
                                    http.TimeoutHandler

      The five steps of an HTTP response and the related timeouts.
    ***/
    //It specifies the maximum amount of time to read the request headers.
    ReadHeaderTimeout: 5 * time.Second,
    /***
    It specifies the maximum amount of time to read the entire request.
    ReadTimeout = ReadHeaderTimeout + TimeoutHandler + Extra time
    **/
    ReadTimeout: 9 * time.Second,
    /***
    If a handler fails to respond on time, the server will reply with "503 Service Unavailable" and
    the specified message; the context passed to the handler will be canceled.
    Note: The http.Server.WriteTimeout is not necessary since http.TimeoutHandler is being used.
    ***/
    Handler: http.TimeoutHandler(h, 5 * time.Minute, "Request timeout."),
    /***
    It configures the maximum amount of time for the next request when keep-alives are enabled.
    Note that if http.Server.IdleTimeout isn't set, the value of http.Server.ReadTimeout is used
    for the idle timeout. If neither is set, there won't be any timeouts, and connections will
    remain open until they are closed by clients.
    ***/
    IdleTimeout: 180 * time.Second,
    MaxHeaderBytes: 1 << 20,  //1 MB.
    /***
    Setting TLSNextProto to an empty map will disable HTTP/2 for this server. If you want to enable
    HTTP/2, set it to nil or remove the field. Since Go 1.6, it is enabled by default.
    ***/
    TLSNextProto: make(map[string]func(*http.Server, *tls.Conn, http.Handler), 0),
  }
  return server
}

/***
NewSelfSignedTLSConfig generates an in-memory self-signed TLS certificate valid for localhost and 127.0.0.1 for local terminal
testing.

What remote error: tls: unknown certificate Means
* remote error comes from the client (your browser or curl), not a bug in your Go server.
* When your browser connects to https://localhost:8443, it receives your in-memory self-signed certificate, sees that it isn't
  signed by a public/trusted Certificate Authority, and sends a TLS alert (unknown certificate) back to Go before showing you
  the security warning screen.

How to Proceed During Local Testing
1. In your browser:
   * Click 'Advanced --> Proceed to localhost (unsafe)' (or type 'thisisunsafe' anywhere on the Chrome/Edge warning page).
   * Once accepted, your browser caches the exception for that session and your app loads over HTTPS with 'r.TLS != nil' active.

2. In curl:
   * Pass -k (--insecure) to skip CA verification:
      curl -k https://localhost:8443

***/
func NewSelfSignedTLSConfig() (*tls.Config, error) {
  priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
  if err != nil {
    return nil, fmt.Errorf("Generate key: %w", err)
  }
  serialLimit := new(big.Int).Lsh(big.NewInt(1), 128)
  serialNumber, err := rand.Int(rand.Reader, serialLimit)
  if err != nil {
    return nil, fmt.Errorf("Generate serial: %w", err)
  }
  tmpl := x509.Certificate{
    SerialNumber: serialNumber,
    Subject: pkix.Name{CommonName: "localhost"},
    NotBefore: time.Now().Add(-1 * time.Hour),
    NotAfter: time.Now().Add(365 * 24 * time.Hour),
    KeyUsage: x509.KeyUsageDigitalSignature,
    ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
    BasicConstraintsValid: true,
    DNSNames: []string{"localhost"},
    IPAddresses: []net.IP{net.ParseIP("127.0.0.1"), net.ParseIP("::1")},
  }
  derBytes, err := x509.CreateCertificate(rand.Reader, &tmpl, &tmpl, &priv.PublicKey, priv)
  if err != nil {
    return nil, fmt.Errorf("Create certificate: %w", err)
  }
  cert := tls.Certificate{
    Certificate: [][]byte{derBytes},
    PrivateKey: priv,
  }
  return &tls.Config{
      Certificates: []tls.Certificate{cert},
      MinVersion: tls.VersionTLS13,
    }, nil
}
