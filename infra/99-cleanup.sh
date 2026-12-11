#!/usr/bin/env bash
# Delete every billable resource created for this project, in dependency order.
# Usage (Cloud9): bash infra/99-cleanup.sh | tee evidence/outputs/19-cleanup.txt
# Add KEEP_IMAGES=1 to keep the ECR images.
set -uo pipefail
cd "$(dirname "$0")"; source ./config.sh

echo "== 1. ECS services and cluster =="
for s in room-service booking-service; do
  aws ecs update-service --cluster $CLUSTER --service $s --desired-count 0 >/dev/null 2>&1
  aws ecs delete-service --cluster $CLUSTER --service $s --force --query 'service.status' --output text 2>/dev/null
done
aws ecs wait services-inactive --cluster $CLUSTER --services room-service booking-service 2>/dev/null
aws ecs delete-cluster --cluster $CLUSTER --query 'cluster.status' --output text 2>/dev/null
for f in room-service booking-service; do
  for td in $(aws ecs list-task-definitions --family-prefix $f --query taskDefinitionArns --output text); do
    aws ecs deregister-task-definition --task-definition "$td" >/dev/null
  done
done

echo "== 2. Load balancer and target groups =="
ALB_ARN=$(aws elbv2 describe-load-balancers --names dorm-booking-alb --query 'LoadBalancers[0].LoadBalancerArn' --output text 2>/dev/null)
if [ -n "$ALB_ARN" ] && [ "$ALB_ARN" != "None" ]; then
  aws elbv2 delete-load-balancer --load-balancer-arn "$ALB_ARN"
  aws elbv2 wait load-balancers-deleted --load-balancer-arns "$ALB_ARN"
  echo "load balancer deleted"
fi
sleep 10
for tg in dorm-room-tg dorm-booking-tg; do
  arn=$(aws elbv2 describe-target-groups --names $tg --query 'TargetGroups[0].TargetGroupArn' --output text 2>/dev/null)
  [ -n "$arn" ] && [ "$arn" != "None" ] && aws elbv2 delete-target-group --target-group-arn "$arn" && echo "$tg deleted"
done

echo "== 3. RDS database (no final snapshot) =="
aws rds delete-db-instance --db-instance-identifier $DB_ID --skip-final-snapshot --delete-automated-backups \
  --query 'DBInstance.DBInstanceStatus' --output text 2>/dev/null
aws rds wait db-instance-deleted --db-instance-identifier $DB_ID 2>/dev/null && echo "database deleted"

echo "== 4. Security groups (after their network interfaces are released) =="
sleep 30
for sg in dorm-db-sg dorm-svc-sg dorm-alb-sg; do
  id=$(sg_id $sg)
  [ "$id" != "None" ] && aws ec2 delete-security-group --group-id "$id" && echo "$sg deleted"
done

echo "== 5. Logs, images and local secret =="
for g in /ecs/dorm-booking/room-service /ecs/dorm-booking/booking-service; do
  aws logs delete-log-group --log-group-name $g 2>/dev/null && echo "log group $g deleted"
done
if [ "${KEEP_IMAGES:-0}" != "1" ]; then
  for r in dorm-booking/room-service dorm-booking/booking-service; do
    aws ecr delete-repository --repository-name $r --force --query 'repository.repositoryName' --output text 2>/dev/null
  done
fi
rm -f "$DB_PASS_FILE" && echo "local DB password file removed"

echo "== Remaining project resources (should be empty) =="
aws ecs list-clusters --query 'clusterArns[?contains(@,`dorm`)]' --output text
aws elbv2 describe-load-balancers --query 'LoadBalancers[?contains(LoadBalancerName,`dorm`)].LoadBalancerName' --output text
aws rds describe-db-instances --query 'DBInstances[?contains(DBInstanceIdentifier,`dorm`)].DBInstanceIdentifier' --output text
echo "Done. Finally stop the Cloud9 environment (it auto-hibernates after 30 minutes) and end the lab session."
