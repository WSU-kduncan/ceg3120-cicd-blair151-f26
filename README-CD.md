# Continuous Deployment (CD) Pipeline - CEG-3120 Project 7

This file documents the automated Continuous Deployment setup for the containerized Apache web server (`blairdan007/cicd-site`). Extending the Continuous Integration workflow from Project 6 ([`README-CI.md`](README-CI.md)), this deployment setup runs on an AWS EC2 Ubuntu instance provisioned via CloudFormation. It listens for signed GitHub `workflow_run` webhook events and automatically updates the live container whenever a new image finishes building.

## End-to-End CI/CD Architecture

### How the Pipeline Works

1. **Source Changes and Tagging:** Code updates inside `project-6/web-content/` are committed and tagged with a Semantic Versioning tag (such as `v1.2.0`) in `WSU-kduncan/ceg3120-cicd-blair151-f26`.
2. **Docker Image Build (CI):** Pushing a `v*` tag triggers `.github/workflows/docker-publish.yml`. GitHub Actions builds the `httpd:2.4` image from `./project-6/web-content/Dockerfile` and pushes updated tags (`latest`, major, major.minor, and full SemVer) to Docker Hub (`blairdan007/cicd-site`).
3. **Webhook Dispatch:** After the build workflow finishes, GitHub sends an HTTP `POST` `workflow_run` payload signed with `X-Hub-Signature-256` to `http://32.198.129.248:9000/hooks/deploy-cicd-site`.
4. **Signature and Payload Verification:** The `webhook` service running on the EC2 host checks the HMAC-SHA256 signature against the configured secret and confirms that `action` equals `completed` and `workflow_run.conclusion` equals `success`.
5. **Container Redeployment:** When all conditions pass, `webhook` runs `/home/ubuntu/deployment/refresh.sh`. The script pulls `blairdan007/cicd-site:latest`, stops and removes the old `cicd-site` container, and starts a replacement container bound to port `80` with `--restart unless-stopped`.

### Pipeline Diagram

```mermaid
flowchart TD
    A["Developer WSL2 Terminal"] -->|"git push tag v1.2.0"| B["GitHub Repository: WSU-kduncan/ceg3120-cicd-blair151-f26"]
    B -->|"Triggers v* tag workflow"| C["GitHub Actions: docker-publish.yml"]
    C -->|"docker push :latest & SemVer tags"| D[("Docker Hub: blairdan007/cicd-site")]
    C -->|"POST workflow_run.completed + X-Hub-Signature-256"| E["AWS EC2 32.198.129.248:9000 - webhook.service"]
    E -->|"Validates HMAC & JSON rules"| F["/home/ubuntu/deployment/refresh.sh"]
    F -->|"docker pull :latest"| D
    F -->|"Stops old container & starts new container on port 80"| G["Live Apache Web Server: http://32.198.129.248:80/"]
```

## Part 1: EC2 Host and Docker Container Setup

### CloudFormation and Security Group Rules

The EC2 host (`Ubuntu 24.04 LTS`) was launched using the CloudFormation template saved in [`deployment/project7-cd-cf.yml`](deployment/project7-cd-cf.yml). Inbound firewall traffic is limited to the three ports needed for administration, web traffic, and webhook delivery:

| Port | Protocol | Source | Purpose |
| :--- | :--- | :--- | :--- |
| `22` | TCP | `46.118.2.79/32` | SSH access from my local workstation IP |
| `80` | TCP | `0.0.0.0/0` | Public HTTP access to the Apache container |
| `9000` | TCP | `0.0.0.0/0` | Incoming GitHub Webhook HTTP `POST` requests |

![EC2 Security Group Inbound Rules](deployment/images/01-ec2-security-group.png)
*Figure 1: AWS EC2 Security Group showing inbound rules for ports 22, 80, and 9000.*

### Installing Docker on EC2

After connecting over SSH (`ssh -i ~/.ssh/BLAIR-key.pem ubuntu@32.198.129.248`), I installed `docker.io`, enabled the Docker systemd service so it starts on boot, and added the `ubuntu` user to the `docker` group to avoid needing `sudo` for container commands:

```bash
sudo apt update && sudo apt install -y docker.io
sudo systemctl enable --now docker
sudo usermod -aG docker ubuntu
newgrp docker
```

![Docker Installed and Verified on EC2](deployment/images/02-docker-installed.png)
*Figure 2: Output confirming Docker is installed, running under systemd, and accessible to the ubuntu user.*

### Initial Manual Container Run

Before automating updates, I pulled `blairdan007/cicd-site:latest` and launched the container manually to confirm port mapping and web content delivery:

```bash
docker pull blairdan007/cicd-site:latest
docker run -d --name cicd-site -p 80:80 --restart unless-stopped blairdan007/cicd-site:latest
```

![Container Running and Live Website Verification](deployment/images/03-site-running.png)
*Figure 3: The initial cicd-site container running on port 80 and serving the page at http://32.198.129.248:80/.*

## Part 2: Container Refresh Script and Reboot Persistence

### Refresh Script (`deployment/refresh.sh`)

To automate pulling updated images and replacing the running container, I placed [`deployment/refresh.sh`](deployment/refresh.sh) at `/home/ubuntu/deployment/refresh.sh` and marked it executable (`chmod +x /home/ubuntu/deployment/refresh.sh`):

```bash
#!/usr/bin/env bash
set -e

IMAGE="blairdan007/cicd-site:latest"
CONTAINER_NAME="cicd-site"

echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] Pulling latest image: $IMAGE"
docker pull "$IMAGE"

if [ "$(docker ps -aq -f name=^/${CONTAINER_NAME}$)" ]; then
    echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] Stopping and removing existing container: $CONTAINER_NAME"
    docker stop "$CONTAINER_NAME" || true
    docker rm "$CONTAINER_NAME" || true
fi

echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] Starting updated container..."
docker run -d \
    --name "$CONTAINER_NAME" \
    --restart unless-stopped \
    -p 80:80 \
    "$IMAGE"

echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] Deployment complete."
```

* `set -e` exits early if `docker pull` fails, which keeps the existing container running if Docker Hub cannot be reached.
* The `docker ps -aq` check stops and removes any existing `cicd-site` container before starting the replacement so container names do not collide.
* `--restart unless-stopped` tells the Docker daemon to start the container again automatically after an instance reboot.

![Refresh Script Execution](deployment/images/04-refresh-script.png)
*Figure 4: Running /home/ubuntu/deployment/refresh.sh manually to pull the latest image and recreate the container.*

### Reboot Persistence Test

To confirm the site recovers automatically after a full system restart, I rebooted the EC2 instance (`sudo reboot`) and checked `docker ps` once SSH came back up.

![Container Persistence Across EC2 Reboot](deployment/images/05-restart-policy-reboot.png)
*Figure 5: Output of docker ps and uptime after rebooting the EC2 instance, showing the container restarted automatically.*

## Part 3: Webhook Listener and Systemd Service

### Webhook Rules (`deployment/hooks.json`)

I installed `adnanh/webhook` (`sudo apt install -y webhook`) and configured the hook definition in [`deployment/hooks.json`](deployment/hooks.json) (stored at `/home/ubuntu/deployment/hooks.json` on EC2, with the live secret redacted in this repository):

```json
[
  {
    "id": "deploy-cicd-site",
    "execute-command": "/home/ubuntu/deployment/refresh.sh",
    "command-working-directory": "/home/ubuntu/deployment",
    "response-message": "Deployment triggered successfully.",
    "trigger-rule": {
      "and": [
        {
          "match": {
            "type": "payload-hmac-sha256",
            "secret": "<REDACTED_WEBHOOK_SECRET>",
            "parameter": {
              "source": "header",
              "name": "X-Hub-Signature-256"
            }
          }
        },
        {
          "match": {
            "type": "value",
            "value": "completed",
            "parameter": {
              "source": "payload",
              "name": "action"
            }
          }
        },
        {
          "match": {
            "type": "value",
            "value": "success",
            "parameter": {
              "source": "payload",
              "name": "workflow_run.conclusion"
            }
          }
        }
      ]
    }
  }
]
```

* The `payload-hmac-sha256` rule validates the `X-Hub-Signature-256` header against the shared secret so unauthenticated callers cannot trigger a deployment.
* Checking `action == "completed"` and `workflow_run.conclusion == "success"` prevents the script from running before the image push completes or when a build fails.

![Webhook Endpoint Loaded and Tested](deployment/images/06-hook-loaded.png)
*Figure 6: Starting webhook with /home/ubuntu/deployment/hooks.json and verifying the deploy-cicd-site endpoint loads on port 9000.*

### Systemd Unit (`deployment/webhook.service`)

To keep the webhook listener running in the background and start it on boot, I created [`deployment/webhook.service`](deployment/webhook.service) at `/etc/systemd/system/webhook.service`:

```ini
[Unit]
Description=GitHub Webhook Listener for cicd-site CD Pipeline
After=network.target docker.service
Requires=docker.service

[Service]
Type=simple
User=ubuntu
Group=ubuntu
WorkingDirectory=/home/ubuntu/deployment
ExecStart=/usr/bin/webhook -hooks /home/ubuntu/deployment/hooks.json -port 9000 -verbose
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
```

After running `sudo systemctl daemon-reload`, I enabled and started the unit with `sudo systemctl enable --now webhook`.

![Systemd Webhook Service Active](deployment/images/07-webhook-service.png)
*Figure 7: Output of systemctl status webhook showing the service is enabled and active on port 9000.*

## Part 4: Testing and Verification

### 1. GitHub Webhook Delivery

In the GitHub repository settings under **Webhooks**, I added `http://32.198.129.248:9000/hooks/deploy-cicd-site` with content type `application/json`, the matching secret, and event filtering set to **Workflow runs**. Pushing tag `v1.1.1` ran the CI build and delivered a `workflow_run.completed` payload that returned HTTP `200`.

![GitHub Webhook Payload Delivery and EC2 Logs](deployment/images/08-payload-delivery.png)
*Figure 8: GitHub Recent Deliveries showing a 200 workflow_run.completed response next to journalctl -u webhook logs running refresh.sh.*

### 2. Unsigned Payload Rejection Test

To verify that requests without a valid HMAC signature are rejected, I sent a `POST` request from WSL2 containing matching JSON fields (`action` and `workflow_run.conclusion`) but omitting `X-Hub-Signature-256`:

```bash
curl -i -X POST http://32.198.129.248:9000/hooks/deploy-cicd-site \
  -H "Content-Type: application/json" \
  -d '{"action":"completed","workflow_run":{"conclusion":"success"}}'
```

The server rejected the payload with `Hook rules were not satisfied.`, logged the missing signature header in `journalctl`, and left the running container ID unchanged.

![Unsigned Payload Rejection Security Test](deployment/images/09-negative-test.png)
*Figure 9: Unsigned curl POST request rejected by the webhook listener while docker ps shows the Container ID did not change.*

### 3. End-to-End Automated Deployment (`v1.2.0`)

To test the full pipeline from a code commit to the live web page:

1. Changed the heading in `project-6/web-content/index.html` from `Version 1.1.1` to `Version 1.2.0`.
2. Committed the edit (`01cdc85`) and pushed annotated tag `v1.2.0` to GitHub.
3. GitHub Actions built and pushed the updated `blairdan007/cicd-site:latest` image, triggering the webhook on EC2 to replace container `8757d821c265` with container `96209b75b740` serving **Version 1.2.0** at `http://32.198.129.248:80/`.

![End-to-End Continuous Deployment Verification](deployment/images/10-end-to-end.png)
*Figure 10: End-to-end verification showing the v1.2.0 tag push, the new Container ID (96209b75b740) in docker ps, and the updated live site.*


# Extended Explanation of Webhooks and refresh.sh

## Webhook Configuration (`hooks.json`) and Deployment Script (`refresh.sh`)

### GitHub Webhook Settings and Payload Delivery

On the EC2 instance, `webhook.service` runs `adnanh/webhook` on port `9000` using `-hooks /home/ubuntu/deployment/hooks.json -verbose`. For GitHub's webhook servers to reach `[http://32.198.129.248:9000/hooks/deploy-cicd-site](http://32.198.129.248:9000/hooks/deploy-cicd-site)`, the EC2 Security Group allows inbound TCP traffic on port `9000` in addition to port `80` for the web server. Because `webhook` loads `hooks.json` at startup without `-hotreload`, any changes to the hook config require running `sudo systemctl restart webhook`.

Two settings in the GitHub repository (**Settings -> Webhooks**) control what arrives when a delivery fires:

- **Secret:** GitHub hashes the raw JSON payload with this shared secret using HMAC-SHA256 and attaches it to the `X-Hub-Signature-256` header (`sha256=<digest>`). It also includes a legacy SHA-1 `X-Hub-Signature` header on every request, which `hooks.json` doesn't use.
- **Event trigger (`Workflow runs` instead of `Just the push event`):** If the webhook triggered on a raw `push` event, EC2 would pull `:latest` from Docker Hub immediately—before GitHub Actions finished building and pushing the new image. Subscribing to `Workflow runs` sets `X-Github-Event: workflow_run` and sends a JSON payload with a top-level `"action"` key and a nested `"workflow_run"` object as the job progresses. (If a `push` event hits this endpoint, `hooks.json` rejects it with `parameter node not found: action` because `push` payloads don't have an `"action"` field.)

GitHub sends these HTTP headers on every `workflow_run` delivery (unique delivery IDs and signature digests redacted):

```http
Request URL: http://32.198.129.248:9000/hooks/deploy-cicd-site
Request method: POST
Accept: */*
Content-Type: application/json
User-Agent: GitHub-Hookshot/<version>
X-Github-Event: workflow_run
X-Hub-Signature: sha1=<hmac-sha1-digest>
X-Hub-Signature-256: sha256=<hmac-sha256-digest>
```

When I push a `v*` tag like `v1.3.0`, `.github/workflows/docker-publish.yml` builds the Docker image and pushes both the SemVer tags (`1.3.0`, `1.3`, `1`) and `:latest` to Docker Hub. While that workflow runs, GitHub sends three separate `workflow_run` deliveries to EC2:

1. Workflow queued (`action: "requested"`):
```json
{
  "action": "requested",
  "workflow_run": {
    "name": "CI/CD Build and Push to Docker Hub",
    "head_branch": "v1.3.0",
    "path": ".github/workflows/docker-publish.yml",
    "event": "push",
    "status": "queued",
    "conclusion": null
  }
}
```

2. Runner started (`action: "in_progress"`):
```json
{
  "action": "in_progress",
  "workflow_run": {
    "name": "CI/CD Build and Push to Docker Hub",
    "head_branch": "v1.3.0",
    "path": ".github/workflows/docker-publish.yml",
    "event": "push",
    "status": "in_progress",
    "conclusion": null
  }
}
```

3. Workflow finished (`action: "completed"`):
```json
{
  "action": "completed",
  "workflow_run": {
    "name": "CI/CD Build and Push to Docker Hub",
    "head_branch": "v1.3.0",
    "path": ".github/workflows/docker-publish.yml",
    "event": "push",
    "status": "completed",
    "conclusion": "success"
  }
}
```

`"workflow_run.event"` shows `"push"` because pushing the `v1.3.0` tag is what started the GitHub Actions workflow, while the outer webhook header (`X-Github-Event`) is `workflow_run`.

### Trigger Rules and Routing in `hooks.json`

The live `hooks.json` file containing the real webhook secret stays only on the EC2 instance and is never committed to Git. Here is its structure with a placeholder for the secret:

```json
[
  {
    "id": "deploy-cicd-site",
    "execute-command": "/home/ubuntu/deployment/refresh.sh",
    "command-working-directory": "/home/ubuntu/deployment",
    "response-message": "Deployment triggered successfully.",
    "trigger-rule": {
      "and": [
        {
          "match": {
            "type": "payload-hmac-sha256",
            "secret": "<GITHUB_WEBHOOK_SECRET>",
            "parameter": {
              "source": "header",
              "name": "X-Hub-Signature-256"
            }
          }
        },
        {
          "match": {
            "type": "value",
            "value": "completed",
            "parameter": {
              "source": "payload",
              "name": "action"
            }
          }
        },
        {
          "match": {
            "type": "value",
            "value": "success",
            "parameter": {
              "source": "payload",
              "name": "workflow_run.conclusion"
            }
          }
        }
      ]
    }
  }
]
```

The top-level fields handle URL routing, script execution, and the HTTP response sent back to GitHub. `"id": "deploy-cicd-site"` binds the listener path to `[http://32.198.129.248:9000/hooks/deploy-cicd-site](http://32.198.129.248:9000/hooks/deploy-cicd-site)` (requests to any other `/hooks/` path return `404`). Once all trigger rules pass, `webhook` runs `/home/ubuntu/deployment/refresh.sh` inside `/home/ubuntu/deployment`. Since `webhook.service` runs as the `ubuntu` user—which belongs to the `docker` group—the script can run Docker commands directly without `sudo`. When a deployment runs, `webhook` sends `"Deployment triggered successfully."` in the HTTP `200` response body so it shows up under **Recent Deliveries -> Response** in GitHub. If a rule fails, it still returns HTTP `200` with `"Hook rules were not satisfied."` so GitHub does not treat ignored `requested` or `in_progress` deliveries as failed deliveries and keep retrying them.

Because all three checks sit inside an `"and"` block, every incoming delivery must pass all three before `refresh.sh` runs:

1. **HMAC-SHA256 signature (`payload-hmac-sha256`):** Reads `X-Hub-Signature-256` from the HTTP headers (`"source": "header"`), strips the `sha256=` prefix, and compares it against an HMAC-SHA256 hash of the raw JSON body computed with the local secret in `hooks.json`. GitHub signs every delivery, whereas an unsigned `curl` request fails immediately (`parameter node not found: X-Hub-Signature-256` in `journalctl -u webhook -f`) before the payload is ever parsed.
2. **Workflow state (`action == "completed"`):** Checks the top-level `"action"` key (`"source": "payload"`) so EC2 ignores the `requested` and `in_progress` deliveries while Docker is still building on the GitHub Actions runner.
3. **Build outcome (`workflow_run.conclusion == "success"`):** Uses dot-notation to read `"conclusion"` inside the nested `"workflow_run"` object. GitHub leaves `"conclusion"` as `null` until the run finishes, then sets it to `"success"`, `"failure"`, or `"cancelled"`. Requiring `"success"` keeps a broken build from replacing the running site on EC2.

| Delivery Order | `payload.action` | `workflow_run.status` | `workflow_run.conclusion` | Signature Check | Action Check | Conclusion Check | Result on EC2 (`refresh.sh`) |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| 1. Workflow queued | `"requested"` | `"queued"` | `null` | Pass | Fail | Skipped | Ignored (`Hook rules were not satisfied.`) |
| 2. Runner started | `"in_progress"` | `"in_progress"` | `null` | Pass | Fail | Skipped | Ignored (`Hook rules were not satisfied.`) |
| 3. Build passed | `"completed"` | `"completed"` | `"success"` | Pass | Pass | Pass | Executed (`Deployment triggered successfully.`) |
| 3b. Build failed | `"completed"` | `"completed"` | `"failure"` | Pass | Pass | Fail | Ignored (`Hook rules were not satisfied.`) |

### Container Refresh Script (`refresh.sh`)

The script is marked executable (`chmod +x /home/ubuntu/deployment/refresh.sh`) so `webhook` has permission to run it. Because `.github/workflows/docker-publish.yml` updates `:latest` on every release and `blairdan007/cicd-site` is a public Docker Hub repository, `refresh.sh` can pull `blairdan007/cicd-site:latest` directly without storing Docker Hub credentials or running `docker login` on EC2:

```bash
#!/usr/bin/env bash
set -euo pipefail

IMAGE="blairdan007/cicd-site:latest"
CONTAINER_NAME="cicd-site"

# Pull the new image built by GitHub Actions
echo "Pulling latest image: ${IMAGE}..."
docker pull "${IMAGE}"

# Stop and remove the old container (ignore errors if nothing is running yet)
echo "Stopping and removing old container: ${CONTAINER_NAME}..."
docker stop "${CONTAINER_NAME}" 2>/dev/null || true
docker rm "${CONTAINER_NAME}" 2>/dev/null || true

# Start the new container on port 80 and set it to auto-restart
echo "Starting updated container..."
docker run -d \
  --name "${CONTAINER_NAME}" \
  --restart always \
  -p 80:80 \
  "${IMAGE}"
```

A few safeguards keep container updates from taking the site offline:
- `set -euo pipefail` exits immediately if any command fails, so a failed `docker pull` won't stop and delete the running container without a replacement ready.
- Adding `|| true` to `docker stop` and `docker rm` keeps the script from erroring out on a fresh server where `cicd-site` isn't running yet.
- Starting the container with `--restart always` tells Docker to bring the site back up automatically after a crash or an EC2 reboot. All `echo` lines and Docker pull output are captured by `systemd` and show up in `journalctl -u webhook -f`.

------------------------------

## References and Resources

* **adnanh/webhook Repository and Hook Rules Documentation:** [https://github.com/adnanh/webhook](https://github.com/adnanh/webhook)
* **GitHub Webhooks Documentation (`workflow_run` Event and HMAC Signatures):** [https://docs.github.com/en/webhooks/webhook-events-and-payloads#workflow_run](https://docs.github.com/en/webhooks/webhook-events-and-payloads#workflow_run)
* **Docker Restart Policies Documentation:** [https://docs.docker.com/engine/containers/start-containers-automatically/](https://docs.docker.com/engine/containers/start-containers-automatically/)
* **systemd.service Manual:** [https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html](https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html)
* **Mermaid Flowchart Syntax Reference:** [https://mermaid.js.org/syntax/flowchart.html](https://mermaid.js.org/syntax/flowchart.html)

## AI Usage and Example Prompts (Google Gemini)

Google Gemini was used during this project for troubleshooting GitHub Actions build paths, checking JSON and systemd unit syntax, and verifying webhook rule behavior. Example prompts used during debugging include:

* *"My Dockerfile is inside `project-6/web-content` and uses `COPY . /usr/local/apache2/htdocs/`. Why is the GitHub Actions build failing and how should `context` and `file` be set in `docker-publish.yml`?"*
* *"Check my `hooks.json` syntax to make sure `payload-hmac-sha256` checks the `X-Hub-Signature-256` header and filters for `workflow_run.conclusion` equal to `success`."*
* *"Review my `webhook.service` systemd unit file to confirm it waits for `docker.service` on boot and restarts automatically if the process exits."*
* *"Why did `curl` return `Hook rules were not satisfied.` when testing my webhook endpoint without a signature header, and how do I view the detailed rejection reason in `journalctl`?"*
* *"My browser still shows Version 1.1.1 after `docker ps` confirms a new container started on EC2. How do I verify whether it is browser caching or webhook timing?"*
