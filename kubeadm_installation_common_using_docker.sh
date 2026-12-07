#!/usr/bin/env bash
set -Eeuo pipefail

# Run on BOTH control-plane and worker nodes.
# Usage: sudo bash kubeadm_installation_common_using_docker.sh
# Optional: K8S_MINOR_VERSION=v1.34 sudo -E bash ...

K8S_MINOR_VERSION="${K8S_MINOR_VERSION:-v1.37}"
CRI_SOCKET="unix:///run/cri-dockerd.sock"

log() { echo -e "\n[INFO] $*"; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

[[ "${EUID}" -eq 0 ]] || fail "Run this script with sudo: sudo bash $0"
[[ -r /etc/os-release ]] || fail "Cannot identify operating system."
. /etc/os-release
[[ "${ID:-}" == "ubuntu" ]] || fail "This script is written for Ubuntu. Detected: ${ID:-unknown}"

log "Disabling swap (also commenting swap entries in /etc/fstab)..."
swapoff -a
sed -ri '/\sswap\s/s/^#?/#/' /etc/fstab

log "Loading required kernel modules..."
cat >/etc/modules-load.d/k8s.conf <<'MODULES'
overlay
br_netfilter
MODULES
modprobe overlay
modprobe br_netfilter

log "Applying Kubernetes networking sysctl settings..."
cat >/etc/sysctl.d/k8s.conf <<'SYSCTL'
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
SYSCTL
sysctl --system

log "Installing Docker Engine from Docker's official Ubuntu repository..."
apt-get update
apt-get install -y ca-certificates curl gpg
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
ARCH="$(dpkg --print-architecture)"
CODENAME="${UBUNTU_CODENAME:-$VERSION_CODENAME}"
cat >/etc/apt/sources.list.d/docker.sources <<EOF_DOCKER
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: ${CODENAME}
Components: stable
Architectures: ${ARCH}
Signed-By: /etc/apt/keyrings/docker.asc
EOF_DOCKER
apt-get update
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker

log "Configuring Docker to use systemd cgroups..."
install -d -m 0755 /etc/docker
if [[ -f /etc/docker/daemon.json ]]; then
  cp /etc/docker/daemon.json "/etc/docker/daemon.json.backup.$(date +%s)"
fi
cat >/etc/docker/daemon.json <<'DOCKERCFG'
{
  "exec-opts": ["native.cgroupdriver=systemd"],
  "log-driver": "json-file",
  "log-opts": {"max-size": "100m", "max-file": "3"},
  "storage-driver": "overlay2"
}
DOCKERCFG
systemctl restart docker

log "Installing cri-dockerd (Docker's CRI adapter)..."
apt-get install -y jq
case "$ARCH" in
  amd64) CRI_ARCH="amd64" ;;
  arm64) CRI_ARCH="arm64" ;;
  *) fail "Unsupported architecture for this script: $ARCH" ;;
esac

log "Installing standard CNI plugins (required by Flannel, including portmap)..."
CNI_RELEASE_JSON="$(curl -fsSL https://api.github.com/repos/containernetworking/plugins/releases/latest)"
CNI_TAG="$(printf '%s' "$CNI_RELEASE_JSON" | jq -r '.tag_name')"
[[ -n "$CNI_TAG" && "$CNI_TAG" != "null" ]] || fail "Could not determine latest CNI plugins release."
CNI_TARBALL_URL="$(printf '%s' "$CNI_RELEASE_JSON" | jq -r --arg suffix "cni-plugins-linux-${CRI_ARCH}-${CNI_TAG}.tgz" '[.assets[].browser_download_url | select(endswith($suffix))][0] // empty')"
[[ -n "$CNI_TARBALL_URL" ]] || fail "Could not find CNI plugins archive for ${CRI_ARCH} (${CNI_TAG})."
install -d -m 0755 /opt/cni/bin
curl -fsSL "$CNI_TARBALL_URL" -o /tmp/cni-plugins.tgz
tar -xzf /tmp/cni-plugins.tgz -C /opt/cni/bin
rm -f /tmp/cni-plugins.tgz

RELEASE_JSON="$(curl -fsSL https://api.github.com/repos/Mirantis/cri-dockerd/releases/latest)"
TAG="$(printf '%s' "$RELEASE_JSON" | jq -r '.tag_name')"
[[ -n "$TAG" && "$TAG" != "null" ]] || fail "Could not determine latest cri-dockerd release."
TARBALL_URL="$(printf '%s' "$RELEASE_JSON" | jq -r --arg suffix ".${CRI_ARCH}.tgz" '[.assets[].browser_download_url | select(endswith($suffix))][0] // empty')"
[[ -n "$TARBALL_URL" ]] || fail "No cri-dockerd tarball found for architecture ${CRI_ARCH} in release ${TAG}."
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
curl -fsSL "$TARBALL_URL" -o "$TMP_DIR/cri-dockerd.tgz"
tar -xzf "$TMP_DIR/cri-dockerd.tgz" -C "$TMP_DIR"
CRI_BIN="$(find "$TMP_DIR" -type f -name cri-dockerd -print -quit)"
[[ -n "$CRI_BIN" ]] || fail "cri-dockerd binary was not found in release archive."
install -o root -g root -m 0755 "$CRI_BIN" /usr/bin/cri-dockerd
curl -fsSL "https://raw.githubusercontent.com/Mirantis/cri-dockerd/${TAG}/packaging/systemd/cri-docker.service" -o /etc/systemd/system/cri-docker.service
curl -fsSL "https://raw.githubusercontent.com/Mirantis/cri-dockerd/${TAG}/packaging/systemd/cri-docker.socket" -o /etc/systemd/system/cri-docker.socket
systemctl daemon-reload
systemctl enable --now cri-docker.socket
systemctl enable cri-docker.service

log "Installing kubelet, kubeadm and kubectl from Kubernetes ${K8S_MINOR_VERSION} repository..."
apt-get install -y apt-transport-https
install -m 0755 -d /etc/apt/keyrings
curl -fsSL "https://pkgs.k8s.io/core:/stable:/${K8S_MINOR_VERSION}/deb/Release.key" | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
chmod 0644 /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/${K8S_MINOR_VERSION}/deb/ /" >/etc/apt/sources.list.d/kubernetes.list
apt-get update
apt-get install -y kubelet kubeadm kubectl
apt-mark hold kubelet kubeadm kubectl
systemctl enable --now kubelet

log "Verifying runtime and Kubernetes tools..."
docker --version
cri-dockerd --version || true
systemctl --no-pager --full status docker | sed -n '1,8p'
systemctl --no-pager --full status cri-docker.socket | sed -n '1,8p'
kubeadm version -o short
kubectl version --client

echo ""
echo "Common setup completed successfully."
echo "CRI socket: ${CRI_SOCKET}"
echo "Next: run the MASTER script on the control-plane node, then the WORKER script on each worker."
