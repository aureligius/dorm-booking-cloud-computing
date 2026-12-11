#!/usr/bin/env bash
# Step 1: security groups (least privilege chain) + RDS MySQL in private subnets.
#   internet -> ALB :80 -> services :8081/:8082 -> RDS :3306
# Usage (Cloud9): bash infra/01-network-db.sh | tee evidence/outputs/10-network-db.txt
set -euo pipefail
cd "$(dirname "$0")"; source ./config.sh

make_sg() {  # make_sg <name> <description>
  local id; id=$(sg_id "$1")
  if [ "$id" = "None" ]; then
    id=$(aws ec2 create-security-group --vpc-id $VPC --group-name "$1" --description "$2" \
      --tag-specifications "ResourceType=security-group,Tags=[{Key=Name,Value=$1}]" --query GroupId --output text)
  fi
  echo "$id"
}
allow() {  # allow <sg> <port> <source-sg|cidr>
  if [[ $3 == sg-* ]]; then src=(--source-group "$3"); else src=(--cidr "$3"); fi
  aws ec2 authorize-security-group-ingress --group-id "$1" --protocol tcp --port "$2" "${src[@]}" \
    >/dev/null 2>&1 || true   # rule already exists
}

ALB_SG=$(make_sg dorm-alb-sg "Public HTTP to the load balancer")
SVC_SG=$(make_sg dorm-svc-sg "ECS tasks: only from the load balancer")
DB_SG=$(make_sg dorm-db-sg "MySQL: only from the services and the Cloud9 admin host")

allow $ALB_SG 80   0.0.0.0/0
allow $SVC_SG 8081 $ALB_SG
allow $SVC_SG 8082 $ALB_SG
allow $DB_SG  3306 $SVC_SG
allow $DB_SG  3306 $CLOUD9_SG

echo "== Security groups =="
aws ec2 describe-security-groups --group-ids $ALB_SG $SVC_SG $DB_SG \
  --query 'SecurityGroups[].{name:GroupName,id:GroupId,inbound:IpPermissions[].{port:FromPort,from:join(`,`,[IpRanges[].CidrIp,UserIdGroupPairs[].GroupId][])}}' \
  --output json

echo "== DB subnet group (private subnets, 2 AZs) =="
# The lab does not allow rds:CreateDBSubnetGroup; it provides one in LabVPC
# that covers exactly Private Subnet 1 (us-east-1a) and Private Subnet 2 (us-east-1b).
DB_SUBNET_GROUP=$(aws rds describe-db-subnet-groups   --query "DBSubnetGroups[?VpcId=='$VPC'].DBSubnetGroupName | [0]" --output text)
echo "$DB_SUBNET_GROUP"
aws rds describe-db-subnet-groups --db-subnet-group-name "$DB_SUBNET_GROUP"   --query 'DBSubnetGroups[0].Subnets[].[SubnetIdentifier,SubnetAvailabilityZone.Name]' --output text

echo "== RDS MySQL =="
if [ ! -s "$DB_PASS_FILE" ]; then
  # Random password, never printed and never committed.
  (umask 077; openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 24 > "$DB_PASS_FILE")
fi
if aws rds describe-db-instances --db-instance-identifier $DB_ID >/dev/null 2>&1; then
  echo "(already exists)"
else
  aws rds create-db-instance --db-instance-identifier $DB_ID \
    --engine mysql --db-instance-class db.t3.micro \
    --allocated-storage 20 --storage-type gp3 --storage-encrypted \
    --master-username $DB_USER --master-user-password "$(cat "$DB_PASS_FILE")" \
    --db-subnet-group-name "$DB_SUBNET_GROUP" --vpc-security-group-ids $DB_SG \
    --no-publicly-accessible --no-multi-az --backup-retention-period 1 \
    --tags Key=Project,Value=dorm-booking \
    --query 'DBInstance.[DBInstanceIdentifier,DBInstanceStatus]' --output text
fi
aws rds describe-db-instances --db-instance-identifier $DB_ID \
  --query 'DBInstances[0].{status:DBInstanceStatus,engine:Engine,version:EngineVersion,class:DBInstanceClass,multiAZ:MultiAZ,public:PubliclyAccessible,encrypted:StorageEncrypted,subnetGroup:DBSubnetGroup.DBSubnetGroupName}' \
  --output table
