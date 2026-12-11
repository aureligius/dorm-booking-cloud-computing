#!/usr/bin/env bash
# Build both images and run them on the EC2 host, connected to Amazon RDS.
# The database password is read from the environment, never stored in the repo:
#   export DB_HOST=<rds-endpoint> DB_USER=admin
#   read -s -p "DB password: " DB_PASSWORD; export DB_PASSWORD
#   bash scripts/build-run.sh
set -euo pipefail
: "${DB_HOST:?set DB_HOST to the RDS endpoint}" "${DB_USER:?set DB_USER}" "${DB_PASSWORD:?set DB_PASSWORD}"

docker network create dorm-net 2>/dev/null || true
docker rm -f room-service booking-service 2>/dev/null || true

docker build -t room-service:latest ./room-service
docker build -t booking-service:latest ./booking-service

# --restart unless-stopped: Docker restarts a crashed container automatically.
# DB_SSL_CA: connect to RDS over TLS and verify its certificate.
docker run -d --name room-service --network dorm-net -p 8081:8081 --restart unless-stopped \
  -e DB_HOST -e DB_USER -e DB_PASSWORD -e DB_NAME=roomdb -e DB_SSL_CA=/app/rds-ca.pem \
  room-service:latest
docker run -d --name booking-service --network dorm-net -p 8082:8082 --restart unless-stopped \
  -e DB_HOST -e DB_USER -e DB_PASSWORD -e DB_NAME=bookingdb -e DB_SSL_CA=/app/rds-ca.pem \
  -e ROOM_SERVICE_URL=http://room-service:8081 \
  booking-service:latest

sleep 5
docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'
docker logs room-service 2>&1 | tail -3
docker logs booking-service 2>&1 | tail -3
