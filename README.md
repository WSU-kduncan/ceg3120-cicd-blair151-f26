# CI/CD Containerized Web Application - CEG-3120

This repository contains the web application source files, GitHub Actions workflow, and AWS deployment configuration for a containerized Apache HTTP (`httpd:2.4`) server (`blairdan007/cicd-site`). Pushing a Semantic Versioning tag (`v*`) builds and pushes a multi-tagged Docker image to Docker Hub, then triggers an authenticated webhook on an AWS EC2 Ubuntu instance to pull the updated image and restart the live container.

## Project Documentation

* **[Continuous Integration Guide (`README-CI.md`)](README-CI.md):** Covers the `httpd:2.4` Dockerfile, local container testing, GitHub Actions (`docker-publish.yml`) setup, Docker Hub repository secrets, Semantic Versioning tag rules, and negative/rollback tests.
* **[Continuous Deployment Guide (`README-CD.md`)](README-CD.md):** Covers AWS EC2 provisioning via CloudFormation, Docker installation, the `refresh.sh` container replacement script, reboot persistence, `adnanh/webhook` HMAC authentication, `systemd` service setup, and end-to-end verification tests.

## Repository Structure

```text
.
├── .github/
│   └── workflows/
│       └── docker-publish.yml      # GitHub Actions CI workflow triggered on v* tags
├── deployment/
│   ├── images/                     # Verification screenshots for CD setup and testing (01–10)
│   ├── hooks.json                  # Webhook trigger rules and HMAC validation config
│   ├── project7-cd-cf.yml          # AWS CloudFormation template for the EC2 host
│   ├── refresh.sh                  # Script to pull latest image and replace container
│   └── webhook.service             # systemd unit file for the webhook listener
├── project-6/
│   ├── images/                     # Verification screenshots for CI setup and testing
│   └── web-content/
│       ├── Dockerfile              # Apache httpd:2.4 container definition
│       ├── index.html              # Primary landing page served by the container
│       ├── styles.css              # Stylesheet for the static web pages
│       └── webpage_2.html          # Secondary project updates page
├── README-CD.md                    # Continuous Deployment documentation
├── README-CI.md                    # Continuous Integration documentation
├── README.md                       # Repository overview and navigation
└── link_to_Daniel_Blair_Project_6_repo.txt
