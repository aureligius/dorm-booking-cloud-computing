#!/usr/bin/env bash
# Step 2: build both images and push them to Amazon ECR with tag $TAG (default v2).
# Usage (Cloud9): bash infra/02-images.sh | tee evidence/outputs/11-images.txt
set -euo pipefail
cd "$(dirname "$0")/.."; source infra/config.sh

docker build -q -t room-service:latest ./room-service
docker build -q -t booking-service:latest ./booking-service
docker images --format 'table {{.Repository}}\t{{.Tag}}\t{{.Size}}' | grep -E 'REPOSITORY|service'

TAG=$TAG bash scripts/ecr-push.sh 2>&1 | grep -vE 'Preparing|Waiting|Layer already exists|Pushed$|Pushing'
