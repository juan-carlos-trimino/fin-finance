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
  create_app_persistent = var.persistent_disk && !var.k8s_crds
  create_app_empty = var.empty_dir && !var.k8s_crds
  create_postgres = var.db_postgres && !var.k8s_crds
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
  ####################
  # Name of Services #
  ####################
  deployment_finances = "fin-finances"
  redis_deployment = "fin-redis"
  service_name_finances = "fin-finances"
  svc_gateway = "fin-gateway"
  svc_error_page = "fin-error-page"
  svc_traefik = "fin-traefik"
  svc_redis = "fin-redis"
  svc_redis_statefulset = "fin-redis-headless"
  svc_postgres_master = "fin-postgres-master-headless"
  svc_postgres_replica = "fin-postgres-replica-headless"
  statefulset_postgres_master = "fin-postgres-master"
  redis_statefulset = "fin-redis-statefulset"
  statefulset_postgres_replica = "fin-postgres-replica"
  job_postgres_sql = "fin-postgres-sql-job"
  job_postgres_pvc = "fin-postgres-consume-pvc-job"
  cronjob_postgres_backup = "fin-postgres-cronjob-backup"
  ############
  # Services #
  ############
  # DNS translates hostnames to IP addresses; the container name is the hostname. When using Docker
  # and Docker Compose, DNS works automatically.
  # In K8s, a service makes the deployment accessible by other containers via DNS.
  # FQDN: service-name.namespace.svc.cluster.local
  svc_dns_error_page = "${local.svc_error_page}.${local.namespace}${var.cluster_domain_suffix}"
  svc_dns_finances = "${local.deployment_finances}.${local.namespace}${var.cluster_domain_suffix}"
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
  svc_finances = local.deployment_finances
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
  # The CNAME record maps a name to another name. It should only be used when there are no other
  # records on that name.
  # common_name = "trimino.xyz"
  dns_names = ["trimino.xyz", "www.trimino.xyz"]
  secret_name = local.traefik_secret_cert_name
}

###################################################################################################
# Application                                                                                     #
###################################################################################################
/***
Deployments can utilize Persistent Volumes (PVs) and Persistent Volume Claims (PVCs) for storage,
but when a Deployment uses a PVC, all replicas manage by the Deployment share the same PVC. This
requires the underlying storage to support ReadWriteMany (RWX). In RWX, the volume can be
concurrently mounted to any of the nodes in the cluster with read-write access for any pod. If the
stateless application requires read-only volumes, then the underlying storage needs to support
ReadOnlyMany (ROX); ROX is similar to RWX, but it only supports read-only access for any pod.

Warning:
Since the underlying storage does not support RWX, I am using the ReadWriteOnce (RWO) access mode.
In this access mode, the volume can be mounted as read-write by a single node, but it allows
multiple pods to access (read-write) that volume when the pods are running on the same node.

*** DEPLOYMENTS WITH ONE OR MULTIPLE REPLICAS WILL NOT WORK USING RWO ***

If the deployment has only one replica, the failure manifests itself the minute the pod is assigned
to another node. When this occurs, the pod in the new node will try to create a new volume, but the
new volume will use the same name as the volume in the first node; hence, K8s will fail while
creating the container.

If the deployment has multiple replicas, the failure manifests itself the minute one of the
replicas is assigned to a second node during deployment. In this case, the application will not be
deployed, but the issue is the same as with the single replica.
***/
module "fin-finances-persistent" {
  count = local.create_app_persistent ? 1 : 0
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
  deployment_name = local.deployment_finances
  image_tag = var.build_image == true ? "" : "${var.cr_username}/${local.deployment_finances}:${var.app_version}"
  labels = {
    "aff-finances" = "running"
    "app" = var.app_name
  }
  namespace = local.namespace
  replicas = 1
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
      name = local.deployment_finances
      affinity = {
        pod_anti_affinity = {
          required_during_scheduling_ignored_during_execution = [{
            topology_key = "kubernetes.io/hostname"
            label_selector = {
              # Tell K8s to avoid scheduling a replica in a node where there is already a replica with
              # the label "aff-finances: running".
              match_expressions = [{
                "key" = "aff-finances"
                "operator" = "In"
                "values" = ["running"]
              }]
            }
          }]
        }
      }
      # Configure environment variables specific to the app.
      env = {
        PPROF = var.pprof
        K8S = true
        HTTP_PORT = "8080"
        SVC_NAME = local.service_name_finances
        APP_NAME_VER = "${var.app_name} ${var.app_version}"
        MAX_RETRIES = 3
      }
      # *** s3 storage ***
      # env_secret = [{
      #   env_name = "AWS_SECRET_ACCESS_KEY"
      #   secret_name = "${local.deployment_finances}-s3-storage"
      #   secret_key = "aws_secret_access_key"
      # },
      # {
      #   env_name = "OBJ_STORAGE_NS"
      #   secret_name = "${local.deployment_finances}-s3-storage"
      #   secret_key = "obj_storage_ns"
      # },
      # {
      #   env_name = "AWS_REGION"
      #   secret_name = "${local.deployment_finances}-s3-storage"
      #   secret_key = "region"
      # },
      # {
      #   env_name = "AWS_ACCESS_KEY_ID"
      #   secret_name = "${local.deployment_finances}-s3-storage"
      #   secret_key = "aws_access_key_id"
      # }]
      # *** s3 storage ***
      # You should always define a liveness probe. Keep probes light.
      liveness_probe = [{
        initial_delay_seconds = 5
        period_seconds = 20
        timeout_seconds = 1
        # Don't bother implementing retry loops; K8s will retry the probe.
        failure_threshold = 1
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
        #     "/bin/sh",
        #     "-c",
        #     "ls -al /wsf_data_dir"
        # ]}
      }]
      # You should always define a readiness probe, even if it's as simple as sending an HTTP
      # request to the base URL.
      readiness_probe = [{
        # Always remember to set an initial delay to account for your app's startup time.
        initial_delay_seconds = 2
        period_seconds = 25
        timeout_seconds = 1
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
        #     "/bin/sh",
        #     "-c",
        #     "ls -al /wsf_data_dir"
        # ]}
      }]
      # Limits and requests for CPU resources are measured in millicores. If the container needs
      # one full core to run, use the value '1000m.' If the container only needs 1/4 of a core,
      # use the value of '250m.'
      resources = {  # QoS - Guaranteed
        limits_cpu = "300m"
        limits_memory = "300Mi"
      }
      security_context = {
        allow_privilege_escalation = false
        privileged = false
        read_only_root_filesystem = true
      }
      volume_mounts = [{
        name = "wsf"
        mount_path = "/wsf_data_dir"
        read_only = false
      }]
    }]


    init_container = [{
      name              = "wait-for-dependencies"
      image             = var.busybox
      image_pull_policy = "IfNotPresent"
      command           = ["/bin/sh", "-c"]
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
        privileged                 = false
        read_only_root_filesystem  = true
        run_as_non_root            = true
        run_as_user                = 1000
      }
    }]

    # See empty_dir.
    labels = {
      "app" = var.app_name
    }
    # Ensure that the non-root user running the container has the necessary group permissions to
    # access files in mounted volumes.
    security_context = {
      fs_group = 1100
      run_as_non_root = true
      run_as_user = 1100
      run_as_group = 1100
    }
    volume_pv = [{
      name = "wsf"
      claim_name = "${var.app_name}-pvc"
    }]
  }
  #############
  # Resources #
  #############
  persistent_volume_claims = [{
    name = "${var.app_name}-pvc"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    volume_mode = "Filesystem"
    access_modes = ["ReadWriteOnce"]
    # The minimum amount of persistent storage that a PVC can request is 50GB. If the request is
    # for less than 50GB, the request is rounded up to 50GB.
    storage_size = "50Gi"
    storage_class_name = "oci-bv"
  }]
  role = {
    name = "${local.deployment_finances}-role"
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
    name = "${local.deployment_finances}-role-binding"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    annotations = {}
    role_ref = {
      kind = "Role"
      name = "${local.deployment_finances}-role"
      api_group = "rbac.authorization.k8s.io"
    }
    subjects = [{
      kind = "ServiceAccount"
      name = "${local.deployment_finances}-service-account"
      namespace = local.namespace
    }]
  }
  # https://kubernetes.io/docs/concepts/configuration/secret/
  # If the order of Secrets changes, the Deployment must be changed accordingly. See
  # spec.image_pull_secrets.
  secrets = [{
    name = "${local.deployment_finances}-registry-credentials"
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
  },
    # *** s3 storage ***
    # {
    #   name = "${local.deployment_finances}-s3-storage"
    #   data = {
    #     obj_storage_ns = var.obj_storage_ns
    #     region = var.region
    #     aws_access_key_id = var.aws_access_key_id
    #     aws_secret_access_key = var.aws_secret_access_key
    #   }
    #   type = "Opaque"
    # }
    # *** s3 storage ***
  ]
  service = {
    name = local.service_name_finances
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
    name = "${local.deployment_finances}-service-account"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    annotations = {}
    automount_service_account_token = false
    secrets = [{
      name = "${local.deployment_finances}-registry-credentials"
    },
    # {
    #   name = "${local.deployment_finances}-s3-storage"
    # }
    ]
  }
}

module "fin-finances-empty" {  # Using emptyDir.
  count = local.create_app_empty ? 1 : 0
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
  deployment_name = local.deployment_finances
  image_tag = var.build_image == true ? "" : "${var.cr_username}/${local.deployment_finances}:${var.app_version}"
  labels = {
    "finances" = "running"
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
        required_during_scheduling_ignored_during_execution = [{
          topology_key = "kubernetes.io/hostname"
          label_selector = {
            # Tell K8s to avoid scheduling a replica in a node where there is already a replica with
            # the label "finances: running".
            match_expressions = [{
              "key" = "finances"
              "operator" = "In"
              "values" = ["running"]
            }]
          }
        }]
      }
    }
    container = [{
      name = local.deployment_finances
      # Configure environment variables specific to the app.
      env = {
        APP_NAME_VER = "${var.app_name} ${var.app_version}"
        APP_HOST = var.app_host
        HTTP_PORT = "8080"
        PGPORT = tostring(var.postgres_port)
        K8S = true
        PPROF = var.pprof
        PREVENT_PROBES_OUTPUT = false
        SVC_NAME = local.service_name_finances
        MAX_RETRIES = 3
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
        #     "/wsf_data_dir/health-logs/probes.log"
        # ]}
      }]
      # You should always define a readiness probe, even if it's as simple as sending an HTTP
      # request to the base URL.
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
        #     "/wsf_data_dir/health-logs/probes.log"
        # ]}
      }]
      # Limits and requests for CPU resources are measured in millicores. If the container needs
      # one full core to run, use the value '1000m.' If the container only needs 1/4 of a core,
      # use the value of '250m.'
      resources = {  # QoS - Guaranteed
        limits_cpu = "300m"
        limits_memory = "300Mi"
      }
      security_context = {
        allow_privilege_escalation = false
        privileged = false
        read_only_root_filesystem = true
      }
      volume_mounts = [{
        name = "wsf"
        mount_path = "/wsf_data_dir"
        read_only = false
      }, {
        name = "script-volume"
        mount_path = "/scripts/health"
        read_only = true
      }]
    }]
    # See empty_dir.
    init_container = [{
      name = "init-finances-emptydir"
      args = ["-c",
        <<-EOT
        mkdir -p /wsf_data_dir/health-logs
        touch /wsf_data_dir/health-logs/probes.log
        chown -v -R 1100:1100 /wsf_data_dir && chmod -v -R 750 /wsf_data_dir
        EOT
      ]
      command = ["/bin/sh"]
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
        name = "wsf"
        mount_path = "/wsf_data_dir"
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
      "aff-finances" = "running"
      "app" = var.app_name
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
      config_map_name = "${local.deployment_finances}-script-files"
      default_mode = "0550"
    }]
    # When using the emptyDir{}, the init_container is required.
    volume_empty_dir = [{
      name = "wsf"
    }]
  }
  #############
  # Resources #
  #############
  config_map = [{
    # Same as volume.volume_config_map.config_map_name.name.
    name = "${local.deployment_finances}-script-files"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    data = {
      "health-check.sh" = "${file("${var.general_script_path}/health-check.sh")}"
    }
  }]
  role = {
    name = "${local.deployment_finances}-role"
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
    name = "${local.deployment_finances}-role-binding"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    annotations = {}
    role_ref = {
      kind = "Role"
      name = "${local.deployment_finances}-role"
      api_group = "rbac.authorization.k8s.io"
    }
    subjects = [{
      kind = "ServiceAccount"
      name = "${local.deployment_finances}-service-account"
      namespace = local.namespace
    }]
  }
  # https://kubernetes.io/docs/concepts/configuration/secret/
  secrets = [{
    name = "${local.deployment_finances}-registry-credentials"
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
    }
    type = "Opaque"
    immutable = true
  }]
  service = {
    name = local.service_name_finances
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
    name = "${local.deployment_finances}-service-account"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
    }
    annotations = {}
    automount_service_account_token = false
    secrets = [{
      name = "${local.deployment_finances}-registry-credentials"
    }]
  }
}

module "fin-PostgresMaster" {
  count = local.create_postgres ? 1 : 0
  # Specify the location of the module, which contains the file main.tf.
  source = "./modules/statefulset"
  #
  labels = {
    "app" = var.app_name
    "db" = var.postgres_db_label
    "postgres-db" = "primary"
  }
  namespace = local.namespace
  replicas = 1
  statefulset_name = local.statefulset_postgres_master
  update_strategy = {
    type = "RollingUpdate"
  }
  #######
  # Pod #
  #######
  pod = {
    container = [{
      name = "${local.statefulset_postgres_master}-container"
      /***
      "-c": This is the first argument. It's typically used in conjunction with a shell command
      (like /bin/sh or /bin/bash) to indicate that the following string should be interpreted as a
      command string to be executed by the shell. The -c flag tells the shell to read commands from
      the string argument that follows.
      ***/
      args = [<<-EOT
        printf "Initializing postgres...\n"
        /usr/local/bin/docker-entrypoint.sh postgres --config_file=/postgres/config/postgresql.conf
        EOT
      ]
      command = ["/bin/sh", "-c"]
      env = {
        PGDATA = var.postgres_data
        PGPORT = var.postgres_port
      }
      env_field = [{
        name = "POD_IP"
        field_path = "status.podIP"
      }]
      env_from_secrets = [
        "${local.statefulset_postgres_master}-secret"
      ]
      image = var.postgres_image_tag
      image_pull_policy = "IfNotPresent"
      liveness_probe = [{
        initial_delay_seconds = 60  # Delay before the first probe.
        period_seconds = 10  # How often to perform the probe.
        timeout_seconds = 3  # Timeout for the probe command.
        failure_threshold = 3  # Number of consecutive failures before marking unready.
        success_threshold = 1
        exec = {
          command = ["/bin/sh",
            "-c",
            "pg_isready --host=$(POD_IP) --username=$(POSTGRES_USER)"
          ]
        }
      }]
      readiness_probe = [{
        initial_delay_seconds = 30
        period_seconds = 5
        timeout_seconds = 3
        failure_threshold = 3
        # success_threshold = 1
        exec = {
          # https://www.postgresql.org/docs/current/app-pg-isready.html
          command = ["/bin/sh",
            "-c",
            "pg_isready --host=$(POD_IP) --username=$(POSTGRES_USER)"
          ]
        }
      }]
      resources = {  # QoS - Guaranteed
        limits_cpu = "250m"
        limits_memory = "1Gi"
      }
      security_context = {
        allow_privilege_escalation = false
        privileged = false
        read_only_root_filesystem = true
      }
      volume_mounts = [{
        name = "postgres"
        mount_path = "/postgres-data"
        # Use sub_path = "pgdata" on /postgres-data (because OCI Block Volumes formatted with ext4 have a lost+found folder at the
        # root that also makes initdb complain about a non-empty directory).
        sub_path = "pgdata"
        read_only = false
      }, {
        name = "postgres"
        mount_path = "/postgres-archive"
        sub_path = "archive"
        read_only = false
      }, {
        # /var/run/postgresql doesn't need persistent storage: It only holds temporary Unix socket and PID files while Postgres is running.
        name = "pg-run"
        mount_path = "/run/postgresql"
        read_only = false
      }, {
        name = "config-volume"
        mount_path = "/postgres/config"
        read_only = true
      }, {
        name = "writable-initdb-volume"
        mount_path = "/docker-entrypoint-initdb.d"
        read_only = false
      }]
    }]
    init_container = [{
      name = "init-master"
      args = ["-c",
        <<-EOT
        # Check if variable is set and not empty.
        if [[ ! -n "$STANDBY_MODE" ]];
        then
          printf "The environment variable STANDBY_MODE is unset or empty.\n"
          printf "Set to \"off\" for primary server.\n"
          printf "Set to \"on\" for secondary (backup) server.\n"
          exit 1
        fi
        # The variable holding the path to the directory is enclosed in double quotes to handle potential spaces or special
        # characters in the path.
        if [ ! -d "$PGDATA" ];
        then
          printf "Creating data directory...\n"
          mkdir -p "$PGDATA"
        fi
        #
        if [ "$STANDBY_MODE" == "on" ];
        then
          # Initialize from backup if data directory is empty.
          if [ -z "$(ls -A "$PGDATA")" ];
          then
            printf "Initializing from backup...\n"
            # The PGPASSWORD environment variable in PostgreSQL allows the specification of a password for database connections
            # without requiring interactive input. This variable can be set in the shell before executing PostgreSQL client
            # applications like psql or pg_dump.
            export PGPASSWORD=$REPLICATION_PASSWORD
            # https://www.postgresql.org/docs/current/app-pgbasebackup.html
            pg_basebackup -v -D $PGDATA -U replication -R -Xs -Fp
          fi
        else
          # cat /postgres/initdb/create-replication-user.sh
          # https://hub.docker.com/_/postgres#initialization-scripts
          if [ ! -d "/docker-entrypoint-initdb.d" ];
          then
            mkdir /docker-entrypoint-initdb.d
          fi
          cp /postgres/initdb/* /docker-entrypoint-initdb.d/
          printf "Adding credential...\n"
          sed -i "s/#POSTGRES_USER/$${POSTGRES_USER}/g" /docker-entrypoint-initdb.d/create-replication-user.sh
          sed -i "s/#POSTGRES_DB/$${POSTGRES_DB}/g" /docker-entrypoint-initdb.d/create-replication-user.sh
          sed -i "s/#REPLICATION_PASSWORD/$${REPLICATION_PASSWORD}/g" /docker-entrypoint-initdb.d/create-replication-user.sh
          printf "Changing permissions for emptyDir...\n"
          chown -v -R 999:999 /docker-entrypoint-initdb.d && chmod -v -R 750 /docker-entrypoint-initdb.d
          # cat /docker-entrypoint-initdb.d/create-replication-user.sh
        fi
        printf "Changing permissions for %s...\n" "$PGDATA"
        chown -v -R 999:999 "$PGDATA" && chmod -v -R 750 "$PGDATA"
        printf "Changing permissions for /postgres-archive"
        chown -v -R 999:999 /postgres-archive && chmod -v -R 750 /postgres-archive
        EOT
      ]
      command = ["/bin/bash"]
      env = {
        PGDATA = var.postgres_data
        PGPORT = var.postgres_port
        PGHOST = ""
        # on - Secondary.
        # off - Primary.
        STANDBY_MODE = "off"
      }
      env_from_secrets = [
        "${local.statefulset_postgres_master}-secret"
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
        name = "postgres"
        mount_path = "/postgres-data"
        sub_path   = "pgdata"
        read_only = false
      }, {
        name = "postgres"
        mount_path = "/postgres-archive"
        sub_path = "archive"
        read_only = false
      }, {
        name = "readonly-initdb-volume"
        # https://hub.docker.com/_/postgres#initialization-scripts
        mount_path = "/postgres/initdb"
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
      config_map_name = "${local.statefulset_postgres_master}-conf-files"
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
      config_map_name = "${local.statefulset_postgres_master}-script-files"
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
    name = "postgres"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    volume_mode = "Filesystem"
    # https://kubernetes.io/docs/concepts/storage/persistent-volumes/?ref=kodekloud.com#access-modes
    access_modes = ["ReadWriteOnce"]
    # The minimum amount of persistent storage that a PVC can request is 50GB. If the request is
    # for less than 50GB, the request is rounded up to 50GB.
    storage = "50Gi"
    storage_class_name = "oci-bv"
  }]
  config_map = [{
    # Same as volume_config_map.config_map_name.
    name = "${local.statefulset_postgres_master}-conf-files"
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
    name = "${local.statefulset_postgres_master}-script-files"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    data = {
      "create-replication-user.sh" = "${file("${var.postgres_script_path}/create-replication-user.sh")}"
      #jct  "banking-system.sh" = "${file("${var.postgres_script_path}/banking-system.sh")}"
    }
  }#, { jct
    # Same as volume.volume_config_map.config_map_name.name.
    # name = "${local.statefulset_postgres_master}-sql-files"
    # namespace = local.namespace
    # labels = {
    #   "app" = var.app_name
    #   "db" = var.postgres_db_label
    # }
    # data = {
    #   "banking-system.sql" = "${file("${var.postgres_sql_path}/baseline/banking-system.sql")}"
    # }
  # }
  ]
  # job = {
  #   name = local.job_postgres_sql
  #   backoff_limit = 3
  #   container = [{
  #     name = "${local.job_postgres_sql}-container"
  #     /***
  #     The pg_isready utility in PostgreSQL is designed to check the connection status of a
  #     PostgreSQL database server. It determines whether a server is accepting connections and
  #     returns an exit status to indicate the result. This is particularly useful in scripting and
  #     automation, especially when dealing with server startup or containerized environments where
  #     you need to ensure the database is fully operational before other services attempt to
  #     connect.

  #     pg_isready attempts to establish a connection to the specified PostgreSQL server, using
  #     parameters like hostname, port, and username. It does not require a correct password or
  #     database name to determine the server's status, though providing incorrect values will result
  #     in a logged failed connection attempt on the server side.

  #     If your database is running initialization scripts (e.g., in Docker's
  #     /docker-entrypoint-initdb.d), pg_isready might report the server as ready even if these
  #     scripts are still running and the database is not fully populated. Consider the implications
  #     for your specific use case.
  #     ***/
  #     args = [
  #       "./postgres/scripts/banking-system.sh ./postgres/sql/banking-system.sql"
  #     ]
  #     command = ["bash", "-c"]
  #     image = var.postgres_image_tag
  #     image_pull_policy = "IfNotPresent"
  #     # https://www.postgresql.org/docs/current/libpq-envars.html
  #     env = {
  #       PGHOST = local.svc_postgres_master
  #       PGPORT = var.postgres_port
  #     }
  #     env_from_secrets = [
  #       "${local.statefulset_postgres_master}-secret"
  #     ]
  #     security_context = {
  #       allow_privilege_escalation = false
  #       privileged = false
  #       read_only_root_filesystem = true
  #     }
  #     volume_mounts = [{
  #       name = "sql-volume"
  #       mount_path = "/postgres/sql"
  #       read_only = true
  #     }, {
  #       name = "script-volume"
  #       mount_path = "/postgres/scripts"
  #       read_only = true
  #     }]
  #   }]
  #   labels = {
  #     "app" = var.app_name
  #     "db" = var.postgres_db_label
  #   }
  #   namespace = local.namespace
  #   restart_policy = "OnFailure"
  #   security_context = {
  #     fs_group = 2999
  #     run_as_non_root = true
  #     run_as_user = 2999
  #     run_as_group = 2999
  #   }
  #   volume_config_map = [{
  #     name = "sql-volume"
  #     config_map_name = "${local.statefulset_postgres_master}-sql-files"
  #     default_mode = "0550"
  #   }, {
  #     name = "script-volume"
  #     config_map_name = "${local.statefulset_postgres_master}-script-files"
  #     default_mode = "0550"
  #   }]
  #   timeouts = {
  #     # If the job takes too long, K8s ends the deployment and issues the error:
  #     #   Error: job: finances/fin-postgres-sql-job is not in complete state
  #     # To avoid the error, set the timeout accordingly.
  #     create = "120s"
  #   }
  # }
  secrets = [{
    name = "${local.statefulset_postgres_master}-secret"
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
  count = local.create_postgres ? /*1*/0 : 0
  depends_on = [
    module.fin-PostgresMaster
  ]
  # Specify the location of the module, which contains the file main.tf.
  source = "./modules/statefulset"
  #
  labels = {
    "app" = var.app_name
    "db" = var.postgres_db_label
    "postgres-db" = "secondary"
  }
  namespace = local.namespace
  replicas = 1
  statefulset_name = local.statefulset_postgres_replica
  update_strategy = {
    type = "RollingUpdate"
  }
  volume_claim_templates = [{
    name = "wsf"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    volume_mode = "Filesystem"
    # https://kubernetes.io/docs/concepts/storage/persistent-volumes/?ref=kodekloud.com#access-modes
    access_modes = ["ReadWriteOnce"]
    # The minimum amount of persistent storage that a PVC can request is 50GB. If the request is
    # for less than 50GB, the request is rounded up to 50GB.
    storage = "50Gi"
    storage_class_name = "oci-bv"
  }]
  #######
  # Pod #
  #######
  pod = {
    affinity = {
      pod_anti_affinity = {
        required_during_scheduling_ignored_during_execution = [{
          topology_key = "kubernetes.io/hostname"
          label_selector = {
            # Tell K8s to avoid scheduling a replica in a node where there is already a replica with
            # the label "postgres-db: primary".
            match_expressions = [{
              "key" = "postgres-db"
              "operator" = "In"
              "values" = ["primary"]
            }]
          }
        }]
      }
    }
    container = [{
      name = "${local.statefulset_postgres_replica}-container"
      args = ["-c",
        "config_file=/postgres/config/postgresql.conf"
      ]
      env = {
        PGDATA = var.postgres_data
        PGPORT = var.postgres_port
      }
      env_field = [{
        name = "POD_IP"
        field_path = "status.podIP"
      }]
      env_from_secrets = [
        "${local.statefulset_postgres_replica}-secret"
      ]
      image = var.postgres_image_tag
      image_pull_policy = "IfNotPresent"
      liveness_probe = [{
        initial_delay_seconds = 60  # Delay before the first probe.
        period_seconds = 10  # How often to perform the probe.
        timeout_seconds = 3  # Timeout for the probe command.
        failure_threshold = 3  # Number of consecutive failures before marking unready.
        success_threshold = 1
        exec = {
          command = ["/bin/sh",
            "-c",
            "pg_isready --host=$(POD_IP) --username=$(POSTGRES_USER)"
          ]
        }
      }]
      readiness_probe = [{
        initial_delay_seconds = 30
        period_seconds = 5
        timeout_seconds = 3
        failure_threshold = 3
        # success_threshold = 1
        exec = {
          # https://www.postgresql.org/docs/current/app-pg-isready.html
          command = ["/bin/sh",
            "-c",
            "pg_isready --host=$(POD_IP) --username=$(POSTGRES_USER)"
          ]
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
        name = "wsf"
        mount_path = "/wsf_data_dir"
        read_only = false
      }, {
        name = "wsf"
        mount_path = "/var/run/postgresql"  # The path where Postgres stores its data.
        read_only = false
      }, {
        name = "config-volume"
        mount_path = "/postgres/config"
        read_only = false
      }, {
        name = "writable-initdb-volume"
        mount_path = "docker-entrypoint-initdb.d"
        read_only = false
      }]
    }]
    init_container = [{
      name = "init-replica"
      args = ["-c",
        <<-EOT
        # Check if variable is set and not empty.
        if [[ ! -n "$STANDBY_MODE" ]];
        then
          printf "The environment variable STANDBY_MODE is unset or empty.\n"
          printf "Set to \"on\" for primary server.\n"
          printf "Set to \"off\" for secondary (backup) server.\n"
          exit 1
        fi
        # The variable holding the path to the directory is enclosed in double quotes to handle
        # potential spaces or special characters in the path.
        if [ ! -d "$PGDATA" ];
        then
          printf "Creating data directory...\n"
          mkdir -p "$PGDATA"
          printf "Creating archive directory...\n"
          mkdir -p /wsf_data_dir/data/archive
        fi
        #
        if [ "$STANDBY_MODE" == "on" ];
        then
          # Initialize from backup if data directory is empty.
          if [ -z "$(ls -A "$PGDATA")" ];
          then
            printf "Initializing from backup...\n"
            # The PGPASSWORD environment variable in PostgreSQL allows the specification of a password
            # for database connections without requiring interactive input. This variable can be set in
            # the shell before executing PostgreSQL client applications like psql or pg_dump.
            export PGPASSWORD=$REPLICATION_PASSWORD
            # https://www.postgresql.org/docs/current/app-pgbasebackup.html
            pg_basebackup -v -h $PGHOST -D $PGDATA -U replication -R -Xs -Fp
          fi
        else
          # cat /postgres/initdb/create-replication-user.sh
          # https://hub.docker.com/_/postgres#initialization-scripts
          if [ ! -d "/docker-entrypoint-initdb.d" ];
          then
            mkdir /docker-entrypoint-initdb.d
          fi
          cp /postgres/initdb/* /docker-entrypoint-initdb.d/
          printf "Adding credential...\n"
          sed -i 's/#POSTGRES_USER/$(POSTGRES_USER)/g' /docker-entrypoint-initdb.d/create-replication-user.sh
          sed -i 's/#POSTGRES_DB/$(POSTGRES_DB)/g' /docker-entrypoint-initdb.d/create-replication-user.sh
          sed -i 's/#REPLICATION_PASSWORD/$(REPLICATION_PASSWORD)/g' /docker-entrypoint-initdb.d/create-replication-user.sh
          printf "Changing permissions for emptyDir...\n"
          chown -v -R 1999:1999 /docker-entrypoint-initdb.d && chmod -v -R 750 /docker-entrypoint-initdb.d
          # cat /docker-entrypoint-initdb.d/create-replication-user.sh
        fi
        printf "Changing permissions for /wsf_data_dir...\n"
        chown -v -R 1999:1999 /wsf_data_dir && chmod -v -R 750 /wsf_data_dir
        EOT
      ]
      command = ["/bin/sh"]
      env = {
        PGDATA = var.postgres_data
        PGHOST = local.svc_postgres_master
        PGPORT = var.postgres_port
        # on - Secondary.
        # off - Primary.
        STANDBY_MODE = "on"
      }
      env_from_secrets = [
        "${local.statefulset_postgres_replica}-secret"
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
        name = "wsf"
        mount_path = "/wsf_data_dir"
        read_only = false
      }, {
        name = "readonly-initdb-volume"
        # https://hub.docker.com/_/postgres#initialization-scripts
        mount_path = "/postgres/initdb"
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
    }
    restart_policy = "Always"
    # Ensure that the non-root user running the container has the necessary group permissions to
    # access files in mounted volumes.
    security_context = {
      fs_group = 1999
      run_as_non_root = true
      run_as_user = 1999
      run_as_group = 1999
    }
    volume_config_map = [{
      name = "config-volume"
      config_map_name = "${local.statefulset_postgres_replica}-conf-files"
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
      config_map_name = "${local.statefulset_postgres_replica}-script-files"
      default_mode = "0550"
    }]
    volume_empty_dir = [{
      name = "writable-initdb-volume"
    }]
  }
  #############
  # Resources #
  #############
  config_map = [{
    # Same as volume_config_map.config_map_name.
    name = "${local.statefulset_postgres_replica}-conf-files"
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
    name = "${local.statefulset_postgres_replica}-script-files"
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
    name = "${local.statefulset_postgres_replica}-secret"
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
    selector = {
      "svc_selector_label" = "svc-${local.svc_postgres_replica}"
    }
    publish_not_ready_addresses = true
    type = "ClusterIP"
  }
}

module "fin-PostgresBackup" {
  count = local.create_postgres ? /*1*/0 : 0
  depends_on = [
    module.fin-PostgresMaster
  ]
  # Specify the location of the module, which contains the file main.tf.
  source = "./modules/cronjob"
  #
  cron_job = {
    name = local.cronjob_postgres_backup
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    namespace = local.namespace
    concurrency_policy = "Forbid"  # Do not allow concurrent executions.
    # schedule = "*/1 * * * *"  # https://crontab.guru/
    # Run every day at 04:00.
    schedule = "0 4 * * *"  # https://crontab.guru/
  }
  job_template = {  # The pod.
    name = "${local.cronjob_postgres_backup}-job-template"
    affinity = {
      pod_anti_affinity = {
        required_during_scheduling_ignored_during_execution = [{
          topology_key = "kubernetes.io/hostname"
          label_selector = {
            # Tell K8s to avoid scheduling a replica in a node where there is already a replica with
            # the label "postgres-db: primary OR postgres-db: secondary".
            match_expressions = [{
              "key" = "postgres-db"
              "operator" = "In"
              "values" = ["primary", "secondary"]
            }]
          }
        }]
      }
    }
    container = [{
      name = "${local.cronjob_postgres_backup}-container"
      command = ["./postgres/backup/postgres-backup.sh"]
      env = {
        PGHOST = local.svc_postgres_master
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
        name = "readonly-backup-volume"
        mount_path = "/postgres/backup"
        read_only = true
      }, {
        name = "wsf"
        mount_path = "/wsf_data_dir"
        read_only = false
      }]
    }]
    init_container = [{
      name = "init-pv-container"
      args = ["-c",
        <<-EOT
        printf "Changing permissions for /wsf_data_dir...\n"
        chmod -v -R 750 /wsf_data_dir
        chown -v -R 2999:2999 /wsf_data_dir
        EOT
      ]
      # Change permissions on a Kubernetes Persistent Volume.
      command = ["/bin/sh"]
      image = var.busybox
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
        name = "wsf"
        mount_path = "/wsf_data_dir"
        read_only = false
      }]
    }]
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
      "cron-job" = "${local.cronjob_postgres_backup}"  # For pvc-inspector-pod.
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
      name = "readonly-backup-volume"
      config_map_name = "${local.cronjob_postgres_backup}-script-files"
      default_mode = "0550"
    }]
    volume_pv = [{
      name = "wsf"
      claim_name = "wsf-pvc"
    }]
  }
  #############
  # Resources #
  #############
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
  job = {
    name = local.job_postgres_pvc
    backoff_limit = 3
    container = [{
      name = "${local.job_postgres_pvc}-container"
      command = ["./postgres/backup/postgres-backup.sh"]
      image = var.postgres_image_tag
      image_pull_policy = "IfNotPresent"
      env = {
        PGHOST = local.svc_postgres_master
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
        name = "readonly-backup-volume"
        mount_path = "/postgres/backup"
        read_only = true
      }, {
        name = "wsf"
        mount_path = "/wsf_data_dir"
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
      name = "readonly-backup-volume"
      config_map_name = "${local.cronjob_postgres_backup}-script-files"
      default_mode = "0550"
    }]
    volume_pv = [{
      name = "wsf"
      claim_name = "wsf-pvc"
    }]
    # timeouts = {
    #   # See the sleep function in postgres-backup.sh.
    #   create = "400s"
    # }
  }
  persistent_volume_claims = [{
    name = "wsf-pvc"
    namespace = local.namespace
    labels = {
      "app" = var.app_name
      "db" = var.postgres_db_label
    }
    volume_mode = "Filesystem"
    # https://kubernetes.io/docs/concepts/storage/persistent-volumes/?ref=kodekloud.com#access-modes
    access_modes = ["ReadWriteOnce"]
    # The minimum amount of persistent storage that a PVC can request is 50GB. If the request is
    # for less than 50GB, the request is rounded up to 50GB.
    storage_size = "50Gi"
    storage_class_name = "oci-bv"
  }]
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
    # >-
