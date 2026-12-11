# Shared settings for the infra scripts (AWS Academy LabVPC, us-east-1).
# Sourced by the other scripts; contains no secrets.
export AWS_DEFAULT_REGION=us-east-1
export ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
export REGISTRY="$ACCOUNT.dkr.ecr.$AWS_DEFAULT_REGION.amazonaws.com"
export TAG=${TAG:-v2}

export VPC=vpc-001b41bc5253dccb4
export PUB1=subnet-04eb743232949811b    # Public Subnet1   10.16.10.0/24 us-east-1a
export PUB2=subnet-0e0375dfc3625f682    # Public Subnet2   10.16.20.0/24 us-east-1b
export PRIV1=subnet-0de01398df5e78891   # Private Subnet 1 10.16.30.0/24 us-east-1a
export PRIV2=subnet-00840a23bb61ca74c   # Private Subnet 2 10.16.40.0/24 us-east-1b
export CLOUD9_SG=sg-0239c5931993d8002   # Cloud9 host (admin access to the DB)

export DB_ID=dorm-booking-db
export DB_USER=admin
export CLUSTER=dorm-booking-cluster
export EXEC_ROLE_ARN="arn:aws:iam::$ACCOUNT:role/PipelineRole"  # lab-provided ECS task role

# The DB password is generated once on the Cloud9 host and kept outside the repo.
export DB_PASS_FILE="$HOME/.dorm-db-password"

sg_id() {  # sg_id <group-name>
  aws ec2 describe-security-groups --filters Name=vpc-id,Values=$VPC Name=group-name,Values="$1" \
    --query 'SecurityGroups[0].GroupId' --output text
}
