#!/usr/bin/env bash
# Exportiert das öffentliche Root-CA-Zertifikat aus dem Cluster und markiert es im
# macOS-Login-Schlüsselbund als vertrauenswürdig. Danach zeigen Safari/Chrome für
# https://*.localhost keine Zertifikatswarnung mehr an.
# Rückgängig: Schlüsselbundverwaltung öffnen -> "Homelab Root CA" löschen.
set -euo pipefail

: "${KUBECONTEXT:?}" "${BACKUP_DIR:?}"
mkdir -p "$BACKUP_DIR"
crt="$BACKUP_DIR/homelab-root-ca.crt"

kubectl --context "$KUBECONTEXT" get secret -n cert-manager homelab-root-ca \
  -o jsonpath='{.data.ca\.crt}' | base64 -d > "$crt"

echo "Root-CA exportiert nach $crt:"
openssl x509 -in "$crt" -noout -subject -enddate -fingerprint -sha256

echo "Füge die CA dem Login-Schlüsselbund hinzu (macOS fragt nach deinem Passwort) ..."
security add-trusted-cert -r trustRoot -k "$HOME/Library/Keychains/login.keychain-db" "$crt"
echo "Fertig. Browser ggf. neu starten. Firefox: about:config -> security.enterprise_roots.enabled = true"
