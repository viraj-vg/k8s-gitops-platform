# k8s-gitops-platform

Terraform for a GitOps platform on **AWS EKS**. This is the entry-point repo of a three-repo project.

| Repo | Purpose |
|---|---|
| **k8s-gitops-platform** (this repo) | Terraform: VPC, EKS cluster, worker nodes, IAM, SSM access |
| [k8s-ansible-config](https://github.com/viraj-vg/k8s-ansible-config) | Ansible roles: node hardening, Node Exporter, Prometheus and Alertmanager config |
| [k8s-gitops-config](https://github.com/viraj-vg/k8s-gitops-config) | ArgoCD Applications and Helm charts watched by ArgoCD |

## Platform architecture

```mermaid
flowchart TB
    dev["Developer"] -->|"git push"| gitops["GitHub: k8s-gitops-config"]
    dev -->|"terraform apply"| tf["Terraform"]
    tf --> aws

    subgraph aws["AWS ap-south-1"]
        subgraph vpc["VPC"]
            eks["EKS control plane: retail-store"]
            n1["Ubuntu 24.04 node 1"]
            n2["Ubuntu 24.04 node 2"]
        end
        ssm["AWS Systems Manager"]
        s3["S3 bucket: capstone-5-statefile"]
    end

    ansible["Ansible on my machine"] -->|"over SSM"| ssm
    ssm --> n1
    ssm --> n2
    ansible -->|"renders alert rules, scrape config, Alertmanager config"| rendered["rendered/ (not in Git)"]

    argocd["ArgoCD in cluster"] -->|"watches"| gitops
    argocd -->|"syncs"| apps["ui, catalog, cart in staging and production"]
    argocd -->|"syncs"| mon["kube-prometheus-stack"]
    mon --> slack["Slack #alerts"]
```

## What Terraform creates

About 62 resources: VPC and subnets, NAT gateway, EKS cluster (Kubernetes 1.36), a managed node group of 2 Ubuntu 24.04 nodes using a custom AMI, IAM roles, and the SSM policy that lets Ansible reach the nodes without SSH keys.

## Quick start

Prerequisites: AWS CLI configured, Terraform, kubectl, Ansible, Git.

```bash
cd terraform
terraform init
terraform validate
terraform plan -out=tfplan      # expect about: Plan: 62 to add, 0 to change, 0 to destroy
terraform apply tfplan          # 15-20 minutes, billing starts
aws eks update-kubeconfig --region ap-south-1 --name retail-store
kubectl get nodes
```

The full step-by-step process (Ansible, ArgoCD, monitoring, destroy) is in [docs/deployment-guide.md](docs/deployment-guide.md).

## Cost warning

The cluster bills while it runs (EKS control plane, NAT gateway, 2 nodes). Always run `terraform destroy` when you finish and run the cleanup checks in the deployment guide.

## Documentation

- [Deployment guide](docs/deployment-guide.md): build, verify and destroy, in order
- [GitOps workflow and monitoring runbook](https://github.com/viraj-vg/k8s-gitops-config/tree/main/docs)
- [Ansible roles and Vault](https://github.com/viraj-vg/k8s-ansible-config)
