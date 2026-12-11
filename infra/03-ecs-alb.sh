#!/usr/bin/env bash
# Step 3: Application Load Balancer + ECS (Fargate) services, 2 tasks each across 2 AZs.
#   ALB :80  /rooms*, /dorms        -> room-service    (target group, port 8081)
#            /bookings*, /students* -> booking-service (target group, port 8082)
# Usage (Cloud9): bash infra/03-ecs-alb.sh | tee evidence/outputs/12-ecs-alb.txt
set -euo pipefail
cd "$(dirname "$0")"; source ./config.sh

ALB_SG=$(sg_id dorm-alb-sg); SVC_SG=$(sg_id dorm-svc-sg)
DB_HOST=$(aws rds describe-db-instances --db-instance-identifier $DB_ID \
  --query 'DBInstances[0].Endpoint.Address' --output text)
[ "$DB_HOST" != "None" ] || { echo "RDS endpoint not ready yet"; exit 1; }

# ---------- load balancer ----------
ALB_ARN=$(aws elbv2 describe-load-balancers --names dorm-booking-alb \
  --query 'LoadBalancers[0].LoadBalancerArn' --output text 2>/dev/null || true)
if [ -z "$ALB_ARN" ] || [ "$ALB_ARN" = "None" ]; then
  ALB_ARN=$(aws elbv2 create-load-balancer --name dorm-booking-alb --type application \
    --scheme internet-facing --subnets $PUB1 $PUB2 --security-groups $ALB_SG \
    --query 'LoadBalancers[0].LoadBalancerArn' --output text)
fi
ALB_DNS=$(aws elbv2 describe-load-balancers --load-balancer-arns $ALB_ARN \
  --query 'LoadBalancers[0].DNSName' --output text)

target_group() {  # target_group <name> <port>
  local arn
  arn=$(aws elbv2 describe-target-groups --names "$1" \
    --query 'TargetGroups[0].TargetGroupArn' --output text 2>/dev/null || true)
  if [ -z "$arn" ] || [ "$arn" = "None" ]; then
    arn=$(aws elbv2 create-target-group --name "$1" --protocol HTTP --port "$2" \
      --vpc-id $VPC --target-type ip --health-check-path /health \
      --health-check-interval-seconds 15 --healthy-threshold-count 2 --unhealthy-threshold-count 2 \
      --query 'TargetGroups[0].TargetGroupArn' --output text)
    aws elbv2 modify-target-group-attributes --target-group-arn "$arn" \
      --attributes Key=deregistration_delay.timeout_seconds,Value=15 >/dev/null
  fi
  echo "$arn"
}
TG_ROOM=$(target_group dorm-room-tg 8081)
TG_BOOKING=$(target_group dorm-booking-tg 8082)

LISTENER=$(aws elbv2 describe-listeners --load-balancer-arn $ALB_ARN \
  --query 'Listeners[0].ListenerArn' --output text)
if [ "$LISTENER" = "None" ]; then
  LISTENER=$(aws elbv2 create-listener --load-balancer-arn $ALB_ARN --protocol HTTP --port 80 \
    --default-actions '[{"Type":"fixed-response","FixedResponseConfig":{"StatusCode":"404","ContentType":"application/json","MessageBody":"{\"error\": \"route not found\"}"}}]' \
    --query 'Listeners[0].ListenerArn' --output text)
  aws elbv2 create-rule --listener-arn $LISTENER --priority 10 \
    --conditions 'Field=path-pattern,Values=/rooms,/rooms/*,/dorms' \
    --actions Type=forward,TargetGroupArn=$TG_ROOM >/dev/null
  aws elbv2 create-rule --listener-arn $LISTENER --priority 20 \
    --conditions 'Field=path-pattern,Values=/bookings,/bookings/*,/students/*' \
    --actions Type=forward,TargetGroupArn=$TG_BOOKING >/dev/null
fi

# ---------- ECS cluster + task definitions ----------
aws ecs create-cluster --cluster-name $CLUSTER --query 'cluster.status' --output text

DB_PASSWORD=$(cat "$DB_PASS_FILE")
task_def() {  # task_def <service> <port> <db-name> [extra env json]
  cat > /tmp/td-$1.json <<EOF
{
  "family": "$1",
  "requiresCompatibilities": ["FARGATE"],
  "networkMode": "awsvpc",
  "cpu": "256", "memory": "512",
  "executionRoleArn": "$EXEC_ROLE_ARN",
  "containerDefinitions": [{
    "name": "$1",
    "image": "$REGISTRY/dorm-booking/$1:$TAG",
    "essential": true,
    "portMappings": [{"containerPort": $2, "protocol": "tcp"}],
    "environment": [
      {"name": "DB_HOST", "value": "$DB_HOST"},
      {"name": "DB_USER", "value": "$DB_USER"},
      {"name": "DB_PASSWORD", "value": "$DB_PASSWORD"},
      {"name": "DB_NAME", "value": "$3"},
      {"name": "DB_SSL_CA", "value": "/app/rds-ca.pem"}${4:-}
    ],
    "logConfiguration": {"logDriver": "awslogs", "options": {
      "awslogs-group": "/ecs/dorm-booking/$1", "awslogs-region": "$AWS_DEFAULT_REGION",
      "awslogs-stream-prefix": "ecs", "awslogs-create-group": "true"}}
  }]
}
EOF
  aws ecs register-task-definition --cli-input-json file:///tmp/td-$1.json \
    --query 'taskDefinition.[family,revision]' --output text
  rm -f /tmp/td-$1.json   # contains the DB password
}
task_def room-service 8081 roomdb
# booking-service reaches room-service through the load balancer.
task_def booking-service 8082 bookingdb ", {\"name\": \"ROOM_SERVICE_URL\", \"value\": \"http://$ALB_DNS\"}"

# ---------- ECS services: 2 tasks each, spread over us-east-1a and us-east-1b ----------
service() {  # service <name> <port> <target-group-arn>
  local net="awsvpcConfiguration={subnets=[$PUB1,$PUB2],securityGroups=[$SVC_SG],assignPublicIp=ENABLED}"
  if aws ecs describe-services --cluster $CLUSTER --services "$1" \
       --query 'services[?status==`ACTIVE`].serviceName' --output text | grep -q "$1"; then
    aws ecs update-service --cluster $CLUSTER --service "$1" --task-definition "$1" \
      --force-new-deployment --query 'service.serviceName' --output text
  else
    aws ecs create-service --cluster $CLUSTER --service-name "$1" --task-definition "$1" \
      --desired-count 2 --launch-type FARGATE --network-configuration "$net" \
      --load-balancers "targetGroupArn=$3,containerName=$1,containerPort=$2" \
      --health-check-grace-period-seconds 60 \
      --query 'service.serviceName' --output text
  fi
}
service room-service 8081 $TG_ROOM
service booking-service 8082 $TG_BOOKING

echo "== Waiting for both services to become stable (a few minutes) =="
aws ecs wait services-stable --cluster $CLUSTER --services room-service booking-service
aws ecs describe-services --cluster $CLUSTER --services room-service booking-service \
  --query 'services[].{service:serviceName,desired:desiredCount,running:runningCount,taskDef:taskDefinition}' --output table
for tg in $TG_ROOM $TG_BOOKING; do
  aws elbv2 describe-target-health --target-group-arn $tg \
    --query 'TargetHealthDescriptions[].[Target.Id,Target.AvailabilityZone,TargetHealth.State]' --output text
done
echo "APP URL: http://$ALB_DNS"
