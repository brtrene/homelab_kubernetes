# Homelab-Kubernetes – die wichtigsten Befehle. Übersicht: make help
#
# Variablen (überschreibbar, z.B. "make bootstrap CLUSTER=pi KUBECONTEXT=default"):
CLUSTER     ?= local
KUBECONTEXT ?= k3d-homelab
BACKUP_DIR  ?= $(HOME)/.config/homelab_kubernetes/$(CLUSTER)

export CLUSTER KUBECONTEXT BACKUP_DIR

KUBECTL := kubectl --context $(KUBECONTEXT)
# Argo CD wird beim Bootstrap mit derselben Chart-Version installiert, die es danach selbst verwaltet.
ARGOCD_CHART_VERSION := $(shell yq 'select(.spec.sources) | .spec.sources[] | select(.chart == "argo-cd") | .targetRevision' apps/argocd/application.yaml)

.DEFAULT_GOAL := help

.PHONY: help
help: ## Diese Übersicht anzeigen
	@awk 'BEGIN {FS = ":.*## "} /^[a-zA-Z_-]+:.*## / {printf "  \033[36m%-22s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

##@ Einrichten
.PHONY: tools
tools: ## Werkzeuge per Homebrew installieren (Brewfile)
	brew bundle

.PHONY: up
up: cluster bootstrap ## Cluster anlegen und alles per Argo CD ausrollen

.PHONY: cluster
cluster: ## k3d-Cluster auf dem Mac anlegen
	k3d cluster create --config k3d/cluster.yaml

.PHONY: bootstrap
bootstrap: restore-keys ## Argo CD installieren und die Root-Application anlegen
	helm upgrade --install argocd argo-cd \
		--repo https://argoproj.github.io/argo-helm --version $(ARGOCD_CHART_VERSION) \
		--kube-context $(KUBECONTEXT) --namespace argocd --create-namespace \
		--values apps/argocd/values.yaml --values clusters/$(CLUSTER)/values/argocd.yaml \
		--wait
	$(KUBECTL) apply -f clusters/$(CLUSTER)/root.yaml
	@printf "\nArgo CD synct jetzt alles aus Git. Fortschritt: make status\n"

.PHONY: down
down: backup-keys ## Schlüssel sichern und den k3d-Cluster löschen
	k3d cluster delete homelab

##@ Betrieb
.PHONY: status
status: ## Sync- und Health-Status aller Argo-CD-Applications
	$(KUBECTL) get applications -n argocd

.PHONY: passwords
passwords: ## Admin-Passwörter von Argo CD und Jenkins anzeigen
	@printf "Argo CD  https://argocd.localhost   admin / "
	@$(KUBECTL) -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
	@printf "Jenkins  https://jenkins.localhost  admin / "
	@$(KUBECTL) -n jenkins get secret jenkins-admin -o jsonpath='{.data.jenkins-admin-password}' | base64 -d; echo

.PHONY: validate
validate: ## Alle Manifeste und Helm-Charts lokal rendern (findet Tippfehler vor dem Push)
	scripts/validate.sh

##@ Secrets & Zertifikate
.PHONY: jenkins-admin-secret
jenkins-admin-secret: ## Neues Jenkins-Admin-Passwort erzeugen und als SealedSecret ablegen
	scripts/seal-jenkins-admin.sh

.PHONY: trust-ca
trust-ca: ## Der Homelab-CA im macOS-Schlüsselbund vertrauen (fragt nach deinem Passwort)
	scripts/trust-ca.sh

.PHONY: backup-keys
backup-keys: ## Sealed-Secrets-Schlüssel und Root-CA nach $(BACKUP_DIR) sichern
	scripts/backup-keys.sh

.PHONY: restore-keys
restore-keys: ## Gesicherte Schlüssel in den Cluster einspielen (Teil von bootstrap)
	scripts/restore-keys.sh
