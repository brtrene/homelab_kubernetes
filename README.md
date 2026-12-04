# homelab_kubernetes

Ein Kubernetes-Homelab zum Lernen: **Jenkins hinter einem Reverse-Proxy (Traefik) mit HTTPS**,
komplett per **GitOps** mit Argo CD verwaltet. Läuft lokal auf dem Mac (k3d) und ist so gebaut,
dass es später ohne Umbau auf einen Raspberry Pi oder eine andere Linux-Maschine (k3s) umziehen kann.

| Dienst            | URL (Mac)                          | Login                          |
| ----------------- | ---------------------------------- | ------------------------------ |
| Jenkins           | https://jenkins.localhost          | `admin` / `make passwords`     |
| Argo CD           | https://argocd.localhost           | `admin` / `make passwords`     |
| Traefik-Dashboard | https://traefik.localhost/dashboard/ | – (nur lesend)               |

---

## Inhalt

1. [Schnellstart auf dem Mac](#1-schnellstart-auf-dem-mac)
2. [Architektur](#2-architektur)
3. [Repo-Struktur](#3-repo-struktur)
4. [Die Bausteine erklärt](#4-die-bausteine-erklärt)
5. [Arbeiten mit GitOps: der Änderungs-Workflow](#5-arbeiten-mit-gitops-der-änderungs-workflow)
6. [Schlüssel, Backups und Neuaufbau](#6-schlüssel-backups-und-neuaufbau)
7. [Umzug auf Raspberry Pi / Linux](#7-umzug-auf-raspberry-pi--linux)
8. [Nützliche Befehle & Fehlersuche](#8-nützliche-befehle--fehlersuche)
9. [Ideen für die nächsten Schritte](#9-ideen-für-die-nächsten-schritte)

---

## 1. Schnellstart auf dem Mac

Voraussetzung: Apple-Silicon- oder Intel-Mac mit [Homebrew](https://brew.sh), ca. 4 GB freier RAM.

```bash
make tools          # OrbStack, k3d, kubectl, helm, argocd, kubeseal, k9s, yq (siehe Brewfile)
open -a OrbStack    # einmal starten, damit Docker läuft
make up             # k3d-Cluster anlegen + Argo CD installieren + alles aus Git ausrollen
make status         # warten, bis alle Applications "Synced / Healthy" sind (ca. 3–5 Minuten)
make trust-ca       # der Homelab-CA im Schlüsselbund vertrauen (einmalig, fragt nach deinem Passwort)
make passwords      # Admin-Passwörter anzeigen
```

Danach https://jenkins.localhost öffnen. `*.localhost` zeigt auf macOS automatisch auf den eigenen
Rechner – kein Eintrag in `/etc/hosts` nötig.

`make help` zeigt alle Befehle. `make down` sichert die Schlüssel und löscht den Cluster.

---

## 2. Architektur

```mermaid
flowchart LR
    browser["Browser auf dem Mac"] -- "HTTPS :443<br/>(HTTP :80 → Redirect)" --> traefik

    subgraph cluster["k3s-Cluster (k3d auf dem Mac / nativ auf dem Pi)"]
        traefik["Traefik<br/>Reverse-Proxy + TLS"]
        traefik -- jenkins.localhost --> jenkins["Jenkins Controller<br/>(JCasC)"]
        traefik -- argocd.localhost --> argocd["Argo CD"]
        traefik -- traefik.localhost --> dash["Traefik Dashboard"]
        jenkins -- "startet pro Build" --> agent["Agent-Pod<br/>(wird danach gelöscht)"]
        certmanager["cert-manager<br/>+ Homelab-CA"] -. "Zertifikate" .-> traefik
        sealed["Sealed Secrets"] -. "Admin-Passwort" .-> jenkins
    end

    github[("GitHub<br/>dieses Repo")] -- "pull (alle 3 min)" --> argocd
    argocd -- "sync" --> cluster
    renovate["Renovate"] -- "PRs für Updates" --> github
```

**Der Weg einer Anfrage:** Der Browser ruft `https://jenkins.localhost` auf → Port 443 des Macs
wird von k3d in den Cluster weitergereicht → Traefik nimmt die Verbindung an, entschlüsselt TLS mit
dem Zertifikat von cert-manager, schaut auf den Hostnamen und leitet an den Kubernetes-Service von
Jenkins weiter.

**Der Weg einer Änderung:** Du änderst eine Datei im Repo → Pull Request → Merge nach `main` →
Argo CD bemerkt die Änderung und bringt den Cluster in genau diesen Zustand. Niemand führt
`kubectl apply` oder `helm upgrade` von Hand aus (außer einmal beim Bootstrap).

---

## 3. Repo-Struktur

```
.
├── Brewfile                    # Werkzeuge für den Mac
├── Makefile                    # alle wichtigen Befehle (make help)
├── renovate.json               # automatische Update-PRs
├── k3d/cluster.yaml            # Definition des lokalen Clusters
├── scripts/                    # Hilfsskripte für das Makefile
├── apps/                       # BASIS – gilt für jeden Cluster
│   ├── kustomization.yaml      #   Liste aller Applications + Reihenfolge
│   ├── argocd/                 #   application.yaml (Chart + Version) + values.yaml
│   ├── cert-manager/
│   ├── cert-manager-issuers/   #   eigene CA (keine Helm-Chart, sondern YAML)
│   ├── jenkins/
│   ├── sealed-secrets/
│   └── traefik/
└── clusters/                   # PRO CLUSTER – nur die Unterschiede
    └── local/                  #   der k3d-Cluster auf dem Mac
        ├── root.yaml           #     Einstiegspunkt für Argo CD (App-of-Apps)
        ├── kustomization.yaml  #     = apps/ + Patches, die values/ und secrets/ anhängen
        ├── values/             #     Hostnamen (*.localhost) usw.
        └── secrets/            #     SealedSecrets – nur in DIESEM Cluster entschlüsselbar
```

Die Idee: In `apps/` steht alles, was überall gleich ist (Chart-Versionen, Grundkonfiguration).
In `clusters/<name>/` steht nur, was sich pro Maschine unterscheidet. Für den Pi kommt später
`clusters/pi/` dazu – `apps/` bleibt unverändert.

---

## 4. Die Bausteine erklärt

### 4.1 k3s und k3d – der Cluster

**Was:** [k3s](https://k3s.io) ist eine schlanke, vollwertige Kubernetes-Distribution – ein einzelnes
Programm, das auch auf einem Raspberry Pi läuft. [k3d](https://k3d.io) startet k3s in
Docker-Containern, damit es auf dem Mac läuft (Docker liefert [OrbStack](https://orbstack.dev)).

**Warum so:** Auf dem Mac und auf dem Pi läuft *dieselbe* Kubernetes-Distribution in *derselben*
Version. Was lokal funktioniert, funktioniert dort auch.

**Details in [`k3d/cluster.yaml`](k3d/cluster.yaml):**
- ein Knoten (wie ein einzelner Pi), feste k3s-Version
- Ports 80/443 des Macs werden in den Cluster weitergereicht
- das in k3s eingebaute Traefik ist abgeschaltet (`--disable=traefik`) – wir installieren Traefik
  selbst über Argo CD, damit Version und Konfiguration im Repo stehen

k3s bringt außerdem mit: **local-path-provisioner** (PersistentVolumes als Ordner auf der Platte
des Knotens – dort liegt `JENKINS_HOME`), **ServiceLB** (macht `type: LoadBalancer`-Services auf
den Ports des Knotens erreichbar) und **metrics-server** (für `kubectl top`).

**Prüfen:** `kubectl get nodes -o wide`, `kubectl get pods -A`

### 4.2 Argo CD – GitOps

**Was:** [Argo CD](https://argo-cd.readthedocs.io) läuft im Cluster, liest dieses Git-Repo und sorgt
dafür, dass der Cluster genau dem Repo entspricht. Weicht etwas ab (jemand ändert per `kubectl`
etwas), stellt Argo CD den Soll-Zustand wieder her (`selfHeal`). Wird etwas aus dem Repo gelöscht,
löscht Argo CD es auch im Cluster (`prune`).

**Kernbegriff `Application`:** Eine Argo-CD-Ressource, die sagt „rolle *diese Quelle* in *diesen
Namespace* aus“. Unsere Applications kombinieren zwei Quellen (*multi-source*):

```yaml
sources:
  - repoURL: https://charts.jenkins.io     # 1. das offizielle Helm-Chart in fester Version
    chart: jenkins
    targetRevision: 5.14.8
    helm:
      valueFiles:
        - $values/apps/jenkins/values.yaml  # ... mit unseren Values aus Quelle 2
  - repoURL: https://github.com/brtrene/homelab_kubernetes.git
    targetRevision: main
    ref: values                             # 2. dieses Repo, ansprechbar als $values
```

**App-of-Apps:** Nur eine einzige Application legst du von Hand an: `root`
([`clusters/local/root.yaml`](clusters/local/root.yaml)). Sie zeigt auf `clusters/local/`, und dort
liegen per Kustomize alle anderen Applications. Neue Komponente = neue `application.yaml` in
`apps/` + Eintrag in [`apps/kustomization.yaml`](apps/kustomization.yaml).

**Sync-Waves:** Manche Dinge brauchen andere (Traefiks Dashboard-Zertifikat braucht cert-manager).
Die Annotation `argocd.argoproj.io/sync-wave` legt die Reihenfolge fest – niedrige Zahlen zuerst.
Damit Argo CD wirklich wartet, bis eine Wave *gesund* ist, braucht es den kleinen Lua-Health-Check
in [`apps/argocd/values.yaml`](apps/argocd/values.yaml).

**Selbstverwaltung:** `make bootstrap` installiert Argo CD einmal per Helm. Danach verwaltet die
Application `argocd` Argo CD selbst – ein Update ist einfach eine neue Chart-Version in
[`apps/argocd/application.yaml`](apps/argocd/application.yaml).

**Prüfen:** UI unter https://argocd.localhost, oder `make status`, oder
`argocd login argocd.localhost --grpc-web` und `argocd app list`.

### 4.3 Traefik – der Reverse-Proxy

**Was:** [Traefik](https://doc.traefik.io/traefik/) ist der *Ingress-Controller*: der einzige
Dienst, der von außen erreichbar ist. Er nimmt alle Anfragen auf Port 80/443 an und verteilt sie
anhand des Hostnamens an die richtigen Services.

**Wie Routen entstehen:** Andere Apps legen eine Kubernetes-Ressource `Ingress` an (bei Jenkins und
Argo CD erzeugt das Helm-Chart sie). Traefik beobachtet alle Ingresses und baut daraus seine Routen.
Ein Ingress sagt im Kern: „Host `jenkins.localhost` → Service `jenkins` Port 8080, TLS-Zertifikat
aus Secret `jenkins-tls`“.

**Konfiguration ([`apps/traefik/values.yaml`](apps/traefik/values.yaml)):**
- Traefik ist die Standard-IngressClass
- alles auf Port 80 wird per 301 auf HTTPS umgeleitet
- das Dashboard ist über eine Traefik-eigene `IngressRoute` erreichbar (nur lesend, **ohne
  Login** – deshalb nie ins Internet freigeben)

**Hinweis:** Das früher verbreitete *ingress-nginx* wurde im März 2026 eingestellt – Traefik ist
eine der empfohlenen Alternativen. Wer tiefer einsteigen will, kann später auf die
[Gateway API](https://gateway-api.sigs.k8s.io/) umsteigen, die Traefik ebenfalls unterstützt.

**Prüfen:** Dashboard → *HTTP Routers*; `kubectl get ingress -A`;
`curl -I http://jenkins.localhost` (→ 301 auf https)

### 4.4 cert-manager und die Homelab-CA – HTTPS

**Was:** [cert-manager](https://cert-manager.io) stellt TLS-Zertifikate aus und erneuert sie
automatisch, bevor sie ablaufen.

**Woher kommen die Zertifikate?** Für `*.localhost` oder `*.home.arpa` gibt es kein Let's Encrypt –
diese Namen sind nicht öffentlich. Deshalb hat das Homelab eine **eigene Zertifizierungsstelle**
([`apps/cert-manager-issuers/manifests/`](apps/cert-manager-issuers/manifests/)):

1. `ClusterIssuer selfsigned` erzeugt …
2. … das Root-Zertifikat `homelab-root-ca` (10 Jahre gültig), mit dem …
3. … der `ClusterIssuer homelab-ca` alle weiteren Zertifikate signiert.

Jedes Ingress mit der Annotation `cert-manager.io/cluster-issuer: homelab-ca` bekommt automatisch
ein passendes Zertifikat. Dein Mac vertraut nach `make trust-ca` der Root-CA – und damit allen
Zertifikaten, die sie ausstellt.

**Prüfen:** `kubectl get certificates -A` (alle `READY = True`);
`openssl s_client -connect localhost:443 -servername jenkins.localhost </dev/null | openssl x509 -noout -issuer -subject`

### 4.5 Sealed Secrets – Geheimnisse im öffentlichen Repo

**Problem:** GitOps heißt „alles steht im Repo“ – aber dieses Repo ist öffentlich, und
Kubernetes-Secrets sind nur Base64-kodiert, nicht verschlüsselt.

**Lösung:** [Sealed Secrets](https://github.com/bitnami/sealed-secrets). Der Controller im Cluster
hat ein Schlüsselpaar. Mit dem öffentlichen Schlüssel verschlüsselt `kubeseal` ein Secret zu einem
`SealedSecret` – das darf ins Repo. Nur der Controller kann es wieder entschlüsseln und legt daraus
ein normales `Secret` an.

```bash
make jenkins-admin-secret   # neues Passwort -> clusters/local/secrets/jenkins/jenkins-admin.sealedsecret.yaml
git add ... && git commit && git push   # Argo CD rollt es aus
```

Das Klartext-Passwort berührt dabei nie die Festplatte. Für eigene Secrets funktioniert es genauso:
`kubectl create secret ... --dry-run=client -o yaml | kubeseal --format yaml > datei.yaml`.

**Wichtig:** Ein SealedSecret ist an den Schlüssel *eines* Clusters gebunden – siehe
[Abschnitt 6](#6-schlüssel-backups-und-neuaufbau).

### 4.6 Jenkins

**Installation:** Offizielles [Helm-Chart](https://github.com/jenkinsci/helm-charts), Werte in
[`apps/jenkins/values.yaml`](apps/jenkins/values.yaml). Jenkins läuft als StatefulSet mit einem
PersistentVolume für `JENKINS_HOME` (Jobs, Build-Historie).

**Configuration as Code (JCasC):** Statt in *Jenkins verwalten* zu klicken, steht die Konfiguration
als YAML unter `controller.JCasC` in den Values. Das Chart erzeugt bereits:
- den Login (lokaler `admin`-User, Passwort aus dem SealedSecret)
- die Berechtigungen (angemeldete Benutzer dürfen alles, anonym nichts)
- die *Kubernetes-Cloud* für die Build-Agents
- die Jenkins-URL `https://jenkins.localhost/` (wichtig hinter einem Reverse-Proxy)

Eigene Ergänzungen kommen unter `controller.JCasC.configScripts` – als Beispiel ist dort eine
Systemnachricht hinterlegt. Ein Sidecar lädt Änderungen ohne Neustart nach.

**Plugins:** Das Chart bringt eine gepinnte Grundausstattung mit (`kubernetes`,
`workflow-aggregator`, `git`, `configuration-as-code`). Eigene Plugins unter
`controller.additionalPlugins` im Format `name:version` ergänzen; `overwritePlugins: true` sorgt
dafür, dass bei jedem Start genau die deklarierten Plugins installiert sind.

**Build-Agents als Pods:** Der Controller selbst führt keine Builds aus (`numExecutors: 0`). Für
jeden Build startet das Kubernetes-Plugin einen eigenen Pod, der danach wieder gelöscht wird –
saubere Umgebung pro Build, keine Dauer-Agents. Beispiel-Pipeline:

```groovy
pipeline {
  agent { label 'jenkins-agent' }
  stages {
    stage('Hallo') {
      steps {
        sh 'echo "Hallo aus Pod $(hostname) auf $(uname -m)"'
      }
    }
  }
}
```

Eigene Pod-Vorlagen (z.B. mit einem `node`- oder `maven`-Container) sind direkt im Jenkinsfile
möglich, siehe [Kubernetes-Plugin](https://plugins.jenkins.io/kubernetes/).
Höchstens 3 Agent-Pods laufen gleichzeitig (`agent.containerCap`).

**Prüfen:** In einem zweiten Terminal `kubectl get pods -n jenkins -w` laufen lassen und einen Build
starten – ein Pod `default-xxxxx` erscheint und verschwindet wieder.

### 4.7 Renovate – Updates

Alle Versionen sind fest gepinnt (Charts, k3s, Plugins), damit der Cluster reproduzierbar ist.
[Renovate](https://docs.renovatebot.com) prüft regelmäßig auf neue Versionen und öffnet dafür Pull
Requests. Du liest die Release Notes, mergst – und Argo CD rollt das Update aus.

Konfiguration: [`renovate.json`](renovate.json). **Einmalig nötig:** die
[Renovate-GitHub-App](https://github.com/apps/renovate) für dieses Repo installieren. Renovate
öffnet dann zuerst einen „Configure Renovate“-PR und danach ein *Dependency Dashboard*-Issue.

---

## 5. Arbeiten mit GitOps: der Änderungs-Workflow

Beispiel: Jenkins mehr Arbeitsspeicher geben.

```bash
git switch -c jenkins-mehr-ram
# apps/jenkins/values.yaml: controller.resources.limits.memory: 3Gi
make validate                 # rendert alles lokal – Tippfehler fallen hier auf
git commit -am "Jenkins: 3 GiB RAM" && git push -u origin HEAD
gh pr create --fill           # PR öffnen, prüfen, mergen
```

Nach dem Merge synct Argo CD innerhalb von ~3 Minuten (sofort: in der UI auf *Refresh* klicken).
Im Argo-CD-UI siehst du vorher unter *App Diff* genau, was sich ändern wird.

**Was du *nicht* tun solltest:** Ressourcen mit `kubectl edit/apply` ändern – Argo CD setzt sie
sofort zurück (`selfHeal`). Zum Ausprobieren kannst du bei einer Application in der UI *Auto-Sync*
kurz abschalten.

---

## 6. Schlüssel, Backups und Neuaufbau

Zwei Dinge kann ein frischer Cluster nicht aus Git wiederherstellen, weil sie private Schlüssel
sind:

| Was | Warum wichtig |
| --- | --- |
| Sealed-Secrets-Schlüssel | ohne ihn lassen sich die SealedSecrets im Repo nicht mehr entschlüsseln |
| Root-CA (`homelab-root-ca`) | ohne sie entsteht eine neue CA, der du erneut vertrauen müsstest |

`make backup-keys` sichert beide nach `~/.config/homelab_kubernetes/<cluster>/` – **außerhalb des
Repos**, mit Rechten nur für dich. `make down` macht das automatisch vor dem Löschen, und
`make bootstrap` spielt vorhandene Backups automatisch wieder ein. Damit ist ein kompletter
Neuaufbau `make down && make up` – inklusive gleicher Passwörter und Zertifikate.

> Der Sealed-Secrets-Controller erzeugt alle 30 Tage zusätzlich einen neuen Schlüssel (alte bleiben
> gültig). Ab und zu `make backup-keys` ausführen schadet daher nicht. Bewahre zusätzlich eine
> Kopie des Backup-Ordners an einem sicheren Ort auf (z.B. im Passwort-Manager).

Jenkins-Daten (Jobs, Build-Historie) liegen im PersistentVolume des Clusters und gehen bei
`make down` verloren. Was dauerhaft sein soll, gehört deshalb als Code ins Repo (JCasC, Jenkinsfiles).

---

## 7. Umzug auf Raspberry Pi / Linux

### Voraussetzungen

- 64-Bit-Linux (Raspberry Pi OS Lite 64-bit, Ubuntu Server, Debian …) – alle verwendeten Images
  gibt es für `arm64` und `amd64`
- **RAM:** Das komplette Setup braucht im Leerlauf ca. 2,5 GB (inkl. k3s selbst). 4 GB reichen
  knapp, **8 GB sind empfehlenswert**, sobald mehrere Builds parallel laufen.
- Beim Pi möglichst eine SSD statt SD-Karte (Jenkins und k3s schreiben viel)
- feste IP-Adresse im Heimnetz (DHCP-Reservierung im Router)

### Schritt 1: k3s auf dem Pi installieren

```bash
# auf dem Pi – Version passend zu k3d/cluster.yaml (dort "-k3s1", hier "+k3s1")
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION=v1.36.4+k3s1 sh -s - --disable=traefik
sudo k3s kubectl get nodes
```

Startet k3s auf einem Raspberry Pi nicht, fehlen meist die Memory-cgroups:
`cgroup_memory=1 cgroup_enable=memory` ans Ende der (einzigen) Zeile in
`/boot/firmware/cmdline.txt` anhängen und neu starten.

### Schritt 2: Vom Mac aus auf den Pi zugreifen

```bash
# auf dem Mac – PI_IP anpassen
ssh pi@PI_IP sudo cat /etc/rancher/k3s/k3s.yaml > ~/.kube/pi.yaml
sed -i '' -e "s/127.0.0.1/PI_IP/" -e "s/: default/: pi/g" ~/.kube/pi.yaml
KUBECONFIG=~/.kube/config:~/.kube/pi.yaml kubectl config view --flatten > /tmp/kc && mv /tmp/kc ~/.kube/config
kubectl --context pi get nodes
```

### Schritt 3: Cluster `pi` im Repo anlegen

```bash
cp -R clusters/local clusters/pi
rm clusters/pi/secrets/jenkins/jenkins-admin.sealedsecret.yaml   # gehört zum Mac-Cluster
# überall in clusters/pi/: "clusters/local" -> "clusters/pi" und "localhost" -> "home.arpa"
grep -rl . clusters/pi | xargs sed -i '' -e 's#clusters/local#clusters/pi#g' -e 's#\.localhost#.home.arpa#g'
```

Danach in `clusters/pi/kustomization.yaml` den Kommentar anpassen und bei Bedarf in
`clusters/pi/values/` Ressourcen für den Pi überschreiben.

### Schritt 4: DNS im Heimnetz

`jenkins.home.arpa`, `argocd.home.arpa` und `traefik.home.arpa` müssen auf die IP des Pi zeigen.
`.home.arpa` ist die offiziell für Heimnetze reservierte Domain (RFC 8375). Möglichkeiten:
- im Router (z.B. FRITZ!Box: lokale DNS-Einträge) oder in Pi-hole/AdGuard Home ein Eintrag
  `*.home.arpa → PI_IP`
- notfalls auf jedem Gerät in `/etc/hosts`

### Schritt 5: Bootstrap

```bash
make bootstrap CLUSTER=pi KUBECONTEXT=pi          # Argo CD + Root-Application "clusters/pi"
make status CLUSTER=pi KUBECONTEXT=pi             # warten, bis Sealed Secrets läuft
make jenkins-admin-secret CLUSTER=pi KUBECONTEXT=pi
git add clusters/pi && git commit -m "Cluster pi" && git push   # per PR nach main
make trust-ca CLUSTER=pi KUBECONTEXT=pi
make backup-keys CLUSTER=pi KUBECONTEXT=pi
```

Der Pi hat eine eigene CA und eigene Sealed-Secrets-Schlüssel – deshalb wird das Passwort für ihn
neu versiegelt, und im Schlüsselbund gibt es dann eine zweite „Homelab Root CA“.

---

## 8. Nützliche Befehle & Fehlersuche

```bash
k9s                                        # Terminal-UI: ":apps" für Argo CD, ":pods", "l" für Logs
make status                                # Übersicht aller Applications
kubectl get pods -A                        # läuft alles?
kubectl describe pod -n jenkins jenkins-0  # warum startet ein Pod nicht? -> "Events" unten
kubectl logs -n jenkins jenkins-0 -c jenkins
kubectl get application jenkins -n argocd -o jsonpath='{.status.conditions}'   # Sync-Fehler
kubectl get certificates -A                # Zertifikate bereit?
kubectl top pods -A                        # RAM/CPU-Verbrauch
```

| Symptom | Ursache / Lösung |
| --- | --- |
| Browser warnt vor Zertifikat | `make trust-ca` noch nicht ausgeführt, oder Cluster ohne CA-Backup neu aufgebaut → erneut `make trust-ca` (alte CA in der Schlüsselbundverwaltung löschen) |
| Application `Unknown` / `ComparisonError` | Argo CD kann nicht rendern – meist ein Tippfehler. `make validate` lokal ausführen |
| Änderung wird nicht ausgerollt | Ist sie auf `main` gepusht? Argo CD fragt nur alle ~3 min ab → in der UI *Refresh* |
| Jenkins-Pod `CreateContainerConfigError` | Secret `jenkins-admin` fehlt – SealedSecret lässt sich nicht entschlüsseln (falscher Cluster-Schlüssel) → `make jenkins-admin-secret` und pushen |
| Port 80/443 belegt beim `make cluster` | ein anderer lokaler Webserver läuft; beenden oder Ports in `k3d/cluster.yaml` ändern |
| Build hängt bei „Waiting for next available executor“ | Agent-Pod startet nicht: `kubectl get pods -n jenkins` und `kubectl describe pod ...` |

---

## 9. Ideen für die nächsten Schritte

- **Erster echter Job:** Ein eigenes Repo mit `Jenkinsfile` und einem *Multibranch Pipeline*-Job,
  angelegt per JCasC + [Job DSL](https://plugins.jenkins.io/job-dsl/)
- **Container-Images bauen** in Pipelines (z.B. mit BuildKit rootless oder Kaniko)
- **Monitoring:** kube-prometheus-stack + Grafana als weitere Application
- **Login mit SSO:** Jenkins und Argo CD an einen gemeinsamen Identity-Provider anbinden
- **Gateway API** statt Ingress ausprobieren
