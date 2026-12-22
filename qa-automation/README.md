# qa-automation

Showroom runs these playbooks from the content repository. `healthcheck.yml` is read-only and should finish in about a minute. `e2e.yml` creates `qa-e2e-` resources, checks them, and deletes them.

Neither playbook uses the object names in the lab pages (`rhel9-lab-vm`, `rhel10-lab-vm`, `patient-portal`, `frontend-patient-route`, `policy-patient-portal`). An e2e run can share a cluster with a student session.

## Run

From the repo root, with `oc` on `PATH` and a kubeconfig that can see the hub:

```bash
ansible-playbook --syntax-check qa-automation/healthcheck.yml
ansible-playbook --syntax-check qa-automation/e2e.yml
ansible-playbook qa-automation/healthcheck.yml
ansible-playbook qa-automation/e2e.yml
```

To log in from the playbook instead of using the current kubeconfig:

```bash
ansible-playbook qa-automation/healthcheck.yml \
  -e ocp_api_url=https://api.cluster.example.com:6443 \
  -e ocp_admin_password="$ADMIN_PASSWORD"
```

The Showroom runner passes `k8s_kubeconfig` for the runtime-automation identity. That identity needs cluster-admin on this dedicated cluster. A pod restart picks up playbook changes only after this directory is on the git ref the claim is running.

## healthcheck.yml

Confirms the catalog and `gitops/` install. It does not require a virtual machine, a HostedCluster, `patient-portal`, or `help-im-vulnerable`. Every failed check is reported together. Exit 0 means healthy.

## Module 2 fixture matrix

`tasks/ai.yml` checks the pre-exercise state. It does not require the student to patch `ApprovalPolicy`, uncomment critical alerts, or create the Perses dashboard. A Lightspeed reply is checked by the student in the module, not by this playbook.

| Exercise | Automated pass condition | Manual |
| --- | --- | --- |
| Service mesh timeout | `frontend` and `backend` are Ready. `backend-network-policy` admits ingress only from `tier=backend`. The frontend log contains `Connection timeout to backend-service`. No `NetworkNotReady` or `FailedMount` events remain in the fixture namespaces. | The reply names `frontend`, `backend` or `backend-service`, and `backend-network-policy`. The follow-up says to allow `tier=frontend`. |
| Inventory image and budget | `inventory-app` uses an image ending in `:laetst`. Its pods are `ImagePullBackOff` or `ErrImagePull`. `inventory-app-pdb` has `minAvailable: 2`. Rule `inventory-pdb` exists. | The reply names `inventory-app` and `laetst`. |
| Catalog probe | `catalog-index-service` runs `sleep infinity` and has an HTTP readiness probe on port 9200. The pod is Running and not Ready. | The reply says the probe is failing. |
| User import scheduling | `user-profile-import` is Pending and selects `disk-type=ssd-high-iops`. | The cause is in the opening table. There is no separate Lightspeed prompt. |
| Payments alert | `payments-api`, `postgres`, and `reporting-service` are Ready in `payments-lab`. The reporting image ends in `:v1.0.2`. Rule `payment-alerts` is labeled `openshift.io/prometheus-rule-evaluation-scope=leaf-prometheus` and defines `PaymentErrorRateHigh` and `PostgresqlTooManyConnections`. The namespace does not have `openshift.io/cluster-monitoring=true`. | The reply names `reporting-service` and `v1.0.2`. |
| Perses chart | The Cluster Observability Operator CSV is `Succeeded` and `UIPlugin/monitoring` has Perses enabled. | After the exercise, *Observe > Dashboards* shows `investigation-hub` in `mcp-demo-production`. `oc get persesdashboard -n mcp-demo-production` lists it. The healthcheck does not require that dashboard beforehand. |
| Agentic run | `ApprovalPolicy/cluster` and `ConfigMap/alerts-adapter-config` exist. `failing-pod` prints `FATAL Database unreachable after 3 retries`. `app-api` and `app-worker` are Ready. | Read the `PaymentErrorRateHigh` run. Leave execution unapproved. The healthcheck does not require an `AgenticRun` or the critical alert line to be uncommented. |
| OpenShift MCP | `openshift-mcp-server` is Ready. | List pods, read the failing pod log, run the CPU PromQL, and deny the namespace delete. `app-worker` is the higher of the two. |
| RHACS MCP | `stackrox-mcp` is Ready and `OLSConfig/cluster` lists `acs-mcp`. | `get_deployments_for_cve` for `CVE-2021-44228` names `log4shell` on `production` and `aws-us`. |

## e2e.yml

- Creates `qa-e2e-rhel9-vm` from the `rhel9` boot source, waits until it is Running, and deletes the project. Allows about 10 minutes.
- Asks the in-cluster Lightspeed `/v1/query` API one question and requires HTTP 200.
- Calls the MCP gateway without a token (expects 401) and with the `user1` and `user2` demo client from Module 2. Skips the calls when no `mcp-gateway.` or `mcp.` route exists.
- In `qa-e2e-patient-portal` only: registers a SPIFFE ID, checks SPIRE lists a `k8s_psat` agent, turns on edge TLS and rotates the service certificate, applies a behavior policy that matches that namespace only, runs `apk update`, and requires the pod to be killed and replaced. Then applies an RHACM policy in `inform`, switches it to `enforce` for `local-cluster`, and requires `Compliant`.
- Reads the Fulcio, Rekor, and TUF status URLs.

The play prints coverage notes for the console, chat, agentic approval, compliance scan, Hosted Control Plane, RHEL 10 registration, cosign sign-in, and Lightwell pin. Those notes do not turn a failed check into a pass.
