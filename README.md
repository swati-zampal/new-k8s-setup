# Kubernetes Cluster Setup with Kubeadm, Docker, cri-dockerd and Flannel

This repository contains three Bash scripts to install a Kubernetes cluster on **Ubuntu** using:

- **Docker Engine** as the container engine
- **cri-dockerd** as the Kubernetes Container Runtime Interface (CRI) adapter for Docker
- **kubeadm**, **kubelet** and **kubectl** for Kubernetes cluster management
- **Flannel** as the Pod network (CNI)

> **Important:** Kubernetes kubeadm does not use Docker Engine directly as its CRI runtime. The `cri-dockerd` adapter is required. These scripts explicitly configure kubeadm to use `unix:///run/cri-dockerd.sock`.

## Repository files

| File | Run on | Purpose |
|---|---|---|
| `kubeadm_installation_common_using_docker.sh` | Control-plane and every worker | Installs Docker, cri-dockerd, CNI plugins and Kubernetes packages; configures the host |
| `Kubeadm_Installation_Master_Using_Docker.sh` | Control-plane only | Initializes the cluster, configures kubectl, installs Flannel and prints the worker join command |
| `Kubeadm_Installation_Worker_Using_Docker.sh` | Each worker | Joins a worker to the control-plane using the Docker CRI socket |

## Architecture

```text
                    Kubernetes Control Plane
                    kubeadm / kubelet / kubectl
                              |
                         cri-dockerd
                              |
                         Docker Engine
                              |
                    Flannel Pod Networking
                              |
                    ---------------------
                    |                   |
                 Worker 1            Worker 2
                 kubelet             kubelet
                    |                   |
                cri-dockerd         cri-dockerd
                    |                   |
                 Docker              Docker
```

## Prerequisites

1. Ubuntu machines for the control-plane and worker nodes. The common script checks that the OS is Ubuntu.
2. One control-plane node and one or more worker nodes.
3. Sudo/root access on every node.
4. Internet access to download packages and release assets.
5. Unique hostname, MAC address and product UUID for each node.
6. Working connectivity between all nodes.
7. Disable swap; the common script runs `swapoff -a` and comments swap entries in `/etc/fstab`.
8. Ensure required Kubernetes network traffic is permitted by the host firewall and any cloud security groups.

### Network ports

At minimum, allow the following between the relevant nodes. Restrict source ranges to your cluster network rather than exposing these ports to the public internet.

| Port / protocol | Direction / purpose |
|---|---|
| TCP 6443 | Worker and admin clients to the control-plane API server |
| TCP 2379-2380 | Control-plane etcd communication (for stacked etcd) |
| TCP 10250 | Kubelet API, between control-plane and nodes as required |
| TCP 10257 | Controller manager, control-plane internal |
| TCP 10259 | Scheduler, control-plane internal |
| UDP 8472 | Flannel VXLAN between nodes |

The exact firewall rules depend on the cluster topology and environment. Do not expose the etcd or control-plane component ports publicly.

## Installation

### Step 1: Copy the scripts to the nodes

Copy all three scripts to the control-plane and worker machines, or copy only the common script to workers and the common + master scripts to the control-plane.

Make the scripts executable:

```bash
chmod +x *.sh
```

### Step 2: Run the common installation script on every node

Run this on the **control-plane and every worker**:

```bash
sudo bash kubeadm_installation_common_using_docker.sh
```

The common script:

- Disables swap and comments swap entries in `/etc/fstab`.
- Loads `overlay` and `br_netfilter`.
- Applies Kubernetes networking sysctl settings, including IP forwarding.
- Installs Docker Engine and configures the `systemd` cgroup driver.
- Installs standard CNI plugins.
- Installs and enables `cri-dockerd`.
- Installs `kubelet`, `kubeadm` and `kubectl`.

The Kubernetes package repository minor version is set in the script:

```bash
K8S_MINOR_VERSION="${K8S_MINOR_VERSION:-v1.37}"
```

To select another Kubernetes minor-version repository, edit this value in the script on **all nodes** so that the Kubernetes components use the same minor version. Check the Kubernetes version support and compatibility before changing it.

Verify the runtime services:

```bash
systemctl is-active docker
systemctl is-active cri-docker.socket
```

Verify the CRI endpoint:

```bash
ls -l /run/cri-dockerd.sock
```

Optional CRI check (install `crictl` separately if it is not present):

```bash
sudo crictl --runtime-endpoint unix:///run/cri-dockerd.sock info
```

### Step 3: Initialize the control-plane

Run this **only on the control-plane node**, after the common script has completed:

```bash
sudo bash Kubeadm_Installation_Master_Using_Docker.sh
```

The master script:

1. Runs `kubeadm init` using `unix:///run/cri-dockerd.sock`.
2. Sets the Pod network CIDR to `10.244.0.0/16`.
3. Configures the local kubeconfig.
4. Installs Flannel.
5. Prints a worker join command with the Docker CRI socket option appended.

Check the control-plane:

```bash
kubectl get nodes -o wide
kubectl get pods -A
```

The control-plane may show `NotReady` briefly while Flannel and other system Pods start. Wait a few minutes and check again.

### Step 4: Join each worker node

On the control-plane, generate a fresh join command if needed:

```bash
sudo kubeadm token create --print-join-command
```

The master script prints a command similar to:

```bash
kubeadm join <CONTROL_PLANE_IP>:6443 \
  --token <TOKEN> \
  --discovery-token-ca-cert-hash sha256:<HASH> \
  --cri-socket=unix:///run/cri-dockerd.sock
```

On each worker, run the worker script. Pass the join command arguments **without** the leading `sudo kubeadm join` and **without** the `--cri-socket` option, because the worker script adds the Docker CRI socket automatically:

```bash
sudo bash Kubeadm_Installation_Worker_Using_Docker.sh \
  <CONTROL_PLANE_IP>:6443 \
  --token <TOKEN> \
  --discovery-token-ca-cert-hash sha256:<HASH>
```

Replace the placeholders with the real values from the control-plane output. Do not type the angle brackets.

Repeat this step on every worker.

### Step 5: Verify the cluster

Run on the control-plane:

```bash
kubectl get nodes -o wide
kubectl get pods -A
kubectl get pods -n kube-flannel
```

Wait until all nodes show `Ready` and the system/network Pods are running.

## Common troubleshooting

### 1. `found multiple CRI endpoints on the host`

Kubeadm has detected more than one runtime socket, for example containerd and cri-dockerd.

For this Docker-based setup, the selected socket is:

```text
unix:///run/cri-dockerd.sock
```

The master and worker scripts already pass this socket. If running `kubeadm join` manually, append:

```bash
--cri-socket unix:///run/cri-dockerd.sock
```

Check the service and socket:

```bash
systemctl status docker
systemctl status cri-docker.socket
ls -l /run/cri-dockerd.sock
```

### 2. Docker or cri-dockerd is not active

```bash
sudo systemctl enable --now docker
sudo systemctl enable --now cri-docker.socket
sudo systemctl status docker
sudo systemctl status cri-docker.socket
```

Inspect logs if a service fails:

```bash
sudo journalctl -u docker -xe --no-pager
sudo journalctl -u cri-docker -xe --no-pager
```

### 3. Node remains `NotReady`

Check Flannel and system Pods:

```bash
kubectl get pods -A -o wide
kubectl describe node <NODE_NAME>
kubectl -n kube-flannel get pods
```

Check that the nodes can communicate over UDP 8472 and that the Flannel Pod CIDR matches the cluster Pod CIDR (`10.244.0.0/16`).

### 4. kubeadm reports that the node is already initialized or joined

Do not reset a node that is part of a working cluster. For a disposable lab node that you intentionally want to rebuild, reset it first:

```bash
sudo kubeadm reset -f --cri-socket unix:///run/cri-dockerd.sock
```

Then inspect and clean up any old CNI configuration only if you are intentionally rebuilding the lab node. A reset is disruptive and does not automatically remove every old network configuration or user data.

## Configuration summary

| Setting | Value used by these scripts |
|---|---|
| Container engine | Docker Engine |
| CRI adapter | cri-dockerd |
| CRI socket | `/run/cri-dockerd.sock` |
| Kubernetes repository minor version default | `v1.37` |
| CNI | Flannel |
| Pod network CIDR | `10.244.0.0/16` |
| Operating system checked by common script | Ubuntu |

## Important notes

- Run the common script on every node before running the master or worker script.
- Use the same Kubernetes minor-version repository setting on all nodes.
- Use the exact join token and CA hash generated by your own control-plane.
- Treat join tokens as credentials. Do not publish them in GitHub, screenshots or public messages. If a token is exposed, delete it and generate a new one.
- These scripts are intended for a fresh lab installation. Review them before using them on production machines.
- The scripts use upstream latest-release URLs for cri-dockerd, CNI plugins and Flannel. For repeatable or production installations, pin and test specific compatible versions.
- The Flannel manifest used by the master script defaults to the `10.244.0.0/16` Pod network. If changing the Pod CIDR, update the Flannel manifest's network configuration to match as well.

## Useful commands

```bash
# Nodes
kubectl get nodes -o wide

# All Pods in all namespaces
kubectl get pods -A

# Namespaces
kubectl get namespaces

# Cluster information
kubectl cluster-info

# Kubernetes services
kubectl get svc -A

# Node details
kubectl describe node <NODE_NAME>

# Runtime services
sudo systemctl status docker
sudo systemctl status cri-docker.socket
```

## References

- Kubernetes kubeadm installation: https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/install-kubeadm/
- Docker Engine on Ubuntu: https://docs.docker.com/engine/install/ubuntu/
- cri-dockerd: https://github.com/Mirantis/cri-dockerd
- Flannel: https://github.com/flannel-io/flannel
- Kubernetes networking requirements: https://kubernetes.io/docs/reference/networking/ports/
