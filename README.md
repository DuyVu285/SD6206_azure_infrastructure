# SD6206 Azure infrastructure

Azure Pipelines builds and tests the same todo application used on AWS. It publishes the backend and frontend to ACR with their app commit SHA, then deploys both images to AKS using the manifests in this repository.

## Provision Azure

Use the Azure subscription assigned to the lab. The Terraform operator needs rights to provision Azure resources and assign roles. The two AKS workers, registry, disks, and outbound traffic can incur charges.

```bash
az account list -o table
az account set --subscription '<lab subscription ID>'
az account show -o table
cd terraform
cp -n terraform.tfvars.example terraform.tfvars
terraform init
terraform validate
terraform plan -out=azure.tfplan
terraform show -no-color azure.tfplan
```

Before planning, enter the subscription ID, an approved Azure region, a globally unique registry name, and the Entra group object IDs of the cluster operators. Verify the region offers the configured x86-64 node size. Review and apply the plan, then use the outputs to configure the pipeline.

```bash
terraform apply azure.tfplan
terraform output
resource_group=$(terraform output -raw resource_group)
aks_name=$(terraform output -raw aks_name)
acr_name=$(terraform output -raw acr_name)
az aks get-credentials --resource-group "$resource_group" --name "$aks_name"
kubelogin convert-kubeconfig -l azurecli
kubectl config current-context
kubectl get nodes
kubectl get storageclass managed-csi
```

Terraform creates the AKS VNet and subnet, a Basic ACR, and an AKS cluster with Azure CNI Overlay and Microsoft Entra authorization. The kubelet identity has `AcrPull` on the registry.

## Configure Azure DevOps

1. Publish this repository as `DuyVu285/SD6206_azure_infrastructure` on `main`. Create a GitHub service connection named `sd6206-github` with read access to both private repositories. Install or authorize Azure Pipelines for both repositories if using the GitHub app.
2. Set up an Azure Resource Manager service connection named `sd6206-azure-arm` using workload identity federation. Authorize the pipeline to use it. Grant its identity `AcrPush` and `Reader` at the ACR scope, `Azure Kubernetes Service Cluster User Role` at the AKS scope, and `Azure Kubernetes Service RBAC Writer` at the target namespace scope. The namespace scope is the AKS resource ID followed by `/namespaces/msa-azure`. Use the service principal object ID for role assignments.
3. Create the `sd6206-azure` variable group with `AZURE_RESOURCE_GROUP`, `ACR_NAME`, and `AKS_NAME` from Terraform outputs. Authorize the pipeline to use it. Create the `sd6206-aks` Azure DevOps environment and add the **Exclusive lock** check so competing runs cannot deploy simultaneously.
4. Prepare the namespace and create its MongoDB secret once as a cluster operator.

   ```bash
   kubectl create namespace msa-azure --dry-run=client -o yaml | kubectl apply -f -
   mongo_password=$(openssl rand -hex 24)
   printf 'MONGO_INITDB_ROOT_USERNAME=todo\nMONGO_INITDB_ROOT_PASSWORD=%s\nMONGODB_URI=mongodb://todo:%s@mongo:27017/TodoApp?authSource=admin\n' \
     "$mongo_password" "$mongo_password" \
     | kubectl -n msa-azure create secret generic todo-mongo --from-env-file=/dev/stdin
   unset mongo_password
   ```

5. In Azure Pipelines, select the GitHub app repo `DuyVu285/SD6206_msa` and the existing `azure-pipelines.yml` on `master`. Trigger the pipeline with a push that changes the app or pipeline YAML. Confirm it checks out the expected app commit and Azure ops revision, passes the build and deploy stages, and reports a successful smoke test.

## Verify the Azure release

```bash
az acr repository show-tags --name "$acr_name" --repository todo/backend -o table
az acr repository show-tags --name "$acr_name" --repository todo/frontend -o table
kubectl -n msa-azure get pods,pvc
kubectl -n msa-azure get deployments frontend backend \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.template.spec.containers[0].image}{"\n"}{end}'
kubectl -n msa-azure port-forward service/frontend 8084:8080
```

Open `http://localhost:8084`, create a todo, then reload the page. Record the pipeline run, matching ACR image tags, the deployed images, the bound MongoDB PVC, and the app in use.

## Monitor AKS

Install with Helm as the cluster operator from this repo's root. The chart collects node, pod, container, and workload metrics through node exporter, kubelet/cAdvisor, and kube-state-metrics. The ServiceMonitor adds the backend application metrics.

```bash
kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
grafana_password=$(openssl rand -hex 24)
printf 'admin-user=admin\nadmin-password=%s\n' "$grafana_password" \
  | kubectl -n monitoring create secret generic grafana-admin --from-env-file=/dev/stdin
unset grafana_password

helm upgrade --install monitoring oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack \
  --version 94.0.0 --namespace monitoring --timeout 10m --wait -f monitoring/values.yaml
kubectl apply -f monitoring/todo-servicemonitor.yaml
kubectl -n monitoring create configmap todo-overview-dashboard \
  --from-file=todo-overview.json=monitoring/dashboards/todo-overview.json \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n monitoring label configmap todo-overview-dashboard grafana_dashboard=1 --overwrite
```

Forward Grafana using `kubectl -n monitoring port-forward service/monitoring-grafana 3005:80` and Prometheus using `kubectl -n monitoring port-forward service/monitoring-kube-prometheus-prometheus 9092:9090` in separate terminals. Record Prometheus targets at `http://localhost:9092/targets` and Grafana's **Kubernetes / Compute Resources / Namespace (Pods)** dashboard for `msa-azure` with live CPU and memory. Sign in to Grafana with the password in the `grafana-admin` Secret. Verify pod status and the Todo Application Overview separately.

References: [AKS and ACR integration](https://learn.microsoft.com/en-us/azure/aks/cluster-container-registry-integration), [Azure Pipelines multi-repo checkout](https://learn.microsoft.com/en-us/azure/devops/pipelines/repos/multi-repo-checkout), and [Microsoft Entra authentication for AKS](https://learn.microsoft.com/en-us/azure/aks/kubelogin-authentication).
