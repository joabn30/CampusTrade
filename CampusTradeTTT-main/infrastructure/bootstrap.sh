#!/bin/bash
set -Eeuo pipefail

trap 'echo "BOOTSTRAP FAILED at line $LINENO: $BASH_COMMAND"' ERR

REGION="us-east-2"
ECR_REPOSITORY="campustrade"

# IMPORTANT:
# Set this to the commit SHA tag published by the successful CI pipeline.
#IMAGE_TAG="f05aca926049e4c508f636f37de94ea030ef463c"
IMAGE_TAG="__IMAGE_TAG__"
ACCOUNT_ID=$(aws sts get-caller-identity \
  --query Account \
  --output text)

ECR_REGISTRY="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"
IMAGE_URI="${ECR_REGISTRY}/${ECR_REPOSITORY}:${IMAGE_TAG}"

APP_DIR="/opt/campustrade"

echo "=== STEP 1: Installing required packages ==="
dnf install -y docker awscli

echo "=== STEP 2: Starting Docker ==="
systemctl enable --now docker
usermod -aG docker ec2-user

echo "=== STEP 3: Verifying Docker ==="
docker --version

echo "=== STEP 4: Authenticating Docker to Amazon ECR ==="
aws ecr get-login-password --region "$REGION" | \
  docker login \
    --username AWS \
    --password-stdin "$ECR_REGISTRY"

echo "=== STEP 5: Pulling CampusTrade image from ECR ==="
echo "Deploying image: $IMAGE_URI"
docker pull "$IMAGE_URI"

echo "=== STEP 6: Retrieving database configuration from SSM ==="

DB_HOST=$(aws ssm get-parameter \
  --name "/campustrade/db/host" \
  --query "Parameter.Value" \
  --output text \
  --region "$REGION")

DB_USER=$(aws ssm get-parameter \
  --name "/campustrade/db/user" \
  --query "Parameter.Value" \
  --output text \
  --region "$REGION")

DB_PASSWORD=$(aws ssm get-parameter \
  --name "/campustrade/db/password" \
  --with-decryption \
  --query "Parameter.Value" \
  --output text \
  --region "$REGION")

DB_NAME=$(aws ssm get-parameter \
  --name "/campustrade/db/name" \
  --query "Parameter.Value" \
  --output text \
  --region "$REGION")

echo "=== STEP 7: Creating runtime environment ==="

mkdir -p "$APP_DIR"

cat > "$APP_DIR/.env.docker" <<EOF
DB_HOST=$DB_HOST
DB_USER=$DB_USER
DB_PASSWORD=$DB_PASSWORD
DB_NAME=$DB_NAME
EOF

chmod 600 "$APP_DIR/.env.docker"

echo "=== STEP 8: Starting CampusTrade container ==="

docker rm -f campustrade 2>/dev/null || true

docker run -d \
  --name campustrade \
  --restart unless-stopped \
  -p 8080:80 \
  --env-file "$APP_DIR/.env.docker" \
  "$IMAGE_URI"

echo "=== STEP 9: Checking running container ==="
docker ps --filter "name=campustrade"

echo "=== STEP 10: Testing CampusTrade locally ==="

for attempt in {1..12}; do
  if curl --fail --silent --show-error http://localhost:8080/ > /dev/null; then
    echo "CampusTrade is responding on port 8080."
    echo "Deployed image: $IMAGE_URI"
    echo "=== BOOTSTRAP COMPLETED SUCCESSFULLY ==="
    exit 0
  fi

  echo "CampusTrade not ready yet. Attempt ${attempt}/12..."
  sleep 5
done

echo "CampusTrade failed local health check."

docker ps -a --filter "name=campustrade" || true
docker logs --tail=100 campustrade || true

exit 1
