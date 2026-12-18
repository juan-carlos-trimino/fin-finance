#!/bin/bash
# The '-e' option tells the shell to exit immediately if any invoked command exits with a non-zero status, which is the convention
# for indicating errors in Unix-like operating systems. It's a handy option for scripting, as it helps to catch errors and bugs early.
#
# The '-u' option treats unset or undefined variables as an error when substituting (during parameter expansion).
# Does not apply to special parameters such as wildcard * or @.
set -euo pipefail

#
# The "Dot Space Script" Trick for Running Bash Scripts in the "Current Shell"
# In Bash, a dot (".") is a command, which is synonymous with the "source" command. It executes the
# content of a specified script in the current shell environment. This differs from running a
# script directly, which executes in a subshell. Therefore, when using ".", any changes made by the
# script, such as variables assignments or directory changes, will persist in the current shell. To
# persist the environment variables, run the script like so
# $ . ./ev_app.sh
# or
# $ source ./ev_app.sh
# Please note that "source" is a synonym for dot (".") in the Bash shell, but not in POSIX sh, so
# for maximum compatibility use the period.
#

display_help() {
  printf 'Usage: %s <deploy|destroy> [OPTIONS]\n\n' "$0"
  printf "Commands:\n"
  printf "  deploy                    Plan or apply changes to the infrastructure\n"
  printf "  destroy                   Destroy the managed infrastructure\n\n"
  printf "Options:\n"
  printf "  -p, --plan                Run terraform plan (deploy only)\n"
  printf "  -a, --apply               Run terraform apply (default for deploy)\n"
  printf "                            terraform plan and terraform apply require the exact same input variables\n"
  printf "  -b, --build               Build the image (deploy only)\n"
  printf "  -n, --no-build            Use an image from the repo (deploy only)\n"
  printf "                            (The image has to exist in the repo)\n"
  printf "  -c, --purge-cert-crds     Delete cluster-wide cert-manager CRDs after destroy (destroy only)\n"
  printf "                            (WARNING: Removes all Certificates/Issuers across the cluster;\n"
  printf "                            use only when decommissioning a single-purpose cluster)\n"
  printf "  -f, --pprof               If present, pprof is enabled (deploy only)\n"
  printf "                            (If not present, pprof is disabled)\n"
  printf "  -g, --gateway             If present, use a reverse proxy (deploy only)\n"
  printf "                            (If not present, reverse proxy is not used)\n"
  printf "  -r, --prod-cert           Use Let's Encrypt production server instead of staging (deploy only)\n"
  printf "                            (Default is false; i.e., staging)\n"
  printf "      --gateway-auth        Require BasicAuth in front of the main app route (deploy only)\n"
  printf "  -v, --version <ver>       Application version; e.g., 1.0.0  (deploy only)\n"
  printf "  -y, --auto-approve        Skip interactive approval (apply or destroy)\n"
  printf "  -m, --cert-version <ver>  cert-manager chart/CRD version (default: 1.21.3)\n"
  printf "  -t, --crd-version <ver>   Traefik CRD chart version (default: 43.3.0)\n"
  printf "  -h, --help              Display help\n\n"
  printf "Examples:\n"
  printf "Deploy app by building the image, version 1.0.0, and empty-dir as storage.\n"
  printf "$ ./iac.sh deploy -b -v 1.0.0 -e\n\n"
  printf "Deploy app by not building an image, version 1.0.1, persistent storage, and enable the endpoints of pprof.\n"
  printf "$ ./iac.sh deploy -n -v 1.0.1 -i -f\n\n"
  printf "Deploy app by not building an image, version 1.0.0, persistent storage, and reverse proxy.\n"
  printf "$ ./iac.sh deploy -n -v 1.0.0 -i -g\n\n"
  exit 0
}

check_options() {
  local arr=("$@")
  local -i size="${#arr[@]}"
  if [[ "$size" -eq 0 ]];
  then
    display_help
  fi
  local command="${arr[0]}"
  local deploy_mode=""
  local auto_approve=false
  # Initialize all global variables with safe defaults (so destroy & set -u work cleanly)
  action=""
  build_image=""
  app_version=""
  cert_manager_version="1.21.3"
  traefik_crd_version="43.3.0"  # Released: 2026-12-10 (Traefik Proxy v3.8.1)
  purge_cert_crds=false
  enable_pprof=false
  use_gateway=false
  use_gateway_auth=false
  use_prod_cert=false
  case "$command" in
    -h|--help)
      display_help
      ;;
    deploy)
      action="apply"
      ;;
    destroy)
      action="destroy"
      ;;
    *)
      printf "Unknown command: %s\n\n" "$command" >&2
      display_help
      ;;
  esac
  local -i ndx=1
  # Parse remaining flags starting at index 1
  while [[ $ndx -lt $size ]];
  do
    local flag="${arr[ndx]}"
    case "$flag" in
      -h|--help)
        display_help
        ;;
      -y|--auto-approve)
        auto_approve=true
        ;;
      -p|--plan)
        if [[ "$command" != "deploy" ]];
        then
          printf "Error: %s is only valid with 'deploy'\n" "$flag" >&2
          exit 1
        fi
        action="plan"
        ;;
      -a|--apply)
        [[ "$command" == "deploy" ]] || { printf "Error: %s is only valid with 'deploy'\n" "$flag" >&2; exit 1; }
        [[ -z "$deploy_mode" ]] || { printf "Error: Cannot combine -p/--plan and -a/--apply\n" >&2; exit 1; }
        deploy_mode="apply"
        ;;
      -b|--build)
        [[ "$command" == "deploy" ]] || { printf "Error: %s is only valid with 'deploy'\n" "$flag" >&2; exit 1; }
        [[ -z "$build_image" ]] || { printf "Error: Cannot combine -b/--build and -n/--no-build\n" >&2; exit 1; }
        build_image=true
        ;;
      -n|--no-build)
        [[ "$command" == "deploy" ]] || { printf "Error: %s is only valid with 'deploy'\n" "$flag" >&2; exit 1; }
        [[ -z "$build_image" ]] || { printf "Error: Cannot combine -b/--build and -n/--no-build\n" >&2; exit 1; }
        build_image=false
        ;;
      -c|--purge-cert-crds)
        [[ "$command" == "destroy" ]] || { printf "Error: %s is only valid with 'destroy'\n" "$flag" >&2; exit 1; }
        purge_cert_crds=true
        ;;
      -f|--pprof)
        [[ "$command" == "deploy" ]] || { printf "Error: %s is only valid with 'deploy'\n" "$flag" >&2; exit 1; }
        enable_pprof=true
        ;;
      -g|--gateway)
        [[ "$command" == "deploy" ]] || { printf "Error: %s is only valid with 'deploy'\n" "$flag" >&2; exit 1; }
        use_gateway=true
        ;;
      -r|--prod-cert)
        [[ "$command" == "deploy" ]] || { printf "Error: %s is only valid with 'deploy'\n" "$flag" >&2; exit 1; }
        use_prod_cert=true
        ;;

      --gateway-auth)
        [[ "$command" == "deploy" ]] || { printf "Error: %s is only valid with 'deploy'\n" "$flag" >&2; exit 1; }
        use_gateway_auth=true
        ;;
      -m|--cert-version)
        ndx=$(( ndx + 1 ))
        if [[ $ndx -ge $size || "${arr[ndx]}" == -* ]];
        then
          printf "Error: %s requires a version argument (e.g., %s 1.21.3)\n" "$flag" "$flag" >&2
          exit 1
        fi
        cert_manager_version="${arr[ndx]}"
        ;;
      -t|--crd-version)
        [[ "$command" == "deploy" ]] || { printf "Error: %s is only valid with 'deploy'\n" "$flag" >&2; exit 1; }
        ndx=$(( ndx + 1 ))
        if [[ $ndx -ge $size || "${arr[ndx]}" == -* ]];
        then
          printf "Error: %s requires a version argument (e.g., %s 43.3.0)\n" "$flag" "$flag" >&2
          exit 1
        fi
        traefik_crd_version="${arr[ndx]}"
        ;;
      -v|--version)
        [[ "$command" == "deploy" ]] || { printf "Error: %s is only valid with 'deploy'\n" "$flag" >&2; exit 1; }
        ndx=$(( ndx + 1 ))
        if [[ $ndx -ge $size || "${arr[ndx]}" == -* ]];
        then
          printf "Error: %s requires a version argument (e.g., -v 1.0.0)\n" "$flag" >&2
          exit 1
        fi
        app_version="${arr[ndx]}"
        ;;
      *)
        printf "Error: Unknown flag '%s'\n\n" "$flag" >&2
        exit 1
        ;;
    esac
    ndx=$(( ndx + 1 ))
  done
  # Validate required deploy options
  if [[ "$command" == "deploy" ]];
  then
    [[ -n "$app_version" ]] || { printf "Error: -v/--version is required for 'deploy'\n" >&2; exit 1; }
    [[ -n "$build_image" ]] || { printf "Error: Either -b/--build or -n/--no-build is required for 'deploy'\n" >&2; exit 1; }
  fi
  # Build global Terraform arguments array
  tf_args=()
  if [[ "$auto_approve" == true && "$action" != "plan" ]];
  then
    tf_args+=("-auto-approve")
  fi
}

print_time_elapsed() {
  printf "\n*************************************************\n"
  printf "Done...\n"
  local end_time
  end_time=$(date)
  printf '%s\n' "$end_time"
  start_time_seconds=$(date -d "$1" +"%s")
  end_time_seconds=$(date -d "$end_time" +"%s")
  duration=$(( end_time_seconds - start_time_seconds ))
  printf "Time Elapsed: %02d hours %02d minutes and %02d seconds." "$((duration / 3600))" \
         "$((duration % 3600 / 60))" "$((duration % 60))"
  printf "\n*************************************************\n\n"
  return
}

# Main program
printf "\n"
check_options "$@"
printf "****************************\n"
printf "Starting deployment...\n"
start_time=$(date)
printf "%s\n" "$start_time"
printf '****************************\n\n'
# Verify all variables are bound
: "$action"
: "$build_image"
: "$app_version"
: "$enable_pprof"
: "$use_gateway"
: "$cert_manager_version"
: "$traefik_crd_version"
: "$use_prod_cert"
: "$use_gateway_auth"
#
printf "*********************\n"
printf "Debug - variables    \n"
printf "*********************\n"
# printf "action = $action\n"
# printf "build_image = $build_image\n"
# printf "app_version = $app_version\n"
# printf "enable_pprof = $enable_pprof\n"
# printf "use_gatewate = $use_gateway\n"
# printf "cert_manager_version = $cert_manager_version\n"
# printf "traefik_crd_version = $traefik_crd_version\n"
# printf "use_prod_cert = $use_prod_cert\n"
# printf "use_gateway_auth = $use_gateway_auth\n"
#
common_vars=(
  -var "pprof=$enable_pprof"
  -var "reverse_proxy=$use_gateway"
  -var "gateway_basic_auth=$use_gateway_auth"
  -var "cert_manager_version=${cert_manager_version#v}"
  -var "traefik_crd_version=${traefik_crd_version#v}"
  -var "prod_cert=$use_prod_cert"
)
# It checks whether the string is non-empty (-n), so when build_image="", the condition is false and that common_vars+=(...)
# line is completely skipped.
if [[ -n "$build_image" ]];
then
  common_vars+=(-var "build_image=$build_image")
fi
#
if [[ -n "$app_version" ]];
then
  common_vars+=(-var "app_version=$app_version")
fi
printf "*************************************************************\n"
printf "Creating the directory structure for the Terraform state file\n"
printf "*************************************************************\n"
# Because ../../../tf-states/IaC-app/ is a relative path, it resolves relative to whatever directory the shell is in when
# the script runs -- not necessarily the directory where the .sh file lives. If you want it anchored to your script's location
# regardless of where you invoke it from, resolve the script directory first.
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "$1" == "destroy" ]
then
  printf "******************************\n"
  printf "Removing the infrastructure...\n"
  printf "******************************\n"
  if [[ -f "${script_dir}/last-deploy.tfvars" ]];
  then
    destroy_vars=(-var-file="${script_dir}/last-deploy.tfvars")
  else
    destroy_vars=("${common_vars[@]}")
  fi
  # Terraform automatically loads ANY file ending in .auto.tfvars during EVERY command (plan, apply, and destroy); hence, you
  # explicitly pass -var-file="last-deploy.tfvars" to terraform destroy. Only destroy ever reads the saved file -- zero risk
  # of plan or apply accidentally picking up stale flags from a previous deployment.
  terraform -chdir="${script_dir}" "$action" "${tf_args[@]}" "${destroy_vars[@]}"
  # Deleting the Traefik CRDs after terraform destroy ensures no orphaned CRDs remain in the cluster and avoids finalizer hangs
  # on custom resources.
  if [[ -d "${script_dir}/crds/traefik" ]]; then
    printf "\n*****************************\n"
    printf "Deleting traefik's CRDs.\n"
    printf "*****************************\n"
    kubectl delete --ignore-not-found=true -f "${script_dir}/crds/traefik/"
  fi
  #
  if [[ "${purge_cert_crds}" == true ]] && [[ -d "${script_dir}/crds/cert-manager" ]];
  then
    # See https://cert-manager.io/docs/installation/helm/
    # Delete them only when you are decommissioning a dedicated, single-purpose cluster environment and want a
    # 100% clean slate.
    printf "\n*****************************\n"
    printf "Deleting cert-manager's CRDs.\n"
    printf "*****************************\n"
    kubectl delete --ignore-not-found=true -f "${script_dir}/crds/cert-manager/"
  fi
  # The -f (--force) flag tells rm to silently ignore nonexistent files.
  rm -f "${script_dir}/last-deploy.tfvars"
  print_time_elapsed "$start_time"
elif [ "$1" == "deploy" ]
then
  printf "*****************\n"
  printf "Current directory\n"
  printf "*****************\n"
  printf '%s\n\n' "$(pwd)"
  printf "*********************************\n"
  printf "Saving the vars file with secrets\n"
  printf "*********************************\n"
  # If the directory already exists, mkdir will not create it again and will not produce an error.
  # -v, --verbose => Print a message for each created directory.
  # -p, --parents => No error if existing, make parent directories as needed.
  # Adding -- before the path in mkdir ensures that even if a parent directory name somehow starts with a hyphen (-), mkdir won't
  # mistake it for a command-line flag.
  mkdir -v -p -- "${script_dir}/../../../tf-secret-vars/IaC-app/" || exit 1
  # -v, --verbose => Explain what is being done.
  # -a, --archive	=> Preserve the source's metadata, such as creation date, permissions, and
  #                  extended attributes.
  # --backup=simple => Make a backup of each existing destination file.
  #   simple, never => Always make simple backups
  # -S "SUFFIX", --suffix=SUFFIX => Override the usual backup suffix.
  cp -v -a --backup="simple" -S ".bak" -- \
     "${script_dir}/tf_secrets.auto.tfvars" \
     "${script_dir}/../../../tf-secret-vars/IaC-app/tf_secrets.auto.tfvars"
  # Lock down permissions AFTER copying the secret file and any .bak backup
  # -v, --verbose => Output a diagnostic for every file processed.
  # -R, --recursive => Change files and directories recursively.
  chmod -v -R 700 -- "${script_dir}/../../../tf-secret-vars/" || exit 1
  printf "*************************************************************\n"
  printf "Creating the directory structure for the Terraform state file\n"
  printf "*************************************************************\n"
  tfstate_dir="$(realpath -m "${script_dir}/../../../tf-states/IaC-app")"
  mkdir -v -p -- "${tfstate_dir}" || exit 1
  chmod -v -R 700 -- "${tfstate_dir}" || exit 1
  printf "**********************\n"
  printf "Initializing Terraform\n"
  printf "**********************\n"
  terraform -chdir="${script_dir}" init \
            -reconfigure \
            -input=false \
            -backend-config="path=${tfstate_dir}/terraform.tfstate"
  # Only run this step when the Traefik CRD is not already present in the cluster.
  # Because kubectl apply --server-side is 100% idempotent (it safely creates missing CRDs on a fresh cluster and updates existing
  # CRDs on an upgrade), check only if [[ "$use_gateway" == "true" ]]:
  if [[ "$use_gateway" == "true" ]];
  then
    printf "\n*****************************************\n"
    printf "Applying/Updating Traefik CRDs\n"
    printf "*****************************************\n"
    # Derives traefik_ver from traefik_crd_version while normalizing the leading v regardless of whether you pass -t 43.3.0 or -t v43.3.0.
    traefik_ver="v${traefik_crd_version#v}"
    crd_dir="${script_dir}/crds/traefik"
    # Store the version inside a small stamp file (${crd_dir}/.version) so ./iac.sh skips the download when the local CRDs already
    # match traefik_ver, and automatically re-downloads and replaces them whenever you bump traefik_ver.
    version_file="${crd_dir}/.version"
    # Checks whether the file exists yet, or if its contents differ from traefik_ver.
    if [[ ! -f "$version_file" ]] || [[ "$(cat "$version_file")" != "$traefik_ver" ]];
    then
      gh_host="github"".com"
      gh_repo="traefik/traefik-helm-chart"
      tarball_url="https://${gh_host}/${gh_repo}/archive/refs/tags/${traefik_ver}.tar.gz"
      rm -rf "$crd_dir"
      mkdir -p "$crd_dir"
      set -o pipefail
      curl -fsSL "$tarball_url" | \
        tar -xz --strip-components=3 -C "$crd_dir" "traefik-helm-chart-${traefik_ver#v}/traefik/crds"
      rm -f "${crd_dir}/kustomization.yaml"
      printf "%s" "$traefik_ver" > "$version_file"
    fi
    kubectl apply --server-side --force-conflicts -f "${crd_dir}/"
    printf "\n**********************************************\n"
    printf "Applying/Updating cert-manager CRDs\n"
    printf "**********************************************\n"
    cert_manager_ver="v${cert_manager_version#v}"  # Match your cert-manager module chart_version
    cm_crd_dir="${script_dir}/crds/cert-manager"
    cm_version_file="${cm_crd_dir}/.version"
    if [[ ! -f "$cm_version_file" ]] || [[ "$(cat "$cm_version_file")" != "$cert_manager_ver" ]];
    then
      gh_releases_host="github"".com"
      cm_repo="cert-manager/cert-manager"
      cm_crd_url="https://${gh_releases_host}/${cm_repo}/releases/download/${cert_manager_ver}/cert-manager.crds.yaml"
      rm -rf "$cm_crd_dir"
      mkdir -p "$cm_crd_dir"
      curl -fsSL "$cm_crd_url" -o "${cm_crd_dir}/cert-manager.crds.yaml" || exit 1
      printf "%s" "$cert_manager_ver" > "$cm_version_file"
    fi
    kubectl apply --server-side --force-conflicts -f "${cm_crd_dir}/"
  fi
  # Checks the live Issuer resource (le-acme-issuer) in Kubernetes right before terraform apply runs.
  # Brand-new cluster (no le-acme-issuer yet): kubectl get issuer returns empty (prev_acme_server=""), so nothing is deleted and
  # cert-manager creates everything fresh.
  prev_acme_server=""
  if [[ "$action" == "apply" && "$use_gateway" == true ]];
  then
    prev_acme_server=$(kubectl get issuer le-acme-issuer -n finances -o jsonpath='{.spec.acme.server}' 2>/dev/null || true)
  fi
  printf "\n*************************"
  printf "\nDeploying the application"
  printf "\n*************************\n"
  terraform -chdir="${script_dir}" "$action" \
    "${tf_args[@]}" \
    "${common_vars[@]}"
  # To ensure no other local user can even peek inside ${tfstate_dir} while Terraform is running, lock the folder immediately
  # after mkdir, and run chmod again at the very end after terraform apply finishes writing the state files.
  chmod -v -R 700 -- "${tfstate_dir}" || exit 1
  # If action is apply, save current variables for a future destroy.
  if [ "$action" == "apply" ];
  then
    target_acme_server="https://acme-staging-v02.api.letsencrypt.org/directory"
    if [[ "$use_prod_cert" == true ]];
    then
      target_acme_server="https://acme-v02.api.letsencrypt.org/directory"
    fi
    #
    if [[ "$use_gateway" == true && -n "$prev_acme_server" && "$prev_acme_server" != "$target_acme_server" ]];
    then
      printf "\n*********************************************************\n"
      printf "ACME server changed (%s -> %s); resetting TLS secrets...\n" "$prev_acme_server" "$target_acme_server"
      printf "*********************************************************\n"
      kubectl delete secret le-secret-cert le-acme-private-key -n finances --ignore-not-found=true
    fi
    # Add last-deploy.tfvars to your .gitignore file so Git ignores it and never commits it to your repository.
    # You need quotes around "${app_version}" because it is a string (e.g., "1.0.0" or "latest"), whereas booleans (true/false)
    # remain unquoted.
    cat <<EOF > "${script_dir}/last-deploy.tfvars"
build_image = ${build_image}
app_version = "${app_version}"
pprof = ${enable_pprof}
reverse_proxy = ${use_gateway}
gateway_basic_auth = ${use_gateway_auth}
cert_manager_version = "${cert_manager_version#v}"
traefik_crd_version = "${traefik_crd_version#v}"
prod_cert = ${use_prod_cert}
EOF
  fi
  print_time_elapsed "$start_time"
else
  printf 'Command "%s" -> Not implemented\n\n' "$1"
  display_help
fi
