#!/bin/bash
set -e

CONTAINER_NAME="cicd-site"
IMAGE_NAME="blairdan007/cicd-site:latest"

echo "Stopping existing container..."
docker stop "$CONTAINER_NAME" 2>/dev/null || true

echo "Removing existing container..."
docker rm "$CONTAINER_NAME" 2>/dev/null || true

echo "Pulling latest image from DockerHub..."
docker pull "$IMAGE_NAME"

echo "Starting updated container..."
docker run -d -p 80:80 --name "$CONTAINER_NAME" --restart unless-stopped "$IMAGE_NAME"
