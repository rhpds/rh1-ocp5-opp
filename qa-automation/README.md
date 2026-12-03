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

## e2e.yml

- Creates `qa-e2e-rhel9-vm` from the `rhel9` boot source, waits until it is Running, and deletes the project. Allows about 10 minutes.
- Asks the in-cluster Lightspeed `/v1/query` API one question and requires HTTP 200.
- Calls the MCP gateway without a token (expects 401) and with the `user1` and `user2` demo client from Module 2. Skips the calls when no `mcp-gateway.` or `mcp.` route exists.
- In `qa-e2e-patient-portal` only: registers a SPIFFE ID, checks SPIRE lists a `k8s_psat` agent, turns on edge TLS and rotates the service certificate, applies a behavior policy that matches that namespace only, runs `apk update`, and requires the pod to be killed and replaced. Then applies an RHACM policy in `inform`, switches it to `enforce` for `local-cluster`, and requires `Compliant`.
- Reads the Fulcio, Rekor, and TUF status URLs.

The play prints coverage notes for the console, chat, agentic approval, compliance scan, Hosted Control Plane, RHEL 10 registration, cosign sign-in, and Lightwell pin. Those notes do not turn a failed check into a pass.
