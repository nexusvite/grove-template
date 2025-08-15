#!/usr/bin/env bash
set -euo pipefail

WORKSPACE="${CI_PROJECT_DIR:-/workspace}"
COMMIT_MESSAGE_PREFIX="[AutoDeploy]"

# Ensure that the given variable is not empty, otherwise print error and exit.
function ensure_not_empty() {
  local value=$(eval "echo \"\${${1}}\"")
  [[ -z "${value}" ]] && { echo "Please provide \"${1}\" variable." >&2 && exit 1; } || true
}

# Ensure that the given variable contains no whitespaces, otherwise print error and exit.
function ensure_no_whitespaces() {
  local value=$(eval "echo \"\${${1}}\"")
  [[ "${value}" == *" "* ]] && { echo "\"${1}\" variables cannot contain spaces." >&2 && exit 1; } || true
}

# Validate that instance-related variables are set as expected.
function validate_instance_vars() {
  ensure_not_empty "INSTANCE_NAME"
  ensure_no_whitespaces "INSTANCE_NAME"
}

# Validate that deployment-related variables are set as expected.
function validate_deployment_vars() {
  ensure_not_empty "DEPLOYMENT_REQUEST_ID"
  ensure_no_whitespaces "DEPLOYMENT_REQUEST_ID"
}

# Print tooling information.
function print_tooling_info() {
  echo "Using the following tooling:"
  tofu --version
  kubectl version --client
  helm version --client
  echo "Using the following environment variables:"
  env | grep -E '^(CI|GROVE|TF|TOFU|KUBECTL|HELM|GITLAB|INSTANCE|DEPLOYMENT)'
}

# Get the cluster configuration to provide default values for the deployment.
function get_cluster_config() {
  local cluster_config_file="${WORKSPACE}/cluster.yml"

  if [[ ! -f "${cluster_config_file}" ]]; then
    echo "Cluster config file not found at ${cluster_config_file}" >&2
    exit 1
  fi

  cat "${cluster_config_file}"
}

# Get value from a YAML string.
function get_yaml_value() {
  local yaml="${1}"
  local key="${2}"

  local value=$(echo "${yaml}" | grep "${key}" | cut -d':' -f2 | tr -d '[:space:]')
  echo "${value}"
}

# Configure the git client and set the remote branch for being able to push changes.
function configure_git() {
  echo "Configuring Git..."

  ensure_not_empty "CI_PROJECT_PATH"
  ensure_not_empty "CI_SERVER_HOST"
  ensure_not_empty "GITLAB_TOKEN"
  ensure_not_empty "GITLAB_USER_EMAIL"
  ensure_not_empty "GITLAB_USER_ID"

  git config --global --add safe.directory "${WORKSPACE}"

  # Deploy tokens don't support pushing to the repository: https://gitlab.com/gitlab-org/gitlab/-/issues/223679
  git remote set-url origin "https://${GITLAB_USER_ID}:${GITLAB_TOKEN}@${CI_SERVER_HOST}/${CI_PROJECT_PATH}"
  git config --global user.email "$GITLAB_USER_EMAIL"
  git config --global user.name "$GITLAB_USER_EMAIL"
}

# Ensure instance config variables are set.
function ensure_config_vars() {
  local cluster_domain="$(get_yaml_value "$(get_cluster_config)" "TF_VAR_cluster_domain")"
  local instance_yaml="${1}"

  if [[ -z "${cluster_domain}" ]]; then
    echo "Cluster domain is not set in cluster config. Please set it." >&2
    exit 1
  fi

  if [[ -z "$(get_yaml_value "${instance_yaml}" "LMS_HOST")" ]]; then
    echo "LMS_HOST is not set in instance config. Setting it."
    echo "LMS_HOST: ${INSTANCE_NAME}.${cluster_domain}" >>"${instance_yaml}"
  fi

  if [[ -z "$(get_yaml_value "${instance_yaml}" "PREVIEW_LMS_HOST")" ]]; then
    echo "PREVIEW_LMS_HOST is not set in instance config. Setting it."
    echo "PREVIEW_LMS_HOST: preview.${INSTANCE_NAME}.${cluster_domain}" >>"${instance_yaml}"
  fi

  if [[ -z "$(get_yaml_value "${instance_yaml}" "CMS_HOST")" ]]; then
    echo "CMS_HOST is not set in instance config. Setting it."
    echo "CMS_HOST: studio.${INSTANCE_NAME}.${cluster_domain}" >>"${instance_yaml}"
  fi

  if [[ -z "$(get_yaml_value "${instance_yaml}" "DISCOVERY_HOST")" ]]; then
    echo "DISCOVERY_HOST is not set in instance config. Setting it."
    echo "DISCOVERY_HOST: discovery.${INSTANCE_NAME}.${cluster_domain}" >>"${instance_yaml}"
  fi

  if [[ -z "$(get_yaml_value "${instance_yaml}" "ECOMMERCE_HOST")" ]]; then
    echo "ECOMMERCE_HOST is not set in instance config. Setting it."
    echo "ECOMMERCE_HOST: ecommerce.${INSTANCE_NAME}.${cluster_domain}" >>"${instance_yaml}"
  fi

  if [[ -z "$(get_yaml_value "${instance_yaml}" "MFE_HOST")" ]]; then
    echo "MFE_HOST is not set in instance config. Setting it."
    echo "MFE_HOST: app.${INSTANCE_NAME}.${cluster_domain}" >>"${instance_yaml}"
  fi
}

# Ensure instance requirements are set if specified.
function ensure_requirements() {
  local requirements_file="${1}"

  if [[ -n "${REQUIREMENTS:-}" ]]; then
    echo "Requirements override is set. Overriding instance ${requirements_file}."

    if [[ -f "${requirements_file}" ]]; then
      echo "Current requirements:"
      cat "${requirements_file}"
    fi

    echo "${REQUIREMENTS}" > "${requirements_file}"
    echo "The following requirements are set:"
    cat "${requirements_file}"
  fi
}

# Push instance changes to git remote. Requires pre-configured git client.
function push_instance_changes() {
  local branch="${1}"
  local commit_message="${2}"

  echo "Pushing changes to ${branch}"
  git commit --allow-empty -am "${commit_message}"
  git push \
    -o merge_request.create \
    -o merge_request.target="${CI_COMMIT_REF_NAME}" \
    -o merge_request.merge_when_pipeline_succeeds \
    -o merge_request.remove_source_branch \
    -o merge_request.title="${commit_message}" \
    origin "${branch}"
}

# Handle instance creation or update.
function create_or_update_instance() {
  export COMMIT_TYPE="${1}"

  ensure_not_empty "COMMIT_TYPE"
  ensure_no_whitespaces "COMMIT_TYPE"

  validate_instance_vars
  validate_deployment_vars
  configure_git

  local commit_message="${COMMIT_MESSAGE_PREFIX}[${COMMIT_TYPE}] ${INSTANCE_NAME}|${DEPLOYMENT_REQUEST_ID}"
  local branch="deployment/${INSTANCE_NAME}/${DEPLOYMENT_REQUEST_ID}"

  git checkout -b "${branch}"

  echo "Preparing deployment for ${INSTANCE_NAME}"
  TF_GROVE_DEBUG="true" grove new "${INSTANCE_NAME}" --no-error-if-exits

  ensure_requirements "instances/${INSTANCE_NAME}/requirements.txt"
  ensure_config_vars "instances/${INSTANCE_NAME}/config.yml"

  TF_GROVE_DEBUG="true" grove prepare "${INSTANCE_NAME}"

  git add "instances/${INSTANCE_NAME}"

  push_instance_changes "${branch}" "${commit_message}"
}

# Archive the given instance
#
# Archiving an instance means that we scale its deployment down to 0.
# We do this by removing setting the desired number of replicas to 0 for all resources.
# Unfortunately, we cannot set every resource deployment to zero as we are not
# controlling the Tutor managed Caddy server. This means that the application won't be
# available, but we keep the namespace, Redis, and Caddy pods running. Since these
# resources have a pretty low footprint, this is not a big deal.
#
# Also, an archived instance will probably not be around for a long time.
function archive_instance() {
  validate_instance_vars
  configure_git

  local commit_message="${COMMIT_MESSAGE_PREFIX}[Archive] ${INSTANCE_NAME}"
  local branch="archive/${INSTANCE_NAME}"
  local customization_file="/tmp/archive-${INSTANCE_NAME}.json"

  git checkout -b "${branch}"

  echo "Archiving instance"

  echo '{"GROVE_ARCHIVED": true}' >>"${customization_file}"

  # TRIGGER_PAYLOAD is used by the `grove prepare` command to take additional
  # customizations from a JSON file.
  export TRIGGER_PAYLOAD="${customization_file}"
  grove prepare "${INSTANCE_NAME}"
  git add "instances/${INSTANCE_NAME}"

  push_instance_changes "${branch}" "${commit_message}"
}

# Delete the given instance
function delete_instance() {
  validate_instance_vars
  configure_git

  local commit_message="${COMMIT_MESSAGE_PREFIX}[Delete] ${INSTANCE_NAME}"
  local branch="delete/${INSTANCE_NAME}"

  git checkout -b "${branch}"

  echo "Removing instance"
  git rm -r "instances/${INSTANCE_NAME}"

  push_instance_changes "${branch}" "${commit_message}"
}

# Main function; serves as an entrypoint.
function main() {
  [[ ! -d "${WORKSPACE}" ]] && { echo "${WORKSPACE} is not a directory" && exit 1; }

  print_tooling_info

  # Create a new instance or update an existing one
  if [ -n "${NEW_INSTANCE_TRIGGER:-}" ]; then
    local instance_operation=""

    if [[ -d "$WORKSPACE/instances/$INSTANCE_NAME" ]]; then
      instance_operation="Update"
    else
      instance_operation="Create"
    fi

    echo "${instance_operation} ${INSTANCE_NAME}"
    create_or_update_instance "${instance_operation}"

  # Archive an existing instance
  elif [ -n "${ARCHIVE_INSTANCE_TRIGGER:-}" ]; then
    echo "Archive ${INSTANCE_NAME}"
    archive_instance

  # Delete an existing instance
  elif [ -n "${DELETE_INSTANCE_TRIGGER:-}" ]; then
    echo "Delete ${INSTANCE_NAME}"
    delete_instance

  # No trigger set, abort
  else
    echo "Operation not recognized." >&2
    exit 1
  fi
}

main
