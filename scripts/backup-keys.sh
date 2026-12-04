#!/usr/bin/env bash
# Sichert die zwei Dinge, die ein neu aufgesetzter Cluster nicht aus Git wiederherstellen kann:
#   1. die Sealed-Secrets-Schlüssel (sonst lassen sich die SealedSecrets im Repo nicht mehr entschlüsseln)
#   2. die Root-CA (sonst müsstest du nach jedem Neuaufbau einer neuen CA vertrauen)
# Die Backups enthalten private Schlüssel und liegen deshalb bewusst AUSSERHALB des Repos.
set -euo pipefail

: "${KUBECONTEXT:?}" "${BACKUP_DIR:?}"
kubectl=(kubectl --context "$KUBECONTEXT")

# Felder entfernen, die beim Wiedereinspielen in einen neuen Cluster stören würden.
clean='del(.metadata.uid, .metadata.resourceVersion, .metadata.creationTimestamp, .metadata.managedFields, .metadata.ownerReferences)'

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

"${kubectl[@]}" get secret -n kube-system -l sealedsecrets.bitnami.com/sealed-secrets-key -o json \
  | jq ".items |= map($clean)" > "$tmp/sealed-secrets-keys.json"
count=$(jq '.items | length' "$tmp/sealed-secrets-keys.json")
if [[ "$count" -eq 0 ]]; then
  echo "Keine Sealed-Secrets-Schlüssel im Cluster gefunden – bestehendes Backup bleibt unverändert." >&2
  exit 1
fi

"${kubectl[@]}" get secret -n cert-manager homelab-root-ca -o json | jq "$clean" > "$tmp/homelab-root-ca.json"

install -m 600 "$tmp/sealed-secrets-keys.json" "$BACKUP_DIR/sealed-secrets-keys.json"
install -m 600 "$tmp/homelab-root-ca.json" "$BACKUP_DIR/homelab-root-ca.json"
echo "Gesichert nach $BACKUP_DIR: $count Sealed-Secrets-Schlüssel und die Root-CA."
