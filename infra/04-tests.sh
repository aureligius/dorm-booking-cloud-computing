#!/usr/bin/env bash
# Step 4: tests on the deployed system. Run on the Cloud9 host.
#   bash infra/04-tests.sh crud        | tee evidence/outputs/13-crud-alb.txt
#   bash infra/04-tests.sh database    | tee evidence/outputs/14-database.txt
#   bash infra/04-tests.sh persistence | tee evidence/outputs/15-persistence.txt
#   bash infra/04-tests.sh failover    | tee evidence/outputs/16-failover.txt
#   bash infra/04-tests.sh dependency  | tee evidence/outputs/17-dependency-failure.txt
set -uo pipefail
cd "$(dirname "$0")"; source ./config.sh
ALB=http://$(aws elbv2 describe-load-balancers --names dorm-booking-alb --query 'LoadBalancers[0].DNSName' --output text)
DB_HOST=$(aws rds describe-db-instances --db-instance-identifier $DB_ID --query 'DBInstances[0].Endpoint.Address' --output text)
ts() { date -u +%H:%M:%S; }
tasks() {  # tasks <service>: task id, AZ, status
  local arns; arns=$(aws ecs list-tasks --cluster $CLUSTER --service-name "$1" --query taskArns --output text)
  [ -n "$arns" ] && aws ecs describe-tasks --cluster $CLUSTER --tasks $arns \
    --query 'tasks[].[taskArn,availabilityZone,lastStatus,healthStatus]' --output text | sed 's#.*/##'
}
create() {  # create <json> -> prints body+status, sets ID
  OUT=$(curl -s -w '\nHTTP %{http_code}' -X POST "$ALB/bookings" -H 'Content-Type: application/json' -d "$1")
  echo "$OUT"; ID=$(echo "$OUT" | sed -n 's/.*"bookingId": *"\([^"]*\)".*/\1/p')
}
mysql_q() {  # run SQL on RDS from a throwaway MySQL client container (TLS required)
  docker run --rm -e MYSQL_PWD="$(cat "$DB_PASS_FILE")" public.ecr.aws/docker/library/mysql:8.0 \
    mysql -h "$DB_HOST" -u "$DB_USER" --ssl-mode=REQUIRED --table -e "$1" 2>&1 | grep -v 'Using a password'
}

case "${1:-}" in
crud)
  echo "== CRUD through the Application Load Balancer: $ALB ($(date -u)) =="
  ROOM_URL=$ALB BOOKING_URL=$ALB bash ../scripts/crud-test.sh
  ;;
database)
  echo "== Tables in Amazon RDS ($DB_HOST) =="
  mysql_q "SELECT VERSION() AS mysql_version, (SELECT VARIABLE_VALUE FROM performance_schema.session_status WHERE VARIABLE_NAME='Ssl_cipher') AS tls_cipher; SHOW DATABASES;"
  mysql_q "SELECT TABLE_SCHEMA, TABLE_NAME, TABLE_ROWS FROM information_schema.TABLES WHERE TABLE_SCHEMA IN ('roomdb','bookingdb');"
  mysql_q "SELECT TABLE_SCHEMA, TABLE_NAME, COLUMN_NAME, REFERENCED_TABLE_NAME, REFERENCED_COLUMN_NAME FROM information_schema.KEY_COLUMN_USAGE WHERE TABLE_SCHEMA IN ('roomdb','bookingdb') AND REFERENCED_TABLE_NAME IS NOT NULL;"
  mysql_q "SELECT r.room_id, d.dorm_name, d.area, r.room_type, r.price_per_month, r.capacity FROM roomdb.rooms r JOIN roomdb.dorms d USING (dorm_id);"
  mysql_q "SELECT * FROM bookingdb.students; SELECT * FROM bookingdb.bookings;"
  ;;
persistence)
  echo "== Persistence: data survives replacing every container =="
  create '{"roomId":"room-004","studentName":"Persistence Test","studentEmail":"persist@example.com","checkInDate":"2027-02-01","durationMonths":4}'
  echo; echo "[$(ts)] booking $ID created. Tasks before redeploy:"; tasks booking-service
  aws ecs update-service --cluster $CLUSTER --service booking-service --force-new-deployment --query 'service.serviceName' --output text >/dev/null
  echo "[$(ts)] forced a new deployment: ECS replaces all booking-service tasks..."
  sleep 20; aws ecs wait services-stable --cluster $CLUSTER --services booking-service
  echo "[$(ts)] Tasks after redeploy (new IDs):"; tasks booking-service
  echo "[$(ts)] GET /bookings/$ID from the new containers:"
  curl -s -w '\nHTTP %{http_code}\n' "$ALB/bookings/$ID"
  ;;
failover)
  echo "== Failure/recovery: stop one booking-service task while traffic is running =="
  echo "[$(ts)] Tasks:"; tasks booking-service
  VICTIM=$(aws ecs list-tasks --cluster $CLUSTER --service-name booking-service --query 'taskArns[0]' --output text)
  ( for i in $(seq 1 40); do printf '%s %s\n' "$(ts)" "$(curl -s -o /dev/null -w '%{http_code}' "$ALB/bookings")"; sleep 1; done ) > /tmp/traffic.txt &
  sleep 3
  aws ecs stop-task --cluster $CLUSTER --task "$VICTIM" --reason "failure test" --query 'task.lastStatus' --output text >/dev/null
  echo "[$(ts)] STOPPED task ${VICTIM##*/}"
  wait
  echo "Requests during the failure (time, HTTP status):"; awk '{print $2}' /tmp/traffic.txt | sort | uniq -c
  echo "[$(ts)] Waiting for ECS to replace the task..."; aws ecs wait services-stable --cluster $CLUSTER --services booking-service
  echo "[$(ts)] Tasks after recovery:"; tasks booking-service
  aws ecs describe-services --cluster $CLUSTER --services booking-service \
    --query 'services[0].events[0:4].[createdAt,message]' --output text
  ;;
dependency)
  echo "== Failure/recovery: room-service completely down =="
  create '{"roomId":"room-002","studentName":"Before Outage","studentEmail":"before@example.com","checkInDate":"2027-03-01"}'
  BEFORE=$ID
  echo; aws ecs update-service --cluster $CLUSTER --service room-service --desired-count 0 --query 'service.desiredCount' --output text >/dev/null
  echo "[$(ts)] room-service scaled to 0 tasks"; sleep 45
  echo "-- browse rooms (room-service is down):"; curl -s -w '\nHTTP %{http_code}\n' "$ALB/rooms"
  echo "-- create booking (needs room-service):"; create '{"roomId":"room-002","studentName":"During Outage","studentEmail":"during@example.com","checkInDate":"2027-03-01"}'
  echo; echo "-- read existing booking (does NOT need room-service):"; curl -s -w '\nHTTP %{http_code}\n' "$ALB/bookings/$BEFORE"
  aws ecs update-service --cluster $CLUSTER --service room-service --desired-count 2 --query 'service.desiredCount' --output text >/dev/null
  echo "[$(ts)] room-service scaled back to 2 tasks"; aws ecs wait services-stable --cluster $CLUSTER --services room-service
  echo "-- after recovery:"; curl -s -o /dev/null -w 'GET /rooms HTTP %{http_code}\n' "$ALB/rooms"
  create '{"roomId":"room-002","studentName":"After Outage","studentEmail":"after@example.com","checkInDate":"2027-03-01"}'; echo
  ;;
*) echo "usage: $0 crud|database|persistence|failover|dependency"; exit 1 ;;
esac
