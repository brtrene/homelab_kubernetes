#!/usr/bin/env bash
# Erzeugt ein zufälliges Jenkins-Admin-Passwort und verschlüsselt es mit dem öffentlichen
# Schlüssel des Sealed-Secrets-Controllers im Cluster. Das Ergebnis ist ungefährlich und
# gehört ins Git-Repo; entschlüsseln kann es nur der Controller in genau diesem Cluster.
#
# Eigenes Passwort statt Zufall: JENKINS_ADMIN_PASSWORD=... make jenkins-admin-secret
set -euo pipefail

: "${KUBECONTEXT:?}" "${CLUSTER:?}"
out="clusters/$CLUSTER/secrets/jenkins/jenkins-admin.sealedsecret.yaml"
password="${JENKINS_ADMIN_PASSWORD:-$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-24)}"

# 1. normales Secret nur lokal erzeugen (--dry-run, landet nie im Cluster oder auf der Platte)
# 2. per kubeseal verschlüsseln -> SealedSecret
kubectl create secret generic jenkins-admin --namespace jenkins \
  --from-literal=jenkins-admin-user=admin \
  --from-literal=jenkins-admin-password="$password" \
  --dry-run=client -o yaml \
  | kubeseal --context "$KUBECONTEXT" \
      --controller-namespace kube-system --controller-name sealed-secrets-controller \
      --format yaml > "$out"

echo "Geschrieben: $out"
echo "Jetzt committen und pushen – Argo CD rollt es aus. Passwort anzeigen: make passwords"
