terraform {
  # Terraform version.
  required_version = ">= 1.10.4"
  required_providers {
    oci = {
      source = "oracle/oci"
      version = ">= 9.15.0"
    }
    #
    kubernetes = {
      source = "hashicorp/kubernetes"
      version = ">= 3.5.0"
    }
    #
    null = {
      source = "hashicorp/null"
      version = ">= 3.3.2"
    }
    #
    random = {
      source = "hashicorp/random"
      version = ">= 3.9.0"
    }
    #
    helm = {
      source = "hashicorp/helm"
      version = ">= 3.3.0"
    }
    #
    digitalocean = {
      # Using an environment variable to set the DIGITALOCEAN_TOKEN.
      source = "digitalocean/digitalocean"
      version = "~> 2.109.0"
    }
  }
}

# Load and connect to Helm.
provider "helm" {
  kubernetes = {
    # Wrap the path in quotation marks and use the pathexpand function if using the tilde (~) shortcut.
    config_path = pathexpand("~/.kube/k8s-config")
  }
}

# https://docs.oracle.com/en-us/iaas/developer-tutorials/tutorials/tf-provider/01-summary.htm
provider "oci" {  # Oracle Cloud Infrastructure (OCI)
  region = var.region
}

# Configure the K8s Provider.
provider "kubernetes" {
  config_path = pathexpand("~/.kube/k8s-config")
}

provider "null" {
}

provider "digitalocean" {
}

provider "random" {
}
