# Dorm Booking System: Microservices on AWS (Track B)

A booking system for student dorms and boarding rooms near campus. Students browse rooms by
area and price and book a room; the system **never accepts more bookings than a room's
capacity** for overlapping dates.

It is built as **two Docker microservices** that run on **Amazon ECS (Fargate)** behind an
**Application Load Balancer**, store their data in **Amazon RDS for MySQL**, and are deployed
in the AWS Academy *Microservices and CI/CD Pipeline Builder* lab (`us-east-1`).

| | |
|---|---|
| Track | **B**: containers (Docker images in Amazon ECR, run by Amazon ECS) |
| Services | `room-service` (port 8081), `booking-service` (port 8082) |
| Database | Amazon RDS for MySQL 8.4: `roomdb` + `bookingdb`, normalized to 3NF |
| Public URL (while deployed) | `http://dorm-booking-alb-197023286.us-east-1.elb.amazonaws.com` (deleted after grading, see [Cleanup](#cleanup)) |

---

## 1. Architecture (as built)

![As-built architecture](docs/architecture.png)

**Request flow (create a booking)**
1. The student sends `POST /bookings` to the **Application Load Balancer** (port 80).
2. The ALB routes `/bookings*` to a healthy **booking-service** task in either Availability Zone.
3. booking-service asks **room-service** (through the ALB) for the room: does it exist, what are its capacity and price?
4. Under a per-room database lock (`GET_LOCK`), booking-service counts active bookings whose
   dates overlap. If the room is full it returns **409**; otherwise it saves the student and the booking in **RDS** and returns **201**.

### AWS services used and why

| Service | Used for | Why this choice (trade-off) |
|---|---|---|
| **Amazon ECS on AWS Fargate** | Runs 2 tasks of each service, one per AZ | No servers to manage; ECS restarts failed tasks automatically and registers them with the ALB. *Trade-off:* more setup than plain Docker on EC2, slightly higher cost per vCPU. |
| **Application Load Balancer** | Single public entry point, path routing `/rooms*` / `/bookings*`, health checks | Spreads traffic over 2 AZs and stops sending traffic to unhealthy tasks. *Trade-off:* hourly cost even when idle. |
| **Amazon RDS for MySQL 8.4** | Persistent, relational data | Relations, foreign keys and transactions fit bookings better than a key-value store (DynamoDB); AWS handles patching and backups. *Trade-off:* Single-AZ (`db.t3.micro`) to stay inside the $40 lab budget, so a whole-AZ failure needs a restore from backup instead of automatic failover. Production would enable **Multi-AZ**. |
| **Amazon ECR** | Private registry for the two images (`v1`, `v2`) | Stays inside AWS, encrypted (AES-256), scans images on push. |
| **Amazon VPC** (LabVPC) | 2 public + 2 private subnets over `us-east-1a` / `us-east-1b` | ALB and tasks in public subnets, database in private subnets with no internet route. |
| **Security groups** | Least-privilege chain | internet → ALB `:80` → services `:8081/8082` (only from the ALB SG) → RDS `:3306` (only from the service SG and the Cloud9 admin host). |
| **CloudWatch Logs** | Container logs | `/ecs/dorm-booking/room-service`, `/ecs/dorm-booking/booking-service` |
| **IAM** | Lab role `PipelineRole` as the ECS task execution role | Lets ECS pull from ECR and write logs; no access keys anywhere. |
| **AWS Cloud9** (EC2 t3.small) | Build host and admin terminal | Provided by the lab, already authenticated with temporary credentials. |

**Not used, on purpose:** Amazon S3 (the app stores records, not files; room photos would go to S3),
DynamoDB (relational data with foreign keys), read replicas (traffic too low to need them), NAT gateway
(costly; tasks use a public IP only to pull images, and their security group blocks all inbound traffic except from the ALB).

### Lab constraints and how they were handled
- `rds:CreateDBSubnetGroup` is not allowed → the lab's own DB subnet group in LabVPC is used (exactly Private Subnet 1 + 2).
- No `LabRole` and no Secrets Manager access for ECS → the DB password is **generated randomly on the Cloud9 host** (never typed, never printed, never committed) and passed to the tasks as an environment variable. Production would use **AWS Secrets Manager** with ECS `secrets`.

---

## 2. Data model (normalized, database per service)

![ERD](docs/erd.png)

| Database | Owner | Tables |
|---|---|---|
| `roomdb` | room-service | `dorms` (dorm_id PK, dorm_name, area) · `rooms` (room_id PK, **dorm_id FK → dorms**, room_type, price_per_month, capacity) |
| `bookingdb` | booking-service | `students` (student_id PK, student_name, student_email UNIQUE) · `bookings` (booking_id PK, **student_id FK → students**, room_id, check_in_date, duration_months, price_per_month, status, created_at, updated_at) |

- Each fact is stored once: dorm name/area only in `dorms`, student details only in `students`.
- Derived values are **not stored**: `checkOutDate` and `totalPrice` are calculated in SQL; `dormName` is read from room-service.
- `bookings.price_per_month` is the price *agreed at booking time*, a historical fact, so later price changes do not alter old bookings.
- `bookings.room_id` points to another service's database, so it is checked through the room-service API instead of a cross-database foreign key.

SQL: [`room-service/schema.sql`](room-service/schema.sql), [`room-service/seed.sql`](room-service/seed.sql), [`booking-service/schema.sql`](booking-service/schema.sql). Tables are created automatically when a service starts.

---

## 3. API endpoints

Base URL: the ALB address (port 80). Each service also answers on its own port inside the VPC.

### room-service (`:8081`)
| Method | Path | Result |
|---|---|---|
| GET | `/health` | 200 `{"status":"ok","database":"up"}` · 503 if the database is unreachable |
| GET | `/dorms` | 200 list of dorms |
| GET | `/rooms?area=Pogung&maxPrice=1000000` | 200 list of rooms (filters optional) · 400 bad `maxPrice` |
| GET | `/rooms/{roomId}` | 200 room · 404 unknown room |

### booking-service (`:8082`): CRUD for the **Booking** entity
| Operation | Method & path | Body | Success | Errors |
|---|---|---|---|---|
| **Create** | `POST /bookings` | `roomId`, `studentName`, `studentEmail`, `checkInDate` (YYYY-MM-DD), optional `durationMonths` (1–12) | **201** + booking | 400 invalid input · 404 room not found · **409 room full for these dates** · 503 room-service/DB unavailable |
| **Read** | `GET /bookings/{bookingId}` (list: `GET /bookings`) | none | **200** | 404 |
| **Update** | `PUT /bookings/{bookingId}` | any of `status` (`PENDING`/`CONFIRMED`/`CANCELLED`), `checkInDate`, `durationMonths` | **200** + booking | 400 · 404 · 409 (new dates or re-activation would overbook) |
| **Delete** | `DELETE /bookings/{bookingId}` | none | **204** | 404 |
| Related | `GET /students/{studentId}` | none | 200 student + their bookings | 404 |
| Health | `GET /health` | none | 200 / 503 | |

Example:
```bash
ALB=http://dorm-booking-alb-197023286.us-east-1.elb.amazonaws.com
curl -X POST $ALB/bookings -H 'Content-Type: application/json' \
  -d '{"roomId":"room-001","studentName":"Ani","studentEmail":"ani@example.com","checkInDate":"2027-01-15","durationMonths":6}'
```
```json
{"bookingId": "bkg-95b47e7d", "roomId": "room-001", "checkInDate": "2027-01-15", "checkOutDate": "2027-07-15",
 "durationMonths": 6, "pricePerMonth": 1200000, "totalPrice": 7200000, "status": "PENDING",
 "createdAt": "...", "updatedAt": "...",
 "student": {"studentId": "stu-2b397eb0", "studentName": "Ani", "studentEmail": "ani@example.com"}}
```

---

## 4. Repository layout
```
room-service/      app.py, db.py, schema.sql, seed.sql, requirements.txt, Dockerfile
booking-service/   app.py, db.py, schema.sql, requirements.txt, Dockerfile
infra/             config.sh, 01-network-db.sh, 02-images.sh, 03-ecs-alb.sh, 04-tests.sh, 99-cleanup.sh
scripts/           crud-test.sh, ecr-push.sh, build-run.sh (single-host Docker), inventory.sh
docs/              architecture.png, erd.png, deployment-plan.md
evidence/          outputs/ (command logs), screenshots/
docker-compose.local.yml   local development stack (MySQL + both services)
```
Dependencies: Python 3.12 (Alpine image) + `PyMySQL[rsa]==1.1.1` (see each `requirements.txt`).

---

## 5. Deployment (step by step)

Prerequisites: the AWS Academy lab is started, and a Cloud9 environment exists in **LabVPC / Public Subnet1**
(it already has Docker and AWS CLI with temporary credentials). All commands run in the Cloud9 terminal.

```bash
git clone https://github.com/aureligius/dorm-booking-cloud-computing.git
cd dorm-booking-cloud-computing
# If your LabVPC IDs differ, edit infra/config.sh first.

bash infra/01-network-db.sh   # security groups + RDS MySQL (private subnets); ~10 min
bash infra/02-images.sh       # docker build both services, push :v2 to ECR
bash infra/03-ecs-alb.sh      # ALB + target groups + ECS cluster, task definitions, 2 services x 2 tasks
                              # prints: APP URL: http://<alb-dns-name>
bash infra/04-tests.sh crud   # CRUD test through the ALB
```

Each script is idempotent (safe to re-run) and prints what it created. Redeploy after a code change:
`TAG=v3 bash infra/02-images.sh && TAG=v3 bash infra/03-ecs-alb.sh`.

### Run locally (no AWS)
```bash
docker compose -f docker-compose.local.yml up -d --build   # MySQL + both services
bash scripts/crud-test.sh
docker compose -f docker-compose.local.yml down -v
```
(The compose file uses a placeholder password `local-dev-only` for the throwaway local MySQL container only.)

---

## 6. Testing evidence

| Test | How | Result | Evidence |
|---|---|---|---|
| CRUD through the ALB | `infra/04-tests.sh crud` | 201 / 200 / 200 / 204; 409 overlap, 404 unknown room, 400 missing fields | `evidence/outputs/13-crud-alb.txt` |
| Normalized tables in RDS | `infra/04-tests.sh database` | 2 databases, 4 tables, 2 foreign keys, rows stored | `evidence/outputs/14-database.txt` |
| **Persistence** | create booking → force new deployment (all containers replaced) → read it | booking still returned (200) by new tasks | `evidence/outputs/15-persistence.txt` |
| **Failure / recovery (task)** | stop one booking-service task while sending 40 requests | **40 / 40 requests returned 200**; ECS started a replacement task | `evidence/outputs/16-failover.txt` |
| **Failure / recovery (dependency)** | scale room-service to 0, then back to 2 | create → 503 `room-service unavailable`, reading bookings still 200; full recovery afterwards | `evidence/outputs/17-dependency-failure.txt` |
| **Security** (from the internet) | `evidence/outputs/18-security-external.txt` | DB resolves to private IP 10.16.30.20, port 3306 unreachable; only ALB :80 answers; no keys/passwords in repo | `evidence/outputs/18-security-external.txt` |
| Concurrency (local) | 6 simultaneous bookings for a room with capacity 3 | exactly 3 × 201, 3 × 409 (no overbooking) | `evidence/outputs/09-local-concurrency.txt` |

Screenshots (`evidence/screenshots/`):

| File | Shows |
|---|---|
| `10-crud-through-alb.jpg` | CRUD test through the load balancer |
| `11-rds-tables-foreign-keys.jpg` | databases, tables, foreign keys and rows in RDS |
| `12-persistence-redeploy.png` | booking survives replacement of all booking-service tasks |
| `13-failover-task-stopped.png` | 40/40 requests succeed while a task is stopped; ECS replaces it |
| `14-dependency-failure-recovery.png` | room-service down → 503, bookings still readable, recovery; TLS cipher |
| `15-ecs-cluster-4-tasks.jpg` | ECS cluster: 2 services, 4 running tasks |
| `16-alb-targets-healthy-2az.jpg` | ALB target group: healthy targets in us-east-1a and us-east-1b |
| `17-rds-summary.jpg` / `18-rds-security-group.jpg` | RDS instance (MySQL, db.t3.micro, no internet access) and its security-group rules |
| `01`–`06` | week-12 setup (Cloud9, EC2, first containers, ECR `v1`) |

---

## 7. Security
- **Network:** only the ALB is public. Service ports accept traffic only from the ALB security group; the database only from the service security group (and the Cloud9 admin host) and is **not publicly accessible**, in private subnets.
- **Encryption:** RDS storage encrypted at rest; services connect to MySQL over **TLS** and verify the server certificate with the Amazon RDS CA bundle (`DB_SSL_CA`).
- **Credentials:** no AWS access keys in code or config; ECS uses an IAM role. The DB password is generated on the Cloud9 host (`~/.dorm-db-password`, mode 600) and never committed.
- **Containers:** small Alpine images, run as a non-root user; ECR scan on push.
- **Application:** all SQL uses parameterized queries; inputs are validated (dates, ranges, email, status values).

---

## Cleanup
After the evidence and demo video are recorded:
```bash
bash infra/99-cleanup.sh      # ECS services + cluster, ALB + target groups, RDS, security groups, log groups, ECR repos
```
Then stop the Cloud9 environment (or let it auto-hibernate after 30 minutes) and **end the lab session**.
Check in the console that no `dorm-*` load balancer, ECS cluster or RDS instance remains.
