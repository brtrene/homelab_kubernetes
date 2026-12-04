#!/usr/bin/env bash
# Rendert lokal alles, was Argo CD für einen Cluster ausrollen würde:
#   - die Kustomize-Struktur clusters/<name>/ (= alle Applications)
#   - jedes Helm-Chart mit genau den Values-Dateien aus seiner Application
#   - jedes Git-Verzeichnis, das eine Application zusätzlich ausrollt
# So fallen Tippfehler auf, bevor sie gepusht und von Argo CD gemeldet werden.
set -euo pipefail

cluster="${CLUSTER:-local}"
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

echo "==> kustomize: clusters/$cluster"
kubectl kustomize "clusters/$cluster" > "$tmp/apps.yaml"

# Alle Applications mit ihren Quellen als JSON-Zeilen
yq -o=json -I=0 'select(.kind == "Application") | {"name": .metadata.name, "ns": .spec.destination.namespace, "sources": (.spec.sources // [.spec.source])}' \
  "$tmp/apps.yaml" > "$tmp/apps.jsonl"

while read -r app; do
  name=$(jq -r .name <<<"$app")
  ns=$(jq -r .ns <<<"$app")
  while read -r src; do
    if [[ $(jq -r '.chart // empty' <<<"$src") != "" ]]; then
      chart=$(jq -r .chart <<<"$src"); repo=$(jq -r .repoURL <<<"$src"); version=$(jq -r .targetRevision <<<"$src")
      release=$(jq -r ".helm.releaseName // \"$name\"" <<<"$src")
      args=()
      while read -r vf; do
        [[ -n "$vf" ]] && args+=(--values "${vf/\$values\//}")
      done < <(jq -r '.helm.valueFiles[]?' <<<"$src")
      echo "==> helm: $name ($chart $version)"
      helm template "$release" "$chart" --repo "$repo" --version "$version" --namespace "$ns" "${args[@]}" > "$tmp/$name.yaml"
    elif [[ $(jq -r '.path // empty' <<<"$src") != "" ]]; then
      path=$(jq -r .path <<<"$src")
      echo "==> kustomize: $name ($path)"
      kubectl kustomize "$path" > "$tmp/$name-$(basename "$path").yaml"
    fi
  done < <(jq -c '.sources[]' <<<"$app")
done < "$tmp/apps.jsonl"

echo "OK – alles lässt sich rendern."
