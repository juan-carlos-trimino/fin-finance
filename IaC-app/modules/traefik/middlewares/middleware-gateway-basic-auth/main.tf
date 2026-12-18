/***
-------------------------------------------------------
A Terraform reusable module for deploying microservices
--------------------------------------------------------------
It uses basic authentication with SSL/TLS for the application.
--------------------------------------------------------------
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
variable traefik_gateway_username {
  type = string
  sensitive = true
}
variable traefik_gateway_password {
  type = string
  sensitive = true
}

resource "kubernetes_secret_v1" "secret" {
  metadata {
    name = "${var.service_name}-secret"
    namespace = var.namespace
    labels = {
      app = var.app_name
    }
  }
  # Plain-text data.
  data = {
    users = terraform_data.htpasswd.output
  }
  type = "Opaque"
}

# Terraform only recomputes the bcrypt hash when traefik_gateway_username or traefik_gateway_password actually changes.
resource "terraform_data" "htpasswd" {
  triggers_replace = [
    var.traefik_gateway_username,
    var.traefik_gateway_password
  ]
  # The second argument is optional and will default to 10 if unspecified. Since a bcrypt hash value includes a randomly selected
  # salt, each call to this function will return a different value, even if the given string and cost are the same.
  # Traefik supports passwords hashed with MD5, SHA1, or BCrypt.
  input = "${var.traefik_gateway_username}:${bcrypt(var.traefik_gateway_password, 10)}"
}

resource "kubernetes_manifest" "middleware" {
  manifest = {
    apiVersion = "traefik.io/v1alpha1"
    kind = "Middleware"
    metadata = {
      name = var.service_name
      namespace = var.namespace
      labels = {
        app = var.app_name
      }
    }
    #
    spec = {
      basicAuth = {
        headerField = "X-WebAuth-User"
        removeHeader = true
        # The users option is an array of authorized users. Each user will be declared using the username:encoded-password format.
        secret = kubernetes_secret_v1.secret.metadata[0].name
      }
    }
  }
}
