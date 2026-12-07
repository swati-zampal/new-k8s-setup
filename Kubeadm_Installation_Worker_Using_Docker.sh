#!/usr/bin/env bash
set -Eeuo pipefail

# Run on EACH worker after the common script.
# Pass the join command details as arguments, without sudo/kubeadm at the start:
# sudo bash Kubeadm_Installation_Worker_Using_Docker.sh <control-plane-ip>:6443 --token ... --discovery-token-ca-cert-hash sha256:...

CRI_SOCKET="unix:///run/cri-dockerd.sock"

[[ "${EUID}" -eq 0 ]] || { echo "Run with sudo: sudo bash $0 ..." >&2; exit 1; }
if [[ "$#" -eq 0 ]]; then
  echo "Usage: sudo bash $0 <control-plane-ip>:6443 --token <token> --discovery-token-ca-cert-hash sha256:<hash>"
  echo "Get the join details by running on the control-plane node: sudo kubeadm token create --print-join-command"
  exit 2
fi

systemctl is-active --quiet docker || { echo "Docker is not running. Run the common script first." >&2; exit 1; }
systemctl is-active --quiet cri-docker.socket || { echo "cri-docker socket is not active. Run the common script first." >&2; exit 1; }

if [[ -f /etc/kubernetes/kubelet.conf ]]; then
  echo "This node appears to have already joined a cluster. If rebuilding, run 'kubeadm reset -f' first."
  exit 1
fi

# Prevent duplicate --cri-socket if the user copied the full command including it.
ARGS=("$@")
for arg in "${ARGS[@]}"; do
  if [[ "$arg" == --cri-socket* ]]; then
    echo "Do not pass --cri-socket; this script sets it automatically." >&2
    exit 2
  fi
done

echo "Joining the Kubernetes cluster using Docker via cri-dockerd..."
kubeadm join "${ARGS[@]}" --cri-socket "$CRI_SOCKET"
echo "Worker join command completed. Check node status from the control-plane using: kubectl get nodes -o wide"
