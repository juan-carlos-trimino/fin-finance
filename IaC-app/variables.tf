###################################################################################################
#                             CONFIDENTIAL/SENSITIVE INFORMATION                                  #
###################################################################################################
# Create a file with an extension of .auto.tfvars; e.g., tf_secrets.auto.tfvars. Next, add a line #
# to this file for every variable below; e.g.,                                                    #
# variable_name = "xxx...xxx"                                                                     #
#                                                                                                 #
# IMPORTANT: Because this file contains confidential/sensitive information, do not push the file  #
#            to a version control system. This file is meant to be on your local system only.     #
###################################################################################################
variable app_name {
  type = string
  description = "The name of the application."
  default = "finances"
}

variable app_version {
  type = string
  description = "The application version."
  default = "1.0.0"
}

variable build_image {
  type = bool
  default = true
}

/***
Configure the Go server's host/bind address to 0.0.0.0 (or an empty string "" so Go listens on :8080 across all
network interfaces).
**/
variable app_host {
  type = string
  description = "The application server for K8s."
  default = ""
}

variable cluster_domain_suffix {
  type = string
  description = "FQDN: service-name.namespace.svc.cluster.local"
  default = ".svc.cluster.local"
}

/***
Traefik terminates TLS at the edge: External clients connect to Traefik over HTTPS (443), Traefik decrypts the traffic using its
own TLS certificate, and Traefik forwards plain HTTP traffic inside the cluster to the Service/Pod on port 8080.

Port 8443 stays strictly for local terminal testing: You only use 8443 when running your binary locally with RUNNING_K8S = false
(NewSelfSignedTLSConfig()).
***/
variable app_host_port {
  description = "The application server port for K8s."
  type = number
  default = 8080
  validation {
    condition = var.app_host_port > 0 && var.app_host_port < 65536
    error_message = "app_host_port must be a valid TCP port between 1 and 65535."
  }
}

variable pprof {
  type = bool
  description = "Enable/disable profiling (pprof)."
  default = false
}

/***
PreventProbesOutput suppresses console/stdout log entries for Kubernetes health check requests (such as /liveness and /readiness)
so they don't flood your application logs.

How It Works in Your App
1. The problem it solves: In Kubernetes, kubelet sends HTTP GET requests to /liveness and /readiness every few seconds on every pod.
   With many replicas, that generates dozens of repetitive 200 OK log lines every minute -- burying real user traffic and error logs.
2. When PreventProbesOutput is true: Your HTTP logging middleware checks if the incoming request path is a health probe (like
   /liveness or /readiness) and skips writing the normal INFO request/response log to stdout (while still returning HTTP 200 OK to
   Kubernetes so the pod stays healthy).
3. When PreventProbesOutput is false: Every probe hit is logged just like a regular user request, which is useful when debugging
   probe routing or startup issues locally.
***/
variable prevent_probes_output {
  type = bool
  description = "It suppresses console/stdout log entries for Kubernetes health check requests."
  default = true
}

variable reverse_proxy {
  description = "true to use a reverse proxy (e.g., Traefik); otherwise, false."
  type = bool
  default = false
}

#######
# OCI #
#######
/***
To view the Object Storage namespace string, do the following:
 Open the Profile menu and click Tenancy: <tenancy_name>. The namespace string is listed under Object Storage Settings.
***/
variable obj_storage_ns {
  type = string
  sensitive = true
}

/***
From the top navigation bar, find your region.
From the table in "Regions and Availability Domains," find your region's <region-identifier>.
Example: us-ashburn-1
https://docs.oracle.com/en-us/iaas/Content/General/Concepts/regions.htm
***/
variable region {
  description = "An OCI region."
  type = string
  sensitive = true
}

# Profile menu -> User settings -> My groups -> Customer secret keys
variable aws_access_key_id {
  type = string
  sensitive = true
}

variable aws_secret_access_key {
  type = string
  sensitive = true
}

##############
# Image repo #
##############
variable cr_username {
  description = "Username for dockerhub."
  type = string
  sensitive = true
}

variable cr_password {
  description = "Password for dockerhub."
  type = string
  sensitive = true
}

###########
# Traefik #
###########
/***
Traefik's primary job is to protect and manage the network edge -- not to replace your application's user login screen.

In a modern web architecture, security is divided into two distinct layers so users aren't forced to log in twice:
1. Edge / Infrastructure Protection (Traefik's Role)
   Traefik sits at the front door of your cluster and protects your backend pods (fin-finances) from raw network abuse before
   traffic ever reaches your Go code:
   * TLS Termination & HTTPS Enforcement: Encrypts all traffic in transit (le-secret-cert) and redirects HTTP to HTTPS.
   * Rate Limiting & DDoS Mitigation: Drops abusive traffic spikes (fin-mw-rate-limit) before they overwhelm your Go pods or
     PostgreSQL/Redis.
   * Security Headers & Request Filtering: Injects HSTS, CSP, X-Frame-Options, and X-Content-Type-Options
     (fin-mw-security-headers), blocks oversized payloads, and restricts access to internal admin endpoints
     (/dashboard and /ping).
   * Routing & Load Balancing: Distributes requests across your three fin-finances replicas without exposing internal cluster IPs.
2. Application Authentication & Authorization (Your Go App's Role)
   Once clean HTTPS traffic reaches fin-finances, your application handles user identity:
   * User Login & Session Management: Validates individual usernames/passwords at /login, issues session cookies backed by Redis,
     enforces CSRF tokens, and controls what data each logged-in user is allowed to see.

When a Gateway Does Handle Login
Gateways only handle user authentication when you deliberately offload login from the backend -- for example, using ForwardAuth
(with an identity provider like OAuth2 Proxy, Keycloak, or Authentik for Single Sign-On across multiple microservices) or BasicAuth
for internal tools that have no login system of their own (like Traefik's /dashboard). Because your Go app already has a full
/login + Redis session + CSRF security layer, Traefik protects the perimeter while your app handles user login.
***/
# Helm chart deployment can sometimes take longer than the default 5 minutes.
variable "helm_traefik_timeout_seconds" {
  type = number
  default = 600  # 10 minutes
}

# To change the username, see traefik_gateway_username.
variable traefik_dashboard_username {
  default = "<required>"
  sensitive = true
  type = string
}

# To change the password, see traefik_gateway_username.
variable traefik_dashboard_password {
  default = "<required>"
  sensitive = true
  type = string
}

/***
To change the username, generate the new credential string. After the change, run "./iac.sh deploy ..." so Terraform updates the
K8s Secret -- Traefik picks up the updated Secret dynamically without restarting the pod or regenerating certificates.
***/
variable traefik_gateway_username {
  default = "<required>"
  sensitive = true
  type = string
}

# To change the password, see traefik_gateway_username.
variable traefik_gateway_password {
  default = "<required>"
  sensitive = true
  type = string
}

variable cert_manager_version {
  description = "cert-manager Helm chart and CRD version (without leading 'v')."
  type = string
}

variable traefik_crd_version {
  description = "Traefik Helm chart and CRD version (without leading 'v')."
  type = string
}

variable prod_cert {
  description = "When true, use Let's Encrypt production ACME server; when false, use staging."
  type = bool
  default = false
}

/***
OCI Always Free Tier Allowance: OCI's Always Free tier includes 1 Reserved Public IP at no cost (additional Reserved Public IPs
incur a small hourly fee), so using a single Reserved IP for Traefik stays completely free.
***/
variable traefik_reserved_ip {
  description = "OCI Reserved Public IP address for Traefik LoadBalancer."
  type = string
  default = ""
}

/***
Behavior once deployed:
  * https://trimino.xyz goes directly to your Go app's /login page (rate-limited + security headers, no BasicAuth double prompt).
  * https://trimino.xyz stays protected behind fin-mw-dashboard-basic-auth.
  * Setting gateway_basic_auth = true re-creates fin-mw-gateway-basic-auth and locks down / whenever needed.
Traefik does not need to be recreated or restarted when you toggle --gateway-auth: Zero pod or LoadBalancer disruption, Dynamic
hot-reload via Kubernetes CRDs, Instant effect.
***/
variable gateway_basic_auth {
  description = "When true, require BasicAuth in front of the main application route."
  type = bool
  default = false
}

/***
Digital Ocean
From the left menu:
  (1) Select Account -> API
  (2) From the Tokens tab, select the Generate New Token button.
      Scopes: read/write.
  (3) The token has an expiration date; ensure the token is valid.
***/
variable traefik_dns_api_token {
  default = "<required>"
  sensitive = true
  type = string
}

variable traefik_le_email {
  default = "<required>"
  sensitive = true
  type = string
}

###########
# busybox #
###########
variable busybox {
  # A multi-architecture manifest tag. When K8s pulls it, the container runtime automatically downloads the exact binary that
  # matches the underlying node's CPU.
  default = "docker.io/library/busybox:musl"
  type = string
}

##############
# PostgreSQL #
##############
# Use Debian (e.g., postgres:18.7-trixie) for production Kubernetes deployments.
variable postgres_image_tag {  # https://www.postgresql.org/docs/release/
  description = "PostgreSQL Docker images (https://hub.docker.com/_/postgres)."
  type = string
  default = "docker.io/library/postgres:18.7-trixie"
}

variable postgres_db_label {
  type = string
  default = "postgres"
}

variable postgres_port {
  description = "POSTGRES_PASSWORD behaves the same as the port connection parameter."
  type = number
  default = 5432
  validation {
    condition = var.postgres_port > 0 && var.postgres_port < 65536
    error_message = "postgres_port must be a valid TCP port between 1 and 65535."
  }
}

# https://hub.docker.com/_/postgres#postgres_db
variable postgres_db {
  description = "POSTGRES_DB: The default database."
  default = "<required>"
  sensitive = true
  type = string
}

# https://hub.docker.com/_/postgres#postgres_user
variable postgres_user {
  description = "POSTGRES_USER: It defines the default superuser."
  default = "<required>"
  sensitive = true
  type = string
}

variable postgres_replication_slot {
  # Slot names in Postgres must contain only lowercase letters, numbers, and underscores -- no hyphens.
  default = "postgres_replica_slot_0"
  type = string
}

# https://hub.docker.com/_/postgres#postgres_password
variable postgres_password {
  description = "POSTGRES_PASSWORD: It sets the superuser password for PostgreSQL."
  default = "<required>"
  sensitive = true
  type = string
}

variable postgres_sslmode {
  description = "For connection string."
  default = "<required>"
  sensitive = true
  type = string
}

# Whenever you want to force an immediate backup during a deployment, you just pass -var="postgres_run_immediate_backup=true"
# without editing any HCL files; i.e., run
# terraform plan -target='module.fin-PostgresBackup' -var="postgres_run_immediate_backup=true"
variable postgres_run_immediate_backup {
  default = false
  type = bool
}

variable postgres_connect_timeout {
  description = "It prevents hanging indefinitely if the database host is unreachable."
  default = 4
  type = number
}

variable postgres_backup_retention_days {
  description = "Number of days to retain PostgreSQL backup directories before pruning."
  type = number
  default = 7
}

variable postgres_replication_password {
  description = "REPLICATION_PASSWORD: Secret for PostgreSQL Authentication."
  default = "<required>"
  sensitive = true
  type = string
}

# https://hub.docker.com/_/postgres#pgdata
variable postgres_data {
  description = "PGDATA: It defines another location for the database files."
  default = "/postgresdata"
  type = string
}

variable general_script_path {
  default = "./utilities/general/scripts"
  type = string
}

variable postgres_config_path {
  default = "./utilities/postgres/configs"
  type = string
}

variable postgres_script_path {
  default = "./utilities/postgres/scripts"
  type = string
}

variable postgres_path_admin_scripts {
  description = "Path to the script to create the admin database."
  default = "<required>"
  sensitive = true
  type = string
}

variable postgres_path_tenant_scripts {
  description = "Path to the script to create the tenant databases."
  default = "<required>"
  sensitive = true
  type = string
}

variable postgres_admin_user {
  description = "The user of the admistrator db."
  default = "<required>"
  sensitive = true
  type = string
}

variable postgres_admin_password {
  description = "The password for the admistrator db."
  default = "<required>"
  sensitive = true
  type = string
}

variable postgres_admin_db {
  description = "The name of the admin db."
  default = "<required>"
  sensitive = true
  type = string
}

variable tenant_db_pwd_key_v1 {
  description = "Base64-encoded 32-byte AES-256 master key for tenant DB role passwords (version 1)."
  type = string
  sensitive = true
}

#########
# Redis #
#########
variable redis_image_tag {
  default = "docker.io/library/redis:7-alpine"
  type = string
}

variable redis_db_label {
  default = "redis"
  type = string
}

variable redis_password {
  default = "<required>"
  sensitive = true
  type = string
}

######################################
# Amazon S3 (Simple Storage Service) #
######################################
variable s3_storage {
  description = "Enable/disable usage of S3."
  default = false
  type = bool
}
