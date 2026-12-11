# Base image from Amazon ECR Public (avoids Docker Hub pull rate limits on EC2)
FROM public.ecr.aws/docker/library/python:3.12-alpine
WORKDIR /app

# Dependencies first, so this layer is cached between code changes
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Amazon RDS CA bundle: lets the app verify the database's TLS certificate
RUN wget -qO /app/rds-ca.pem https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem

COPY app.py db.py schema.sql seed.sql ./
ENV PORT=8081 PYTHONUNBUFFERED=1
EXPOSE 8081

# Run as a non-root user
RUN adduser -D appuser
USER appuser
CMD ["python", "app.py"]
