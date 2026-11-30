# shellcheck shell=bash
# Cluster access of the project containers: their service account and its role bindings

# Print the name of the ClusterRoleBinding of cluster access level "cluster"
# ClusterRoleBindings have no namespace, so the name contains the namespace.
cluster_access_binding() {
  echo "dev-$namespace-project"
}

# Print the resources that the cluster access setup creates, as kubectl resource names
cluster_access_resources() {
  echo "serviceaccount/$PROJECT_SERVICE_ACCOUNT"
  echo "rolebinding/$PROJECT_SERVICE_ACCOUNT"
  echo "clusterrolebinding/$(cluster_access_binding)"
}

# Print the metadata of a cluster access resource as JSON
cluster_access_metadata() {
  jq --null-input --arg name "$1" \
    '{name: $name, labels: {"app.kubernetes.io/part-of": "dev", "app.kubernetes.io/component": "cluster-access"}}'
}

# Print a binding of a ClusterRole to the service account of the project containers as JSON
# Usage: cluster_access_binding_manifest <kind> <name> <cluster-role>
cluster_access_binding_manifest() {
  jq --null-input \
    --arg kind "$1" \
    --argjson metadata "$(cluster_access_metadata "$2")" \
    --arg role "$3" \
    --arg account "$PROJECT_SERVICE_ACCOUNT" \
    --arg namespace "$namespace" \
    '{
      apiVersion: "rbac.authorization.k8s.io/v1",
      kind: $kind,
      metadata: $metadata,
      roleRef: {apiGroup: "rbac.authorization.k8s.io", kind: "ClusterRole", name: $role},
      subjects: [{kind: "ServiceAccount", name: $account, namespace: $namespace}]
    }'
}

# Create the service account of the project containers, and bind it to the role of a cluster access level
# Delete the bindings of the other levels. Running project containers get the new access at once.
# Usage: apply_cluster_access none|namespace|cluster
apply_cluster_access() {
  local level="$1"
  jq --null-input --argjson metadata "$(cluster_access_metadata "$PROJECT_SERVICE_ACCOUNT")" \
    '{apiVersion: "v1", kind: "ServiceAccount", metadata: $metadata}' | kube apply --filename - >/dev/null
  if [[ "$level" == namespace ]]; then
    cluster_access_binding_manifest RoleBinding "$PROJECT_SERVICE_ACCOUNT" "$NAMESPACE_ACCESS_ROLE" \
      | kube apply --filename - >/dev/null
  else
    kube delete rolebinding "$PROJECT_SERVICE_ACCOUNT" --ignore-not-found >/dev/null
  fi
  if [[ "$level" == cluster ]]; then
    cluster_access_binding_manifest ClusterRoleBinding "$(cluster_access_binding)" "$CLUSTER_ACCESS_ROLE" \
      | kube apply --filename - >/dev/null
  else
    kube delete clusterrolebinding "$(cluster_access_binding)" --ignore-not-found >/dev/null
  fi
}

# Return 0 if the Deployment of a project lacks the service account of the project containers, or
# disagrees with a cluster access level about the kubeconfig of the container
# Usage: project_access_outdated <name> none|namespace|cluster
project_access_outdated() {
  local name="$1"
  local level="$2"
  local spec
  spec="$(kube get deployment "$(project_resource "$name")" --output json | jq '.spec.template.spec')"
  [[ "$(jq --raw-output '.serviceAccountName // empty' <<<"$spec")" == "$PROJECT_SERVICE_ACCOUNT" ]] || return 0
  local has_context wants_context=true
  has_context="$(jq '.containers[0].env // [] | any(.name == "DEV_KUBE_CONTEXT")' <<<"$spec")"
  [[ "$level" != none ]] || wants_context=false
  [[ "$has_context" != "$wants_context" ]]
}

# Delete the service account of the project containers and its bindings
delete_cluster_access() {
  local resource
  for resource in $(cluster_access_resources); do
    kube delete "$resource" --ignore-not-found >&2
  done
}
