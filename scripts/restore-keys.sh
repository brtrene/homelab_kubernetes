#!/usr/bin/env bash
# Spielt die mit backup-keys.sh gesicherten Schlüssel in einen frischen Cluster ein –
# BEVOR Argo CD Sealed Secrets und cert-manager installiert. Die Controller finden
# die Schlüssel dann beim Start vor und erzeugen keine neuen.
set -euo pipefail

: "${KUBECONTEXT:?}" "${BACKUP_DIR:?}"
kubectl=(kubectl --context "$KUBECONTEXT")

ensure_namespace() {
  "${kubectl[@]}" create namespace "$1" --dry-run=client -o yaml | "${kubectl[@]}" apply -f - >/dev/null
}

if [[ -f "$BACKUP_DIR/sealed-secrets-keys.json" ]]; then
  echo "Spiele Sealed-Secrets-Schlüssel aus $BACKUP_DIR ein ..."
  "${kubectl[@]}" apply -f "$BACKUP_DIR/sealed-secrets-keys.json"
else
  echo "Kein Sealed-Secrets-Backup gefunden – der Controller erzeugt einen neuen Schlüssel."
  echo "  -> danach: make jenkins-admin-secret (neu versiegeln) und make backup-keys"
fi

if [[ -f "$BACKUP_DIR/homelab-root-ca.json" ]]; then
  echo "Spiele Root-CA aus $BACKUP_DIR ein ..."
  ensure_namespace cert-manager
  "${kubectl[@]}" apply -f "$BACKUP_DIR/homelab-root-ca.json"
else
  echo "Kein Root-CA-Backup gefunden – cert-manager erzeugt eine neue CA."
  echo "  -> danach: make trust-ca und make backup-keys"
fi
