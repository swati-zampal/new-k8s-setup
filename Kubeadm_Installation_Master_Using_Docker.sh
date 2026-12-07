#!/usr/bin/env bash
set -Eeuo pipefail

# Run ONLY on the control-plane (master) node, after the common script.
# Usage: sudo bash Kubeadm_Installation_Master_Using_Docker.sh

CRI_SOCKET="unix:///run/cri-dockerd.sock"
POD_CIDR="${POD_CIDR:-10.244.0.0/16}"
FLANNEL_MANIFEST_URL="${FLANNEL_MANIFEST_URL:-https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml}"

[[ "${EUID}" -eq 0 ]] || { echo "Run with sudo: sudo bash $0" >&2; exit 1; }
command -v kubeadm >/dev/null || { echo "kubeadm is not installed. Run the common script first." >&2; exit 1; }
systemctl is-active --quiet docker || { echo "Docker is not running." >&2; exit 1; }
systemctl is-active --quiet cri-docker.socket || { echo "cri-docker socket is not active." >&2; exit 1; }

if [[ -f /etc/kubernetes/admin.conf ]]; then
  echo "A Kubernetes control-plane configuration already exists at /etc/kubernetes/admin.conf."
  echo "If this is an intentional rebuild, reset the node manually with: kubeadm reset -f"
  exit 1
fi

echo "Initializing Kubernetes control plane..."
kubeadm init \
  --cri-socket "$CRI_SOCKET" \
  --pod-network-cidr "$POD_CIDR"

mkdir -p "$HOME/.kube"
cp -i /etc/kubernetes/admin.conf "$HOME/.kube/config"
chown "$(id -u):$(id -g)" "$HOME/.kube/config"

# Also configure kubeconfig for the invoking non-root user when called through sudo.
if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != root ]]; then
  USER_HOME="$(getent passwd "$SUDO_USER" | cut -d: -f6)"
  install -d -o "$SUDO_USER" -g "$(id -gn "$SUDO_USER")" "$USER_HOME/.kube"
  install -o "$SUDO_USER" -g "$(id -gn "$SUDO_USER")" -m 0600 /etc/kubernetes/admin.conf "$USER_HOME/.kube/config"
fi

echo "Installing Flannel CNI..."
echo "Flannel requires the pod network CIDR ${POD_CIDR}."
if [[ "${POD_CIDR}" != "10.244.0.0/16" ]]; then
  echo "WARNING: The official Flannel manifest defaults to 10.244.0.0/16."
  echo "For a custom POD_CIDR, download the manifest and update net-conf.json Network to match."
  exit 1
fi
kubectl apply -f "${FLANNEL_MANIFEST_URL}"

echo "Waiting briefly for control-plane components..."
sleep 10
kubectl get nodes -o wide || true

echo ""
echo "Worker join command (run on each worker; include the CRI socket option):"
kubeadm token create --print-join-command | sed "s#$# --cri-socket=${CRI_SOCKET}#"
echo ""
echo "Control-plane initialization command completed. Flannel pods may take a few minutes to become Ready."
