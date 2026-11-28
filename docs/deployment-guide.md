# Deployment guide

Order matters: Terraform, then Ansible, then metrics-server and ArgoCD, then the Secrets, then the Applications.

## 0. Before you start
```bash
aws sts get-caller-identity
cd k8s-gitops-platform/terraform
cat terraform.tfvars        # kubernetes_version = "1.36"
```

## 1. Terraform (billing starts at apply)
```bash
terraform init
terraform validate
terraform plan -out=tfplan
terraform apply tfplan
aws eks update-kubeconfig --region ap-south-1 --name retail-store
kubectl get nodes -o wide
aws ssm describe-instance-information --region ap-south-1 \
  --query 'InstanceInformationList[].[InstanceId,PingStatus]' --output table
```
Pass when: 2 nodes are `Ready` and 2 rows show `Online` in SSM. Wait for SSM before step 2.

If the plan fails with `ParameterNotFound` for the Ubuntu image, list the available image dates under `/aws/service/canonical/ubuntu/eks/24.04/1.36/stable` and update the date in the `aws_ssm_parameter` data block.

## 2. Ansible (run again after every rebuild, node IPs change)
```bash
cd k8s-ansible-config
export ANSIBLE_SSM_BUCKET=capstone-5-statefile AWS_DEFAULT_REGION=ap-south-1
ansible kubernetes_nodes -m ping 2>&1 | grep -E "SUCCESS|FAILED"
ansible-playbook playbooks/site.yml 2>&1 | grep -E "ok=|failed=|ERROR"
grep -n "resolve_timeout" rendered/alertmanager.yaml | cut -c1-60
```
Pass when: 2 `SUCCESS`, `failed=0` on all three recap lines, and `resolve_timeout` shows only `"5m"`.

## 3. metrics-server and ArgoCD
```bash
kubectl config current-context        # must contain retail-store
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.8.0/components.yaml
kubectl -n kube-system rollout status deployment metrics-server
kubectl create namespace argocd
kubectl apply -n argocd --server-side -f \
  https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
kubectl -n argocd rollout status deployment argocd-server
```
`--server-side` is required because the ArgoCD CRDs are too large for a normal apply.

## 4. Monitoring Secrets (before the Applications)
```bash
kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
GRAFANA_PW=$(openssl rand -base64 18); echo "Grafana admin password: $GRAFANA_PW"   # save it
kubectl -n monitoring create secret generic grafana-admin \
  --from-literal=admin-user=admin --from-literal=admin-password="$GRAFANA_PW"
cd ../k8s-ansible-config
kubectl -n monitoring create secret generic additional-scrape-configs \
  --from-file=node-scrape-configs.yml=rendered/node-scrape-configs.yml
kubectl -n monitoring create secret generic alertmanager-slack-config \
  --from-file=alertmanager.yaml=rendered/alertmanager.yaml
kubectl -n monitoring get secrets
```
Pass when all three Secrets exist.

## 5. ArgoCD Applications
```bash
cd ../k8s-gitops-config
git pull
kubectl apply -f argocd/platform-app.yaml
sleep 30
kubectl apply -f argocd/kube-prometheus-stack-app.yaml
for f in argocd/*-staging-app.yaml argocd/*-production-app.yaml; do kubectl apply -f "$f"; done
sleep 180
kubectl -n argocd get applications
kubectl -n monitoring get pods
kubectl -n staging get pods
```
Pass when all Applications are `Synced` and `Healthy` and an `alertmanager-...-0` pod is `2/2 Running`. `kube-prometheus-stack` can show `Degraded` for a few minutes while it starts.

## 5b. Apply alert rules
```bash
cd ../k8s-ansible-config
ansible-playbook playbooks/site.yml -e monitoring_apply_to_cluster=true 2>&1 | grep -E "ok=|failed=|ERROR"
kubectl -n monitoring get prometheusrules
```

## 6. Verify Slack
```bash
kubectl -n monitoring port-forward svc/kube-prometheus-stack-alertmanager 9093:9093
# in a second terminal:
curl -s -X POST http://localhost:9093/api/v2/alerts -H 'Content-Type: application/json' \
  -d '[{"labels":{"alertname":"SlackTest","severity":"critical","namespace":"staging"},"annotations":{"summary":"Test alert"}}]'
```
A message should reach `#alerts` within a minute or two.

## 7. Open the UIs
```bash
kubectl -n argocd port-forward svc/argocd-server 8080:443
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090
```
Use one terminal per port-forward. Open `https://localhost:8080`, `http://localhost:3000` and `http://localhost:9090`.

## 8. Destroy and verify
```bash
cd k8s-gitops-platform/terraform
terraform destroy
aws eks list-clusters --region ap-south-1
aws ec2 describe-nat-gateways --region ap-south-1 --filter Name=state,Values=available,pending --query 'NatGateways[].NatGatewayId'
aws ec2 describe-instances --region ap-south-1 --filters Name=instance-state-name,Values=running,pending --query 'Reservations[].Instances[].InstanceId'
aws ec2 describe-addresses --region ap-south-1 --query 'Addresses[].PublicIp'
aws elbv2 describe-load-balancers --region ap-south-1 --query 'LoadBalancers[].LoadBalancerName'
```
Pass when all five checks return empty. Release any leftover Elastic IP. Do not delete the S3 state bucket.

## Troubleshooting

| Problem | Fix |
|---|---|
| Ansible fails on `localhost` with a censored error | Vault is not decrypting. Check `.vault_pass` and that the vault file is set only once |
| `vault-ids default,default are available` | The vault password file is set twice (`ansible.cfg` and the command line). Remove one |
| `resolve_timeout` renders as `5m $ANSIBLE_VAULT...` | Leftover ciphertext in `group_vars/all.yml`. See the Ansible repo README |
| Alertmanager pod missing | Check `alertmanager-slack-config` exists and the rendered config is valid |
| ArgoCD CRD apply fails | Use `--server-side` |
| `ui` stays `Progressing` | Known issue, pod is Running. Check `kubectl -n staging get svc,ingress` |

## Rules that avoid mistakes

- Never commit `.vault_pass`, `rendered/` or any `*.tfstate*` file.
- Use `git add <file>`, not `git add -A`.
- Run the Slack encrypt step once only (see the Ansible repo).
