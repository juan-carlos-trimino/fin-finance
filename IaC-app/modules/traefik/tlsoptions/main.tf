/***
-------------------------------------------------------
A Terraform reusable module for deploying microservices
---------------------------------------------------------------------------------------------------
The TLS options allow you to configure some parameters of the TLS connection. For more information,
see https://doc.traefik.io/traefik/https/tls/#tls-options.
---------------------------------------------------------------------------------------------------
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

resource "kubernetes_manifest" "tlsoptions" {
  manifest = {
    apiVersion = "traefik.io/v1alpha1"
    kind = "TLSOption"
    metadata = {
      name = var.service_name
      namespace = var.namespace
      labels = {
        app = var.app_name
      }
    }
    spec = {
      minVersion = "VersionTLS12"
      maxVersion = "VersionTLS13"
      # Cipher suites defined for TLS 1.2 and below cannot be used in TLS 1.3, and vice versa.
      cipherSuites = [
        "TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384",
        "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384",
        "TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305",
        "TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305",
        "TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256",
        "TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256"
      ]
      # List of the elliptic curves references that will be used in an ECDHE handshake, in
      # preference order.
      curvePreferences = [
        "X25519",
        "CurveP256",
        "CurveP384",
        "CurveP521"
      ]
      # Good security practice -- rejects direct-IP TLS handshakes (https://129.80.60.135) that don't send trimino.xyz or
      # www.trimino.xyz in SNI, preventing Traefik from ever falling back to its self-signed default cert.
      sniStrict = true
    }
  }
}
