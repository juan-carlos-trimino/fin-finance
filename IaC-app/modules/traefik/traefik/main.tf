/***
-------------------------------------------------------
A Terraform reusable module for deploying microservices
---------------------------------------------------------------------------------------------------------------------------------
Traefik is an edge router or reverse proxy that works as an ingress controller for a Kubernetes cluster. It is responsible for
ensuring that when traffic from a web application hits the cluster, it will go to the right Service; furthermore, Traefik supports
ACME and Let's Encrypt thereby making it very easy to manage and assign an SSL/TLS certificate to a web application.

Traefik will be deployed as the reverse proxy with Basic Authentication (credentials are base64 encoded but not encrypted, see
RFC7617) over SSL/TLS (HTTPS). However, since you are using the Traefik Community Edition, only a single instance of Traefik with
Let's Encrypt is supported, and, by extension, a single point of failure is introduced to the deployment. (Traefik Enterprise
Edition with Let's Encrypt supports High Availability (HA).)
---------------------------------------------------------------------------------------------------------------------------------
Define input variables to the module.
***/
variable app_name {
  type = string
}
variable namespace {
  type = string
}
variable service_name {
  type = string
}
variable api_auth_token {
  type = string
}
variable chart_name {
  type = string
  description = "Ingress Controller Helm chart name."
  default = "traefik"
}
variable chart_repo {
  type = string
  description = "Using the official Traefik helm chart (Ingress Controller)."
  default = "https://traefik.github.io/charts"
}
variable chart_version {
  type = string
  # To use the latest version, go to https://artifacthub.io/ and type "traefik" on the edit box.
  description = "Ingress Controller Helm repository version."
}
variable load_balancer_ip {
  type = string
  description = "Optional OCI Reserved Public IP address to assign to the Traefik LoadBalancer Service."
  default = ""
}

# See 'env:' in ./modules/traefik/traefik/util/values.yaml.
resource "kubernetes_secret_v1" "secret" {
  metadata {
    name = "${var.service_name}-provider-secret"
    namespace = var.namespace
    labels = {
      app = var.app_name
    }
  }
  # Plain-text data.
  data = {
    api_auth_token = var.api_auth_token
  }
  type = "Opaque"
}

resource "helm_release" "traefik" {
  name = var.service_name
  chart = var.chart_name
  repository = var.chart_repo
  version = var.chart_version
  namespace = var.namespace
  skip_crds  = true
  values = [file("./modules/traefik/traefik/util/values.yaml")]
  set = var.load_balancer_ip != "" ? [
    {
      name = "service.spec.loadBalancerIP"
      value = var.load_balancer_ip
    }
  ] : []
}
