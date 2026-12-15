locals {
  namespace = kubernetes_namespace_v1.ns.metadata[0].name
  cr_login_server = "docker.io"
  ###########
  # Traefik #
  ###########
  traefik_secret_cert_name = "le-secret-cert"
  issuer_name = "le-acme-issuer"
  tls_store = "default"
  tls_options = "tlsoptions"
  # If var.k8s_crds=true, we are running Phase 1 (creating the CRDs).
  create_traefik_resources = var.reverse_proxy && !var.k8s_crds
  ##################
  # Ingress Routes #
  ##################
  ingress_route = "fin-ingress-route"
  # ingress_route_tcp_rabbitmq = "mem-ingress-route-tcp-rabbitmq"
  ###############
  # Middlewares #
  ###############
  middleware_compress = "fin-mw-compress"
  middleware_rate_limit = "fin-mw-rate-limit"
  middleware_error_page = "fin-mw-error-page"
  middleware_gateway_basic_auth = "fin-mw-gateway-basic-auth"
  middleware_dashboard_basic_auth = "fin-mw-dashboard-basic-auth"
  middleware_security_headers = "fin-mw-security-headers"
  middleware_redirect_https = "fin-mw-redirect-https"
  ############
  # Services #
  ############
  finances_deployment = "fin-finances"
  postgres_master_statefulset = "fin-postgres-master"
  postgres_replica_statefulset = "fin-postgres-replica"
  redis_deployment = "fin-redis"
  redis_statefulset = "fin-redis-statefulset"
  svc_error_page = "fin-error-page"
  svc_finances = "fin-finances"
  svc_gateway = "fin-gateway"
  svc_postgres_master = "fin-postgres-master-headless"
  svc_postgres_replica = "fin-postgres-replica-headless"
  svc_redis = "fin-redis"
  svc_redis_statefulset = "fin-redis-headless"
  svc_traefik = "fin-traefik"
  job_postgres_sql = "fin-postgres-sql-job"
  job_postgres_pvc = "fin-postgres-consume-pvc-job"
  cronjob_postgres_backup = "fin-postgres-cronjob-backup"
}

###################################################################################################
# traefik                                                                                         #
###################################################################################################
module "traefik" {
  count = var.reverse_proxy ? 1 : 0
  source = "./modules/traefik/traefik"
  app_name = var.app_name
  namespace = local.namespace
  chart_version = "v36.1.0"  # Released: 2025-06-11.
  api_auth_token = var.traefik_dns_api_token
  timeout = var.helm_traefik_timeout_seconds
  service_name = local.svc_traefik
}

module "middleware-gateway-basic-auth" {
  count = local.create_traefik_resources ? 1 : 0
  source = "./modules/traefik/middlewares/middleware-gateway-basic-auth"
  app_name = var.app_name
  namespace = local.namespace
  traefik_gateway_username = var.traefik_gateway_username
  traefik_gateway_password = var.traefik_gateway_password
  service_name = local.middleware_gateway_basic_auth
}

module "middleware-dashboard-basic-auth" {
  count = local.create_traefik_resources ? 1 : 0
  source = "./modules/traefik/middlewares/middleware-dashboard-basic-auth"
  app_name = var.app_name
  namespace = local.namespace
  # While the dashboard in itself is read-only, it is good practice to secure access to it.
  traefik_dashboard_username = var.traefik_dashboard_username
  traefik_dashboard_password = var.traefik_dashboard_password
  service_name = local.middleware_dashboard_basic_auth
}

module "middleware-compress" {
  count = local.create_traefik_resources ? 1 : 0
  source = "./modules/traefik/middlewares/middleware-compress"
  app_name = var.app_name
  namespace = local.namespace
  service_name = local.middleware_compress
}

module "middleware-rate-limit" {
  count = local.create_traefik_resources ? 1 : 0
  source = "./modules/traefik/middlewares/middleware-rate-limit"
  app_name = var.app_name
  namespace = local.namespace
  average = 6
  period = "1m"
  burst = 12
  service_name = local.middleware_rate_limit
}

module "middleware-security-headers" {
  count = local.create_traefik_resources ? 1 : 0
  source = "./modules/traefik/middlewares/middleware-security-headers"
  app_name = var.app_name
  namespace = local.namespace
  service_name = local.middleware_security_headers
}

module "middleware-redirect-https" {
  count = local.create_traefik_resources ? 1 : 0
  source = "./modules/traefik/middlewares/middleware-redirect-https"
  app_name = var.app_name
  namespace = local.namespace
  service_name = local.middleware_redirect_https
}

module "tlsstore" {
  count = local.create_traefik_resources ? 1 : 0
  source = "./modules/traefik/tlsstore"
  app_name = var.app_name
  namespace = "default"
  secret_name = local.traefik_secret_cert_name
  service_name = local.tls_store
}

module "tlsoptions" {
  count = local.create_traefik_resources ? 1 : 0
  source = "./modules/traefik/tlsoptions"
  app_name = var.app_name
  namespace = local.namespace
  service_name = local.tls_options
}

module "ingress-route" {
  count = local.create_traefik_resources ? 1 : 0
  source = "./modules/traefik/ingress-route"
  app_name = var.app_name
  namespace = local.namespace
  tls_store = local.tls_store
  tls_options = local.tls_options
  middleware_rate_limit = local.middleware_rate_limit
  middleware_compress = local.middleware_compress
  middleware_gateway_basic_auth = local.middleware_gateway_basic_auth
  middleware_dashboard_basic_auth = local.middleware_dashboard_basic_auth
  middleware_security_headers = local.middleware_security_headers
  svc_finances = local.finances_deployment
  secret_name = local.traefik_secret_cert_name
  issuer_name = local.issuer_name
  # host_name = "169.46.98.220.nip.io"
  # host_name = "memories.mooo.com"
  host_name = ["trimino.xyz", "www.trimino.xyz"]
  service_name = local.ingress_route
}

###################################################################################################
# cert manager                                                                                    #
###################################################################################################
module "cert-manager" {
  count = var.reverse_proxy ? 1 : 0
  source = "./modules/traefik/cert-manager/cert-manager"
  namespace = local.namespace
  chart_version = "1.18.0"
  service_name = "fin-cert-manager"
}

module "acme-issuer" {
  count = local.create_traefik_resources ? 1 : 0
  source = "./modules/traefik/cert-manager/acme-issuer"
  app_name = var.app_name
  namespace = local.namespace
  issuer_name = local.issuer_name
  acme_email = var.traefik_le_email
  # Let's Encrypt has two different services, one for staging (letsencrypt-staging) and one for
  # production (letsencrypt-prod).
  acme_server = "https://acme-staging-v02.api.letsencrypt.org/directory"
  # acme_server = "https://acme-v02.api.letsencrypt.org/directory"
  dns_names = ["trimino.xyz", "www.trimino.xyz"]
  # Digital Ocean token requires base64 encoding.
  traefik_dns_api_token = var.traefik_dns_api_token
}

module "certificate" {
  count = local.create_traefik_resources ? 1 : 0
  source = "./modules/traefik/cert-manager/certificates"
  app_name = var.app_name
  namespace = local.namespace
  issuer_name = local.issuer_name
  certificate_name = "le-cert"
  # The A record maps a name to one or more IP addresses when the IP are known and stable.
  # The CNAME record maps a name to another name. It should only be used when there are no other records on that name.
  # common_name = "trimino.xyz"
  dns_names = ["trimino.xyz", "www.trimino.xyz"]
  secret_name = local.traefik_secret_cert_name
}

###################################################################################################
# Application                                                                                     #
###################################################################################################
/***
Deployments can utilize Persistent Volumes (PVs) and Persistent Volume Claims (PVCs) for storage, but when a Deployment uses a
PVC, all replicas manage by the Deployment share the same PVC. This requires the underlying storage to support ReadWriteMany
(RWX). In RWX, the volume can be concurrently mounted to any of the nodes in the cluster with read-write access for any pod. If
the stateless application requires read-only volumes, then the underlying storage needs to support ReadOnlyMany (ROX); ROX is
similar to RWX, but it only supports read-only access for any pod.

Warning:
Since the underlying storage does not support RWX, I am using the ReadWriteOnce (RWO) access mode. In this access mode, the
volume can be mounted as read-write by a single node, but it allows multiple pods to access (read-write) that volume when the
pods are running on the same node.

*** DEPLOYMENTS WITH ONE OR MULTIPLE REPLICAS WILL NOT WORK USING RWO ***

If the deployment has only one replica, the failure manifests itself the minute the pod is assigned to another node. When this
occurs, the pod in the new node will try to create a new volume, but the new volume will use the same name as the volume in the
first node; hence, K8s will fail while creating the container.

If the deployment has multiple replicas, the failure manifests itself the minute one of the replicas is assigned to a second node
during deployment. In this case, the application will not be deployed; the issue is the same as with the single replica.
***/
module "fin-finances" {  # Using emptyDir.
  count = !var.k8s_crds ? 1 : 0
  depends_on = [
    module.fin-PostgresMaster,
    module.fin-Redis
  ]
  # Specify the location of the module, which contains the file main.tf.
  source = "./modules/deployment"
  dir_path = ".."
  #
  app_version = var.app_version
  build_image = var.build_image
  cr_login_server = local.cr_login_server
  cr_password = var.cr_password
  cr_username = var.cr_username
  deployment_name = local.finances_deployment
  image_tag = (
    var.build_image == true ?
    "" :
    "${local.cr_login_server}/${var.cr_username}/${local.finances_deployment}:${var.app_version}"
  )
  labels = {
    "app" = var.app_name
  }
  namespace = local.namespace
  replicas = 3
  strategy = {
    type = "RollingUpdate"
    max_surge = 1
    max_unavailable = 0
  }
  #######
  # Pod #
  #######
  pod = {
    affinity = {
      pod_anti_affinity = {
        preferred_during_scheduling_ignored_during_execution = [{
          weight = 100
          pod_affinity_term = {
            topology_key = "kubernetes.io/hostname"
            namespaces   = [local.namespace]
            label_selector = {
              # Tell K8s to avoid scheduling a replica on a node where there is already a pod with the label "aff-finances: running".
              match_expressions = [{
                key = "aff-finances"
                operator = "In"
                values = ["running"]
              }]
            }
          }
        }]
      }
    }
    container = [{
      name = local.finances_deployment
      # Configure environment variables specific to the app.
      env = {
        APP_NAME_VER = "${var.app_name} ${var.app_version}"
        APP_HOST = var.app_host
        RUNNING_K8S = true
        HTTP_PORT = tostring(var.app_host_port)
        PGPORT = tostring(var.postgres_port)
        PPROF = tostring(var.pprof)
        PREVENT_PROBES_OUTPUT = tostring(var.prevent_probes_output)
        S3_STORAGE = tostring(var.s3_storage)
        POSTGRES_CONNECT_TIMEOUT = var.postgres_connect_timeout
        # Identifies the Go app in pg_stat_activity when debugging active connections.
        POSTGRES_APP_NAME = var.app_name
      }
      env_from_secrets = [
        "postgres-secret"
      ]
      # You should always define a liveness probe. Keep probes light.
      liveness_probe = [{
        initial_delay_seconds = 5
        period_seconds = 20
        timeout_seconds = 3
        # Don't bother implementing retry loops; K8s will retry the probe.
        failure_threshold = 3
        success_threshold = 1
        http_get = [{
          path = "/liveness"
          port = 8080
          scheme = "HTTP"
        }]
        # tcp_socket = {
        #   port = 8080
        # }
        # exec = {
        #   command = [
        #     "/scripts/health/health-check.sh",
        #     "localhost:8080/liveness",
        #     "/findata/health-logs/probes.log"
        # ]}
      }]
      # You should always define a readiness probe, even if it's as simple as sending an HTTP request to the base URL.
      readiness_probe = [{
        # Always remember to set an initial delay to account for your app's startup time.
        initial_delay_seconds = 5
        period_seconds = 25
        timeout_seconds = 3
        failure_threshold = 3
        success_threshold = 1
        http_get = [{
          path = "/readiness"
          port = 8080
          scheme = "HTTP"
        }]
        # tcp_socket = {
        #   port = 8088
        # }
        # exec = {
        #   command = [
        #     "/scripts/health/health-check.sh",
        #     "localhost:8080/readiness",
        #     "/findata/health-logs/probes.log"
        # ]}
      }]
      # Limits and requests for CPU resources are measured in millicores. If the container needs one full core to run, use the
      # value '1000m.' If the container only needs 1/4 of a core, use the value of '250m'.
      resources = {  # QoS - Guaranteed
        limits_cpu = "150m"
        limits_memory = "300Mi"
      }
      security_context = {
        allow_privilege_escalation = false
        privileged = false
        read_only_root_filesystem = true
      }
      volume_mounts = [{
        name = "findata"
        mount_path = "/findata"
        read_only = false
      }, {
        name = "script-volume"
        mount_path = "/scripts/health"
        read_only = true
      }]
    }]
    # See empty_dir.
    init_container = [{
      name = "init-finances"
      command = ["/bin/sh"]
      args = ["-c",
        <<-EOT
        mkdir -p /findata/health-logs
        touch /findata/health-logs/probes.log
        chown -v -R 1100:1100 /findata && chmod -v -R 750 /findata
        EOT
      ]
      image = var.busybox
      image_pull_policy = "IfNotPresent"
      security_context = {
        run_as_non_root = false
        run_as_user = 0
        run_as_group = 0
        read_only_root_filesystem = true
        privileged = false
      }
      volume_mounts = [{
        name = "findata"
        mount_path = "/findata"
        read_only = false
      }]
    }, {
      name = "wait-for-dependencies"
      image = var.busybox
      image_pull_policy = "IfNotPresent"
      command = ["/bin/sh", "-c"]
      args = [
        <<-EOT
        until nc -z ${local.svc_redis} 6379; do
          echo "Waiting for Redis (${local.svc_redis}:6379)..."
          sleep 2
        done
        until nc -z ${local.svc_postgres_master} 5432; do
          echo "Waiting for Postgres (${local.svc_postgres_master}:5432)..."
          sleep 2
        done
        echo "Redis and Postgres are ready!"
        EOT
      ]
      security_context = {
        allow_privilege_escalation = false
        privileged = false
        read_only_root_filesystem = true
        run_as_non_root = true
        run_as_user = 1000
      }
    }]
    labels = {
      "app" = var.app_name
      "aff-finances" = "running"
    }
    # Ensure that the non-root user running the container has the necessary group permissions to
    # access files in mounted volumes.
    security_context = {
      fs_group = 1100
      run_as_non_root = true
      run_as_user = 1100
      run_as_group = 1100
    }
    volume_config_map = [{
      name = "script-volume"
      config_map_name = "${local.finances_deployment}-script-files"
      default_mode = "0550"
    }]
    # When using the emptyDir{}, the init_container is required.
    volume_empty_dir = [{
      name = "findata"
    }]
  }
  #############
  # Resources #
  #############
  config_map = [{
    # Same as volume.volume_config_map.config_map_name.name.
    name = "${local.finances_deployment}-script-files"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    data = {
      "health-check.sh" = "${file("${var.general_script_path}/health-check.sh")}"
    }
  }]
  role = {
    name = "${local.finances_deployment}-role"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    annotations = {}
    rules = [{
      # It provides read-only access to information without allowing modification.
      api_groups = [""]
      resources = ["pods", "configmaps"]
      verbs = ["get", "watch", "list"]
    }]
  }
  role_binding = {
    name = "${local.finances_deployment}-role-binding"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    annotations = {}
    role_ref = {
      kind = "Role"
      name = "${local.finances_deployment}-role"
      api_group = "rbac.authorization.k8s.io"
    }
    subjects = [{
      kind = "ServiceAccount"
      name = "${local.finances_deployment}-service-account"
      namespace = local.namespace
    }]
  }
  # https://kubernetes.io/docs/concepts/configuration/secret/
  secrets = [{
    name = "${local.finances_deployment}-registry-credentials"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    # Plain-text data.
    data = {
      ".dockerconfigjson" = jsonencode({
        auths = {
          "${local.cr_login_server}" = {
            auth = base64encode("${var.cr_username}:${var.cr_password}")
          }
        }
      })
    }
    type = "kubernetes.io/dockerconfigjson"
  }, {
    name = "postgres-secret"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    # Plain-text data.
    data = {
      POSTGRES_DB = var.postgres_db
      POSTGRES_USER = var.postgres_user
      POSTGRES_PASSWORD = var.postgres_password
      POSTGRES_PATH_ADMIN_SCRIPT = var.postgres_path_admin_scripts
      POSTGRES_ADMIN_USER = var.postgres_admin_user
      POSTGRES_ADMIN_PASSWORD = var.postgres_admin_user
      POSTGRES_ADMIN_DB = var.postgres_admin_db
      POSTGRES_SERVICE = local.svc_postgres_master
      POSTGRES_SSLMODE = var.postgres_sslmode
      REDIS_SERVICE = "${local.svc_redis}:6379"
    }
    type = "Opaque"
    immutable = true
  }]
  service = {
    name = local.svc_finances
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    ports = [{
      name = "ports"
      service_port = 80
      target_port = 8080
      protocol = "TCP"
    }]
    type = "ClusterIP"
  }
  service_account = {
    name = "${local.finances_deployment}-service-account"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    annotations = {}
    automount_service_account_token = false
    secrets = [{
      name = "${local.finances_deployment}-registry-credentials"
    }]
  }
}

module "fin-PostgresMaster" {
  count = !var.k8s_crds ? 1 : 0
  # Specify the location of the module, which contains the file main.tf.
  source = "./modules/statefulset"
  #
  labels = {
    "app" = var.app_name
    "db" = var.postgres_db_label
  }
  namespace = local.namespace
  replicas = 1
  statefulset_name = local.postgres_master_statefulset
  update_strategy = {
    type = "RollingUpdate"
  }
  #######
  # Pod #
  #######
  pod = {
    affinity = {
      preferred_during_scheduling_ignored_during_execution = [{
        weight = 100
        pod_affinity_term = {
          topology_key = "kubernetes.io/hostname"
          namespaces = [local.namespace]
          label_selector = {
            # Tell K8s to avoid scheduling a replica in a node where there is already a replica with the label "aff-postgres: running".
            match_expressions = [{
              "key" = "aff-postgres"
              "operator" = "In"
              "values" = ["running"]
            }]
          }
        }
      }]
    }
    container = [{
      name = "${local.postgres_master_statefulset}-container"
      /***
      "-c": This is the first argument. It's typically used in conjunction with a shell command (like /bin/sh or /bin/bash) to
      indicate that the following string should be interpreted as a command string to be executed by the shell. The -c flag tells
      the shell to read commands from the string argument that follows.
      ***/
      command = ["/bin/sh", "-c"]
      /***
      Use exec before docker-entrypoint.sh: Because you are running inside /bin/sh -c, /bin/sh becomes PID 1 inside the container,
      and docker-entrypoint.sh becomes a child process. When Kubernetes terminates or restarts the pod, it sends SIGTERM to PID 1
      (/bin/sh), which often does not forward signals to child processes -- resulting in a SIGKILL after 30 seconds and an unclean
      database shutdown.

      Fix: Add exec so the entrypoint script replaces /bin/sh as PID 1 and handles SIGTERM cleanly.
      ***/
      args = [<<-EOT
        printf "Initializing postgres...\n"
        exec /usr/local/bin/docker-entrypoint.sh postgres -c config_file=/etc/postgresql/postgresql.conf
        EOT
      ]
      env = {
        PGDATA = var.postgres_data
        PGPORT = var.postgres_port
      }
      env_from_secrets = [
        "${local.postgres_master_statefulset}-secret"
      ]
      image = var.postgres_image_tag
      image_pull_policy = "IfNotPresent"
      /***
      Gives Postgres up to 5 minutes (30 * 10s) for initial initdb or WAL recovery.
      10 (period_seconds) * 30 (failure_threshold) = 300s = 5m

      Because startup_probe blocks liveness_probe from running until it succeeds, those two settings combine to give Postgres a
      5-minute window to finish initdb or WAL recovery before Kubernetes ever considers killing the pod. (And as soon as pg_isready
      succeeds once, the startup probe finishes and hands control over to the liveness and readiness probes immediately -- it
      doesn't wait the full 5 minutes.)
      ***/
      startup_probe = [{
        period_seconds = 10
        timeout_seconds = 5
        failure_threshold = 30
        exec = {
          command = ["pg_isready", "--host=127.0.0.1", "-d", var.postgres_db, "-U", var.postgres_user, "-t", "2", "--quiet"]
        }
      }]
      liveness_probe = [{
        # initial_delay_seconds = 30  # Delay before the first probe. See startup_probe.
        period_seconds = 15  # How often to perform the probe.
        timeout_seconds = 5  # Timeout for the probe command.
        failure_threshold = 5  # Number of consecutive failures before marking unready.
        success_threshold = 1
        exec = {
          command = ["pg_isready", "-h", "127.0.0.1", "-d", var.postgres_db, "-U", var.postgres_user, "-t", "2", "--quiet"]
        }
      }]
      readiness_probe = [{
        # initial_delay_seconds = 30
        period_seconds = 5
        timeout_seconds = 3
        failure_threshold = 3
        success_threshold = 1
        exec = {
          # https://www.postgresql.org/docs/current/app-pg-isready.html
          command = ["pg_isready", "-h", "127.0.0.1", "-d", var.postgres_db, "-U", var.postgres_user, "-t", "2", "--quiet"]
        }
      }]
      resources = {  # QoS - Guaranteed
        limits_cpu = "300m"
        limits_memory = "1Gi"
      }
      security_context = {
        allow_privilege_escalation = false
        privileged = false
        read_only_root_filesystem = true
      }
      volume_mounts = [{
        name = "postgres-volume-claim"
        mount_path = "/postgresdata"
        # Use sub_path = "pgdata" on /postgresdata (because OCI Block Volumes formatted with ext4 have a lost+found folder at the
        # root that also makes initdb complain about a non-empty directory).
        sub_path = "pgdata"
        read_only = false
      }, {
        name = "postgres-volume-claim"
        mount_path = "/postgresarchive"
        sub_path = "archive"
        read_only = false
      }, {
        # /var/run/postgresql doesn't need persistent storage: It only holds temporary Unix socket and PID files while Postgres is running.
        name = "pg-run"
        mount_path = "/run/postgresql"
        read_only = false
      }, {
        name = "config-volume"
        mount_path = "/etc/postgresql"
        read_only = true
      }, {
        name = "writable-initdb-volume"
        mount_path = "/docker-entrypoint-initdb.d"
        read_only = false
      }]
    }]
    init_container = [{
      name = "init-postgres-master"
      command = ["/bin/bash"]
      args = ["-c",
        <<-EOT
        set -euo pipefail

        # Check if variable is set and not empty.
        if [[ -z "$${STANDBY_MODE:-}" ]];
        then
          printf "The environment variable STANDBY_MODE is unset or empty.\n"
          printf "Set to \"off\" for primary server.\n"
          printf "Set to \"on\" for secondary (backup) server.\n"
          exit 1
        fi

        # The variable holding the path to the directory is enclosed in double quotes to handle potential spaces or special
        # characters in the path.
        mkdir -p "$PGDATA" /postgresarchive

        if [ "$STANDBY_MODE" == "on" ];
        then
          # Check for PG_VERSION rather than ls -A so lost+found doesn't skip initialization
          if [[ ! -f "$PGDATA/PG_VERSION" ]];
          then
            printf "Waiting for primary server at %s to be ready...\n" "$PGHOST"
            until pg_isready -U replication;
            do
              sleep 2
            done

            SLOT_NAME="$${REPLICATION_SLOT:-replica_slot}"
            export PGPASSWORD="$REPLICATION_PASSWORD"

            # Drop the slot if a previous replica PVC was wiped so -C succeeds cleanly
            psql -v ON_ERROR_STOP=1 -U replication -d postgres -c \
              "SELECT pg_drop_replication_slot('$SLOT_NAME') FROM pg_replication_slots WHERE slot_name = '$SLOT_NAME' AND NOT active;"

            printf "Initializing standby from primary backup using slot %s...\n" "$SLOT_NAME"
            pg_basebackup -v -w -c fast -D "$PGDATA" -U replication -R -Xs -Fp -C -S "$SLOT_NAME"
            unset PGPASSWORD
          else
            printf "Existing database found in %s, skipping pg_basebackup.\n" "$PGDATA"
          fi
        else
          mkdir -p /docker-entrypoint-initdb.d
          cp /initdb/* /docker-entrypoint-initdb.d/

          printf "Read credentials from environment variables...\n"

          printf "Setting permissions for /docker-entrypoint-initdb.d...\n"
          chown -R 999:999 /docker-entrypoint-initdb.d
          chmod -R 750 /docker-entrypoint-initdb.d
        fi

        printf "Setting permissions for %s and /postgresarchive...\n" "$PGDATA"
        chown -R 999:999 "$PGDATA" && chmod 700 "$PGDATA"
        chown -R 999:999 /postgresarchive && chmod 750 /postgresarchive
        EOT
      ]
      env = {
        PGDATA = var.postgres_data
        PGPORT = var.postgres_port
        /***
        Setting PGHOST = "" creates the PGHOST environment variable inside the container with an empty string value, which tells
        Postgres client tools (psql, pg_isready, pg_basebackup) to connect via a local Unix domain socket instead of over TCP/IP.
        ***/
        PGHOST = ""
        # on - Secondary.
        # off - Primary.
        STANDBY_MODE = "off"
        /***
        Because the master runs STANDBY_MODE = "off", it skips the if [ "$STANDBY_MODE" == "on" ] block entirely and never touches
        REPLICATION_SLOT anyway -- so leaving REPLICATION_SLOT out of the master's env block is also 100% safe.
        ***/
        REPLICATION_SLOT = ""
      }
      env_from_secrets = [
        "${local.postgres_master_statefulset}-secret"
      ]
      image = var.postgres_image_tag
      image_pull_policy = "IfNotPresent"
      security_context = {
        run_as_user = 0
        run_as_group = 0
        run_as_non_root = false
        allow_privilege_escalation = false
        privileged = false
        read_only_root_filesystem = true
      }
      volume_mounts = [{
        name = "postgres-volume-claim"
        mount_path = "/postgresdata"
        sub_path = "pgdata"
        read_only = false
      }, {
        name = "postgres-volume-claim"
        mount_path = "/postgresarchive"
        sub_path = "archive"
        read_only = false
      }, {
        name = "readonly-initdb-volume"
        # https://hub.docker.com/_/postgres#initialization-scripts
        mount_path = "/initdb"
        read_only = true
      }, {
        name = "writable-initdb-volume"
        mount_path = "/docker-entrypoint-initdb.d"
        read_only = false
      }]
    }]
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
      "aff-postgres" = "running"
      "postgres-db" = "primary"
    }
    restart_policy = "Always"
    # Ensure that the non-root user running the container has the necessary group permissions to access files in mounted volumes.
    security_context = {
      fs_group = 999
      run_as_non_root = true
      run_as_user = 999
      run_as_group = 999
    }
    volume_config_map = [{
      name = "config-volume"
      config_map_name = "${local.postgres_master_statefulset}-conf-files"
      default_mode = "0550"
      items = [{
        key = "pg_hba.conf"
        path = "pg_hba.conf"
      }, {
        key = "pg_ident.conf"
        path = "pg_ident.conf"
      }, {
        key = "postgresql.conf"
        path = "postgresql.conf"
      }]
    }, {
      name = "readonly-initdb-volume"
      config_map_name = "${local.postgres_master_statefulset}-script-files"
      default_mode = "0550"
    }]
    volume_empty_dir = [{
      name = "writable-initdb-volume"
    }, {
      name = "pg-run"
    }]
  }
  #############
  # Resources #
  #############
  volume_claim_templates = [{
    name = "postgres-volume-claim"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    volume_mode = "Filesystem"
    # https://kubernetes.io/docs/concepts/storage/persistent-volumes/?ref=kodekloud.com#access-modes
    access_modes = ["ReadWriteOnce"]
    # The minimum amount of persistent storage that a PVC can request is 50GB. If the request is for less than 50GB, the request
    # is rounded up to 50GB.
    storage = "50Gi"
    storage_class_name = "oci-bv"
  }]
  config_map = [{
    # Same as volume_config_map.config_map_name.
    name = "${local.postgres_master_statefulset}-conf-files"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    data = {
      # https://www.postgresql.org/docs/current/auth-pg-hba-conf.html
      "pg_hba.conf" = "${file("${var.postgres_config_path}/pg_hba.conf")}"
      # https://www.postgresql.org/docs/current/auth-username-maps.html
      "pg_ident.conf" = "${file("${var.postgres_config_path}/pg_ident.conf")}"
      "postgresql.conf" = "${file("${var.postgres_config_path}/postgresql.conf")}"
    }
  }, {
    # Same as volume.volume_config_map.config_map_name.name.
    name = "${local.postgres_master_statefulset}-script-files"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    data = {
      "create-replication-user.sh" = "${file("${var.postgres_script_path}/create-replication-user.sh")}"
    }
  }]
  secrets = [{
    name = "${local.postgres_master_statefulset}-secret"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    # Plain-text data.
    data = {
      POSTGRES_DB = var.postgres_db
      POSTGRES_USER = var.postgres_user
      POSTGRES_PASSWORD = var.postgres_password
      REPLICATION_PASSWORD = var.postgres_replication_password
    }
    type = "Opaque"
    immutable = true
  }]
  service = {
    name = local.svc_postgres_master
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    ports = [{
      name = "postgres"
      service_port = 5432
      target_port = 5432
      protocol = "TCP"
    }]
    publish_not_ready_addresses = true
    type = "ClusterIP"
  }
}

module "fin-PostgresReplica" {
  count = !var.k8s_crds ? 1 : 0
  depends_on = [
    module.fin-PostgresMaster
  ]
  # Specify the location of the module, which contains the file main.tf.
  source = "./modules/statefulset"
  #
  labels = {
    "app" = var.app_name
    "db"  = var.postgres_db_label
  }
  namespace = local.namespace
  replicas = 1
  statefulset_name = local.postgres_replica_statefulset
  update_strategy = {
    type = "RollingUpdate"
  }
  #######
  # Pod #
  #######
  pod = {
    affinity = {
      pod_anti_affinity = {
        preferred_during_scheduling_ignored_during_execution = [{
          weight = 100
          pod_affinity_term = {
            topology_key = "kubernetes.io/hostname"
            namespaces   = [local.namespace]
            label_selector = {
              # Tell K8s to avoid scheduling a replica in a node where there is already a replica with the label "aff-postgres: running".
              match_expressions = [{
                "key"      = "aff-postgres"
                "operator" = "In"
                "values"   = ["running"]
              }]
            }
          }
        }]
      }
    }
    container = [{
      name = "${local.postgres_replica_statefulset}-container"
      /***
      The official postgres image sets ENTRYPOINT ["docker-entrypoint.sh"] and CMD ["postgres"] in its Dockerfile. When you set
      args in Kubernetes without overriding command, Kubernetes keeps docker-entrypoint.sh as the entrypoint and passes
      ["-c", "config_file=/postgresdata/config/postgresql.conf"] to it.
      ***/
      args = [
        "-c",
        "config_file=/etc/postgresql/postgresql.conf"
      ]
      env = {
        PGDATA = var.postgres_data
        PGPORT = var.postgres_port
      }
      env_from_secrets = [
        "${local.postgres_replica_statefulset}-secret"
      ]
      image = var.postgres_image_tag
      image_pull_policy = "IfNotPresent"
      startup_probe = [{
        period_seconds = 10
        timeout_seconds = 5
        failure_threshold = 30
        exec = {
          command = ["pg_isready", "--host=127.0.0.1", "-d", var.postgres_db, "-U", var.postgres_user, "-t", "2", "--quiet"]
        }
      }]
      liveness_probe = [{
        # initial_delay_seconds = 60  # Delay before the first probe.
        period_seconds = 10  # How often to perform the probe.
        timeout_seconds = 3  # Timeout for the probe command.
        failure_threshold = 3  # Number of consecutive failures before marking unready.
        success_threshold = 1
        exec = {
          command = ["pg_isready", "--host=127.0.0.1", "-d", var.postgres_db, "-U", var.postgres_user, "-t", "2", "--quiet"]
        }
      }]
      readiness_probe = [{
        # initial_delay_seconds = 30
        period_seconds = 5
        timeout_seconds = 3
        failure_threshold = 3
        success_threshold = 1
        exec = {
          # https://www.postgresql.org/docs/current/app-pg-isready.html
          command = ["pg_isready", "-h", "127.0.0.1", "-d", var.postgres_db, "-U", var.postgres_user, "-t", "2", "--quiet"]
        }
      }]
      resources = {  # QoS - Guaranteed
        limits_cpu = "100m"
        limits_memory = "256Mi"
      }
      security_context = {
        allow_privilege_escalation = false
        privileged = false
        read_only_root_filesystem = true
      }
      volume_mounts = [{
        name = "postgres-volume-claim"
        mount_path = "/postgresdata"
        sub_path = "pgdata"
        read_only = false
      }, {
        name = "postgres-volume-claim"
        mount_path = "/postgresarchive"
        sub_path = "archive"
        read_only = false
      }, {
        # /var/run/postgresql doesn't need persistent storage: It only holds temporary Unix socket and PID files while Postgres is running.
        name = "pg-run"
        mount_path = "/run/postgresql"
        read_only = false
      }, {
        name = "config-volume"
        mount_path = "/etc/postgresql"
        read_only = true
      }, {
        name = "writable-initdb-volume"
        mount_path = "/docker-entrypoint-initdb.d"
        read_only = false
      }]
    }]
    init_container = [{
      name = "init-postgres-replica"
      command = ["/bin/bash"]
      args = ["-c",
        <<-EOT
        set -euo pipefail

        # Check if variable is set and not empty.
        if [[ -z "$${STANDBY_MODE:-}" ]];
        then
          printf "The environment variable STANDBY_MODE is unset or empty.\n"
          printf "Set to \"off\" for primary server.\n"
          printf "Set to \"on\" for secondary (backup) server.\n"
          exit 1
        fi

        # The variable holding the path to the directory is enclosed in double quotes to handle potential spaces or special
        # characters in the path.
        mkdir -p "$PGDATA" /postgresarchive

        if [ "$STANDBY_MODE" == "on" ];
        then
          # Check for PG_VERSION rather than ls -A so lost+found doesn't skip initialization
          if [[ ! -f "$PGDATA/PG_VERSION" ]];
          then
            printf "Waiting for primary server at %s to be ready...\n" "$PGHOST"
            until pg_isready -U replication;
            do
              sleep 2
            done

            SLOT_NAME="$${REPLICATION_SLOT:-replica_slot}"
            export PGPASSWORD="$REPLICATION_PASSWORD"

            # Drop the slot if a previous replica PVC was wiped so -C succeeds cleanly
            psql -v ON_ERROR_STOP=1 -U replication -d postgres -c \
              "SELECT pg_drop_replication_slot('$SLOT_NAME') FROM pg_replication_slots WHERE slot_name = '$SLOT_NAME' AND NOT active;"

            printf "Initializing standby from primary backup using slot %s...\n" "$SLOT_NAME"
            pg_basebackup -v -w -c fast -D "$PGDATA" -U replication -R -Xs -Fp -C -S "$SLOT_NAME"
            unset PGPASSWORD
          else
            printf "Existing database found in %s, skipping pg_basebackup.\n" "$PGDATA"
          fi
        else
          mkdir -p /docker-entrypoint-initdb.d
          cp /initdb/* /docker-entrypoint-initdb.d/

          printf "Read credentials from environment variables...\n"

          printf "Setting permissions for /docker-entrypoint-initdb.d...\n"
          chown -R 999:999 /docker-entrypoint-initdb.d
          chmod -R 750 /docker-entrypoint-initdb.d
        fi

        printf "Setting permissions for %s and /postgresarchive...\n" "$PGDATA"
        chown -R 999:999 "$PGDATA" && chmod 700 "$PGDATA"
        chown -R 999:999 /postgresarchive && chmod 750 /postgresarchive
        EOT
      ]
      env = {
        PGDATA = var.postgres_data
        PGHOST = local.svc_postgres_master
        PGPORT = var.postgres_port
        # on - Secondary.
        # off - Primary.
        STANDBY_MODE = "on"
        REPLICATION_SLOT = var.postgres_replication_slot
      }
      env_from_secrets = [
        "${local.postgres_replica_statefulset}-secret"
      ]
      image = var.postgres_image_tag
      image_pull_policy = "IfNotPresent"
      security_context = {
        run_as_user = 0
        run_as_group = 0
        run_as_non_root = false
        allow_privilege_escalation = false
        privileged = false
        read_only_root_filesystem = true
      }
      volume_mounts = [{
        name = "postgres-volume-claim"
        mount_path = "/postgresdata"
        sub_path = "pgdata"
        read_only = false
      }, {
        name = "postgres-volume-claim"
        mount_path = "/postgresarchive"
        sub_path = "archive"
        read_only = false
      }, {
        name = "readonly-initdb-volume"
        # https://hub.docker.com/_/postgres#initialization-scripts
        mount_path = "/initdb"
        read_only = true
      }, {
        name = "writable-initdb-volume"
        mount_path = "/docker-entrypoint-initdb.d"
        read_only = false
      }]
    }]
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
      "aff-postgres" = "running"
      "postgres-db" = "secondary"
    }
    restart_policy = "Always"
    # Ensure that the non-root user running the container has the necessary group permissions to
    # access files in mounted volumes.
    security_context = {
      fs_group = 999
      run_as_non_root = true
      run_as_user = 999
      run_as_group = 999
    }
    volume_config_map = [{
      name = "config-volume"
      config_map_name = "${local.postgres_replica_statefulset}-conf-files"
      default_mode = "0550"
      items = [{
        key = "pg_hba.conf"
        path = "pg_hba.conf"
      }, {
        key = "pg_ident.conf"
        path = "pg_ident.conf"
      }, {
        key = "postgresql.conf"
        path = "postgresql.conf"
      }]
    }, {
      name = "readonly-initdb-volume"
      config_map_name = "${local.postgres_replica_statefulset}-script-files"
      default_mode = "0550"
    }]
    volume_empty_dir = [{
      name = "writable-initdb-volume"
    }, {
      name = "pg-run"
    }]
  }
  #############
  # Resources #
  #############
  volume_claim_templates = [{
    name = "postgres-volume-claim"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    volume_mode = "Filesystem"
    # https://kubernetes.io/docs/concepts/storage/persistent-volumes/?ref=kodekloud.com#access-modes
    access_modes = ["ReadWriteOnce"]
    # The minimum amount of persistent storage that a PVC can request is 50GB. If the request is for less than 50GB, the request
    # is rounded up to 50GB.
    storage = "50Gi"
    storage_class_name = "oci-bv"
  }]
  config_map = [{
    # Same as volume_config_map.config_map_name.
    name = "${local.postgres_replica_statefulset}-conf-files"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    data = {
      # https://www.postgresql.org/docs/current/auth-pg-hba-conf.html
      "pg_hba.conf" = "${file("${var.postgres_config_path}/pg_hba.conf")}"
      # https://www.postgresql.org/docs/current/auth-username-maps.html
      "pg_ident.conf" = "${file("${var.postgres_config_path}/pg_ident.conf")}"
      "postgresql.conf" = "${file("${var.postgres_config_path}/postgresql.conf")}"
    }
  }, {
    # Same as volume.volume_config_map.config_map_name.name.
    name = "${local.postgres_replica_statefulset}-script-files"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    data = {
      "create-replication-user.sh" = "${file("${var.postgres_script_path}/create-replication-user.sh")}"
    }
  }]
  secrets = [{
    name = "${local.postgres_replica_statefulset}-secret"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    # Plain-text data.
    data = {
      POSTGRES_DB = var.postgres_db
      POSTGRES_USER = var.postgres_user
      POSTGRES_PASSWORD = var.postgres_password
      REPLICATION_PASSWORD = var.postgres_replication_password
    }
    type = "Opaque"
    immutable = true
  }]
  service = {
    name = local.svc_postgres_replica
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    ports = [{
      name = "postgres"
      service_port = 5432
      target_port = 5432
      protocol = "TCP"
    }]
    publish_not_ready_addresses = true
    type = "ClusterIP"
  }
}

/***
In the ./modules/cronjob module, cron_job + job_template work together to create the recurring scheduled backup (CronJob), while
job creates a separate, one-off immediate Job that runs as soon as you execute terraform apply.
***/
module "fin-PostgresBackup" {
  count = !var.k8s_crds ? 1 : 0
  depends_on = [
    module.fin-PostgresMaster,
    module.fin-PostgresReplica
  ]
  # Specify the location of the module, which contains the file main.tf.
  source = "./modules/cronjob"
  /***
  Defines when and how often to run (schedule = "0 4 * * *"), concurrency rules (Forbid), and history limits. It does not run
  containers directly; it spawns a Job on schedule.
  ***/
  cron_job = {
    name = local.cronjob_postgres_backup
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    namespace = local.namespace
    # Prevents overlapping pg_dump jobs from colliding if a backup ever runs long.
    concurrency_policy = "Forbid"
    # schedule = "*/1 * * * *"  # https://crontab.guru/
    # Runs daily at 04:00 (off-peak overnight hours; note Kubernetes CronJob uses the controller-manager's timezone -- usually
    # UTC—unless time_zone is specified in kubernetes_cron_job_v1).
    schedule = "0 4 * * *" # https://crontab.guru/
  }
  /***
  Defines the Pod template (container image, postgres-backup.sh command, PGHOST, affinity, PVC mounts, security context) that
  cron_job uses every night at 04:00 when creating its scheduled Job.
  ***/
  job_template = { # The pod.
    name = "${local.cronjob_postgres_backup}-job-template"
    affinity = {
      pod_anti_affinity = {
        preferred_during_scheduling_ignored_during_execution = [{
          weight = 100
          pod_affinity_term = {
            topology_key = "kubernetes.io/hostname"
            namespaces = [local.namespace]
            label_selector = {
              # Tell K8s to avoid scheduling a replica in a node where there is already a replica with the label
              # "postgres-db: primary OR postgres-db: secondary".
              match_expressions = [{
                "key" = "postgres-db"
                "operator" = "In"
                "values" = ["primary", "secondary"]
              }]
            }
          }
        }]
      }
    }
    container = [{
      name = "${local.cronjob_postgres_backup}-container"
      command = ["/bin/bash", "/postgres/postgres-backup.sh"]
      env = {
        PGHOST = local.svc_postgres_replica
        # Points the home directory of non-root UID 2999 (which has no entry in /etc/passwd) to the writable emptyDir mount
        # instead of /. When UID 2999 isn't in /etc/passwd, $HOME defaults to /.
        HOME = "/tmp"
        # Explicitly tells psql not to save command history to disk at all during automated backup runs.
        PSQL_HISTORY = "/dev/null"
        BACKUP_RETENTION_DAYS = tostring(var.postgres_backup_retention_days)
      }
      env_from_secrets = [
        "${local.cronjob_postgres_backup}-secret"
      ]
      image = var.postgres_image_tag
      image_pull_policy = "IfNotPresent"
      security_context = {
        allow_privilege_escalation = false
        privileged = false
        read_only_root_filesystem = true
      }
      volume_mounts = [{
        name = "readonly-config"
        mount_path = "/postgres"
        read_only = true
      }, {
        name = "postgres-backup"
        mount_path = "/postgresbackup"
        read_only = false
      }, {
        # When read_only_root_filesystem = true, the container's entire root filesystem (/, /tmp, /var/tmp, etc.) is locked as
        # read-only so an attacker or buggy script cannot modify binaries or write arbitrary files to the container image layer.
        # However, bash, psql, pg_dump, and gzip rely on /tmp (and $HOME) for normal transient operations.
        name = "temp"
        mount_path = "/tmp"
        read_only = false
      }]
    }]
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
      "cron-job" = "${local.cronjob_postgres_backup}" # For pvc-inspector-pod.
    }
    namespace = local.namespace
    restart_policy = "OnFailure"
    security_context = {
      fs_group = 2999
      run_as_non_root = true
      run_as_user = 2999
      run_as_group = 2999
    }
    volume_config_map = [{
      name = "readonly-config"
      config_map_name = "${local.cronjob_postgres_backup}-script-files"
      default_mode = "0555"
    }]
    # /tmp (empty_dir) supports read_only_root_filesystem = true, and /postgresbackup
    volume_empty_dir = [{
      name = "temp"
    }]
    volume_pv = [{
      name = "postgres-backup"
      claim_name = "postgres-backup-pvc"
    }]
  }
  #############
  # Resources #
  #############
  persistent_volume_claims = [{
    name = "postgres-backup-pvc"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    wait_until_bound = false
    volume_mode = "Filesystem"
    # https://kubernetes.io/docs/concepts/storage/persistent-volumes/?ref=kodekloud.com#access-modes
    access_modes = ["ReadWriteOnce"]
    # The minimum amount of persistent storage that a PVC can request is 50GB. If the request is
    # for less than 50GB, the request is rounded up to 50GB.
    storage_size = "50Gi"
    storage_class_name = "oci-bv"
  }]
  config_map = [{
    # Same as volume_config_map.config_map_name.
    name = "${local.cronjob_postgres_backup}-script-files"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    data = {
      "postgres-backup.sh" = "${file("${var.postgres_script_path}/postgres-backup.sh")}"
    }
  }]
  env_from_secrets = [{
    name = "${local.cronjob_postgres_backup}-secret"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    # Plain-text data.
    data = {
      POSTGRES_DB = var.postgres_db
      POSTGRES_USER = var.postgres_user
      POSTGRES_PASSWORD = var.postgres_password
    }
    type = "Opaque"
    immutable = true
  }]
  /***
  Runs immediately once during terraform apply (and never repeats on a schedule).

  job is an optional convenience in the custom module: Because a newly created CronJob sits idle until its next scheduled trigger
  (04:00), defining job in ./modules/cronjob forces an immediate initial backup right when terraform apply finishes.

  (One small watch-out with keeping both: Because postgres-backup-pvc is ReadWriteOnce, if you ever run terraform apply right around
  04:00 while the scheduled CronJob pod is running on another node, the two pods could contend for the single-node volume attachment.
  For normal daytime terraform apply runs, having job run an immediate verification backup is very handy.)

  job is completely optional in Kubernetes (a CronJob only requires cron_job + job_template), and removing job from fin-PostgresBackup
  eliminates both the ReadWriteOnce PVC race condition and a whole duplicate pod definition.
  ***/
  job = var. postgres_run_immediate_backup ? {
    name = local.job_postgres_pvc
    backoff_limit = 3
    affinity = {
      pod_anti_affinity = {
        preferred_during_scheduling_ignored_during_execution = [{
          weight = 100
          pod_affinity_term = {
            topology_key = "kubernetes.io/hostname"
            namespaces = [local.namespace]
            label_selector = {
              # Tell K8s to avoid scheduling a replica in a node where there is already a replica with the label
              # "postgres-db: primary OR postgres-db: secondary".
              match_expressions = [{
                "key" = "postgres-db"
                "operator" = "In"
                "values" = ["primary", "secondary"]
              }]
            }
          }
        }]
      }
    }
    container = [{
      name = "${local.job_postgres_pvc}-container"
      command = ["/bin/bash", "/postgresscript/postgres-backup.sh"]
      image = var.postgres_image_tag
      image_pull_policy = "IfNotPresent"
      env = {
        PGHOST = local.svc_postgres_replica
        HOME = "/tmp"
        PSQL_HISTORY = "/dev/null"
        BACKUP_RETENTION_DAYS = tostring(var.postgres_backup_retention_days)
      }
      env_from_secrets = [
        "${local.cronjob_postgres_backup}-secret"
      ]
      security_context = {
        allow_privilege_escalation = false
        privileged = false
        read_only_root_filesystem = true
      }
      volume_mounts = [{
        name = "readonly-config"
        mount_path = "/postgresscript"
        read_only = true
        }, {
        name = "postgres-backup-pvc"
        mount_path = "/postgresbackup"
        read_only = false
      }, {
        name = "temp"
        mount_path = "/tmp"
        read_only = false
      }]
    }]
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    namespace = local.namespace
    restart_policy = "OnFailure"
    security_context = {
      fs_group = 2999
      run_as_non_root = true
      run_as_user = 2999
      run_as_group = 2999
    }
    volume_config_map = [{
      name = "readonly-config"
      config_map_name = "${local.cronjob_postgres_backup}-script-files"
      default_mode = "0555"
    }]
    volume_empty_dir = [{
      name = "temp"
    }]
    volume_pv = [{
      name       = "postgres-backup-pvc"
      claim_name = "postgres-backup-pvc"
    }]
  } : null
}



module "fin-Redis" {
  count = var.k8s_crds ? 0 : 1
  # Specify the location of the module, which contains the file main.tf.
  source = "./modules/deployment"
  dir_path = ".."
  #
  build_image = false
  labels = {
    "app" = var.app_name
    "redis" = var.redis_db_label
  }
  namespace = local.namespace
  replicas = 1
  image_tag = var.redis_image_tag
  deployment_name = local.redis_deployment
  strategy = {
    type = "RollingUpdate"
    max_surge = 1
    max_unavailable = 0
  }
  #######
  # Pod #
  #######
  pod = {
    container = [{
      name = "${local.redis_deployment}-container"
      /***
      Because we have read_only_root_filesystem = true, Redis will fail to start if it tries to write its AOF/RDB files to /data
      (its default directory).

      Since we mounted our volume to /wsf_data_dir/redis, add --dir /wsf_data_dir/redis to our args so Redis writes directly to
      our writable persistent mount.
      ***/
      args = ["--appendonly", "yes", "--dir", "/redis"]
      image = var.redis_image_tag
      image_pull_policy = "IfNotPresent"
      liveness_probe = [{
        initial_delay_seconds = 30  # Delay before the first probe.
        period_seconds = 10  # How often to perform the probe.
        timeout_seconds = 3  # Timeout for the probe command.
        failure_threshold = 3  # Number of consecutive failures before marking unready.
        success_threshold = 1
        exec = {
          command = ["/bin/sh", "-c", "redis-cli ping"]
          # To enforce a Redis password.
          # command = ["/bin/sh", "-c", "redis-cli -a \"$REDIS_PASSWORD\" ping"]
        }
      }]
      readiness_probe = [{
        initial_delay_seconds = 5
        period_seconds = 5
        timeout_seconds = 3
        failure_threshold = 3
        success_threshold = 1
        exec = {
          command = ["/bin/sh", "-c", "redis-cli ping"]
        }
      }]
      resources = {  # QoS - Guaranteed
        limits_cpu = "450m"
        limits_memory = "1Gi"
      }
      security_context = {
        allow_privilege_escalation = false
        privileged = false
        read_only_root_filesystem = true
      }
      volume_mounts = [{
        name = "redis"
        mount_path = "/redis"
        read_only = false
      }]
    }]
    # Ensure that the non-root user running the container has the necessary group permissions to
    # access files in mounted volumes.
    security_context = {
      fs_group = 1100
      run_as_non_root = true
      run_as_user = 1100
      run_as_group = 1100
    }
    volume_empty_dir = [{
      name = "redis"
    }]
  }
  #############
  # Resources #
  #############
  service = {
    name = local.svc_redis
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "redis" = var.redis_db_label
    }
    ports = [{
      name = "redis"
      service_port = 6379
      target_port = 6379
      protocol = "TCP"
    }]
    type = "ClusterIP"
  }
}



/***
You do NOT need a PersistentVolume (PV) for Redis -- PostgreSQL is already your source of truth, and your application is built
with a classic read-through/write-through cache pattern.
***/
module "fin-Redis-StatefulSet" {
  count = var.k8s_crds ? 0 : /*1*/0
  # Specify the location of the module, which contains the file main.tf.
  source = "./modules/statefulset"
  #
  labels = {
    "app" = var.app_name
    "redis" = var.redis_db_label
  }
  namespace = local.namespace
  replicas = 1
  statefulset_name = local.redis_statefulset
  update_strategy = {
    type = "RollingUpdate"
  }
  #######
  # Pod #
  #######
  pod = {
    container = [{
      name = "${local.redis_statefulset}-container"
      /***
      Because we have read_only_root_filesystem = true, Redis will fail to start if it tries to write its AOF/RDB files to /data
      (its default directory).

      Since we mounted our volume to /wsf_data_dir/redis, add --dir /wsf_data_dir/redis to our args so Redis writes directly to
      our writable persistent mount.
      ***/
      args = ["--appendonly", "yes", "--dir", "/redis"]
      image = var.redis_image_tag
      image_pull_policy = "IfNotPresent"
      liveness_probe = [{
        initial_delay_seconds = 30  # Delay before the first probe.
        period_seconds = 10  # How often to perform the probe.
        timeout_seconds = 3  # Timeout for the probe command.
        failure_threshold = 3  # Number of consecutive failures before marking unready.
        success_threshold = 1
        exec = {
          command = ["/bin/sh", "-c", "redis-cli ping"]
          # To enforce a Redis password.
          # command = ["/bin/sh", "-c", "redis-cli -a \"$REDIS_PASSWORD\" ping"]
        }
      }]
      readiness_probe = [{
        initial_delay_seconds = 5
        period_seconds = 5
        timeout_seconds = 3
        failure_threshold = 3
        success_threshold = 1
        exec = {
          command = ["/bin/sh", "-c", "redis-cli ping"]
        }
      }]
      resources = {  # QoS - Guaranteed
        limits_cpu = "450m"
        limits_memory = "1Gi"
      }
      security_context = {
        allow_privilege_escalation = false
        privileged = false
        read_only_root_filesystem = true
      }
      volume_mounts = [{
        name = "redis"
        mount_path = "/redis"
        read_only = false
      }]
    }]
    # Ensure that the non-root user running the container has the necessary group permissions to
    # access files in mounted volumes.
    security_context = {
      fs_group = 1100
      run_as_non_root = true
      run_as_user = 1100
      run_as_group = 1100
    }
  }
  #############
  # Resources #
  #############
  volume_claim_templates = [{
    name = "redis"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    volume_mode = "Filesystem"
    access_modes = ["ReadWriteOnce"]
    # The minimum amount of persistent storage that a PVC can request is 50GB. If the request is
    # for less than 50GB, the request is rounded up to 50GB.
    storage = "50Gi"
    storage_class_name = "oci-bv"
  }]
  service = {
    name = local.svc_redis_statefulset
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "redis" = var.redis_db_label
    }
    ports = [{
      name = "redis"
      service_port = 6379
      target_port = 6379
      protocol = "TCP"
    }]
    type = "ClusterIP"
  }
}

    /***
    In Terraform, both << and <<- are used to define heredoc strings, which are multi-line string
    literals. The key difference lies in how they handle indentation:
    <<DELIMITER (Standard Heredoc): This marker defines a standard heredoc. The content within the
    heredoc, including any leading whitespace or indentation, is preserved exactly as written. This
    means if you indent the content within your heredoc for readability in your HCL code, that
    indentation will be part of the resulting string value.
    <<-DELIMITER (Indented Heredoc): This marker defines an indented heredoc. Terraform
    automatically removes the common leading whitespace from all lines within the heredoc. This is
    particularly useful when you want to indent your heredoc content to align with the surrounding
    HCL code for readability, but you do not want that indentation to be part of the actual string
    value. Terraform calculates the smallest amount of leading whitespace present on any line
    within the heredoc and removes that amount from all lines.
    Terraform's heredoc syntax can be combined with YAML to define multi-line YAML content directly
    within a Terraform configuration. The >- syntax in YAML indicates a "folded block" scalar,
    which removes newlines within the content, while preserving a single space between lines, and
    also trims a single trailing newline if present.
    >-: This is a YAML multiline string indicator. The ">" indicates a folded style, where newlines
    are folded into spaces, and the "-" removes a trailing newline. This syntax is used to define a
    multi-line string that will be passed as a single argument to the command. This is commonly
    used when you want to execute a complex script or multiple commands within a single argument to
    the shell. See https://yaml.org/spec/1.2.2/#8112-block-chomping-indicator.
    ***/
