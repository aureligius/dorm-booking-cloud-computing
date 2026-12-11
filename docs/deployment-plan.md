# Deployment Plan and Status

Region `us-east-1` · AWS Academy *Microservices and CI/CD Pipeline Builder* lab · `LabVPC` (10.16.0.0/16)

## Phase 1: Week 12 (design and setup) ✅
| Step | Result |
|---|---|
| Cloud9 environment `dorm-booking-ide` (EC2 t3.small, Public Subnet1) | Docker host + IDE |
| Build both services, run on Docker network `dorm-net`, CRUD test over `localhost` | 2 containers, 4 CRUD operations verified |
| Private ECR repositories, images `v1` | Images published |

## Phase 2: Implementation (as built, 11 Dec 2026) ✅
| Step | Script | Result |
|---|---|---|
| Least-privilege security groups (ALB → services → DB) | `infra/01-network-db.sh` | `dorm-alb-sg`, `dorm-svc-sg`, `dorm-db-sg` |
| Amazon RDS for MySQL 8.4 in the private subnets (lab DB subnet group) | `infra/01-network-db.sh` | `dorm-booking-db`, db.t3.micro, encrypted, not public |
| Normalized schema (3NF, database per service) | created by the services on start | `roomdb`: dorms, rooms · `bookingdb`: students, bookings |
| Images `v2` (MySQL + TLS) pushed to ECR | `infra/02-images.sh` | `dorm-booking/*:v2` |
| ALB with path routing + 2 target groups (health check `/health`) | `infra/03-ecs-alb.sh` | `dorm-booking-alb`, internet-facing, 2 AZs |
| ECS cluster (Fargate), 2 services × 2 tasks, logs to CloudWatch | `infra/03-ecs-alb.sh` | 4 healthy tasks in us-east-1a and us-east-1b |
| Functional, persistence, failure/recovery tests | `infra/04-tests.sh` | all passed, see README section 6 |

## Not implemented (trade-offs, documented)
| Item | Reason | How it would be added |
|---|---|---|
| RDS Multi-AZ standby | doubles DB cost on a $40 budget | `aws rds modify-db-instance --multi-az` (DB subnet group already spans 2 AZs) |
| AWS Secrets Manager for the DB password | lab role for ECS cannot read secrets | ECS task definition `secrets` → Secrets Manager ARN |
| CodePipeline / CodeDeploy blue-green | time; deployment is scripted instead | pipeline: source → `docker build` → ECR → ECS deploy |
| HTTPS on the ALB | needs a domain + ACM certificate | ACM certificate + 443 listener, redirect 80 → 443 |
| Auto scaling of tasks | traffic is low in the demo | ECS service auto scaling on CPU / request count |

## Cost control (lab budget $40)
- Smallest sizes: Fargate 0.25 vCPU / 0.5 GB tasks, RDS db.t3.micro, 20 GB gp3.
- No NAT gateway (tasks use a public IP only to pull images; inbound blocked by security group).
- Everything is deleted with `infra/99-cleanup.sh` right after the demo; Cloud9 auto-hibernates after 30 minutes.
