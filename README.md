# Three-Tier App on AWS EKS with Terraform

Terraform code that builds an AWS network and an EKS (Kubernetes) cluster, plus Kubernetes manifests that run a three-tier to-do app on it: a React frontend, a Node.js API and MongoDB, behind one Application Load Balancer.

> **Credit:** based on Sandip Das's three-tier EKS workshop. My changes: S3 state with encryption and locking and no hard-coded bucket, no committed secrets, no hard-coded domain, and this README. The [commit history](../../commits/main) shows each change.

---

## Architecture

```mermaid
flowchart LR
    U["Browser"] --> ALB["Application Load Balancer<br/>(created by the Ingress)"]
    subgraph VPC["VPC 10.0.0.0/16, 2 AZs (us-west-2a, us-west-2b)"]
        ALB -- "/" --> FE["frontend (React) :3000"]
        ALB -- "/api" --> API["api (Node.js) :8080, 2 replicas"]
        API --> DB[("MongoDB :27017")]
        subgraph Private["Private subnets: EKS worker nodes"]
            FE
            API
            DB
        end
    end
    Private -- "outbound only" --> NAT["1 NAT gateway"] --> IGW["Internet gateway"]
```

## What the Terraform builds

| File | What it creates |
|---|---|
| `vpc.tf` | VPC `10.0.0.0/16` with 2 public and 2 private subnets in 2 AZs; one shared NAT gateway (cheaper for dev, but a single point of failure) |
| `eks.tf` | EKS cluster `my-eks-cluster` with worker nodes in the private subnets; 2 managed node groups (t3.small On-Demand, t3.micro Spot), each scaling 1–10 nodes; IAM roles for service accounts (IRSA) |
| `iam.tf` | An admin IAM role, a user without access keys, and a group that may assume the role; the role is mapped to cluster admin |
| `autoscaler-iam.tf`, `autoscaler-manifest.tf` | Cluster Autoscaler with its own IRSA role |
| `helm-load-balancer-controller.tf` | AWS Load Balancer Controller (Helm) with its own IRSA role; it turns the Ingress into an ALB |
| `backend.tf` | Remote state in S3, encrypted, with S3-native locking |

The VPC, EKS and IAM parts use pinned [terraform-aws-modules](https://registry.terraform.io/namespaces/terraform-aws-modules) modules that I configured.

## Deploy

### 1. Prerequisites

Terraform **1.10 or newer** (needed for `use_lockfile`), AWS CLI v2 with credentials, `kubectl` and Helm.

### 2. State bucket and `terraform apply`

The state bucket name is not in the code. Create a bucket (with versioning on) in `us-west-2`, then:

```bash
cd terraform
cp backend.hcl.example backend.hcl      # set your bucket name; backend.hcl is git-ignored
terraform init -backend-config=backend.hcl
terraform plan
terraform apply
```

### 3. Connect kubectl

```bash
aws eks update-kubeconfig --name my-eks-cluster --region us-west-2
kubectl get nodes
kubectl get pods -n kube-system                          # cluster-autoscaler, aws-load-balancer-controller
kubectl logs -n kube-system -l app=cluster-autoscaler
kubectl logs -n kube-system -l app.kubernetes.io/name=aws-load-balancer-controller
```

### 4. Namespace and database secret

The MongoDB credentials are **not** in Git. Create the secret directly in the cluster:

```bash
kubectl create namespace workshop
kubectl create secret generic mongo-sec -n workshop \
  --from-literal=username=admin \
  --from-literal=password="$(openssl rand -hex 16)"
```

Both MongoDB and the API read `username` and `password` from this `mongo-sec` secret.

### 5. Deploy the app

```bash
cd k8s_manifests
kubectl apply -f mongo/deploy.yaml -f mongo/service.yaml
kubectl apply -f backend-deployment.yaml -f backend-service.yaml
kubectl apply -f frontend-deployment.yaml -f frontend-service.yaml
kubectl apply -f full_stack_lb.yaml
kubectl get ingress -n workshop       # ADDRESS = the ALB DNS name, after 2-3 minutes
```

Open `http://<ALB DNS name>`. The Ingress has no host rule, so the ALB's own DNS name works. To use your own domain, add `host:` in `full_stack_lb.yaml` and point a DNS record at the ALB.

The deployments pull the workshop's prebuilt public images (`public.ecr.aws/w8u5e4v2/workshop-frontend:v1` and `workshop-backend:v1`). To use your own, build `app/frontend` and `app/backend`, push them to your registry (for example Amazon ECR), and change the `image:` lines.

### 6. Clean up

Delete the Ingress first so the controller removes the ALB, then destroy the infrastructure:

```bash
kubectl delete -f k8s_manifests/full_stack_lb.yaml
cd terraform && terraform destroy
```

## Known limitations

- **Versions:** the EKS version (1.25) and add-on versions in `variables.tf` come from the workshop and are out of AWS support. They must be raised before a fresh `apply`.
- **Admin role:** `role_requires_mfa = false` and the role maps to full cluster admin (`system:masters`). In production, require MFA and map to a narrower group.
- **Spot node group:** no workload tolerates its taint, so app pods never run on Spot nodes.
- **Single NAT gateway:** if its AZ fails, the private subnets in the other AZ lose outbound internet access.
- **Monitoring:** `monitoring.tf` (Prometheus/Grafana via Helm) is commented out and not deployed.
- **MongoDB storage:** the volume mount in `mongo/deploy.yaml` is commented out, so data is lost when the pod restarts.
