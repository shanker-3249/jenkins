#!/usr/bin/env bash
# scripts/bootstrap-state.sh
# Run ONCE before the first `terraform init` to create the remote state backend.
# This script is idempotent — safe to re-run.

set -euo pipefail

REGION="${AWS_REGION:-us-east-1}"
BUCKET="cloud-deploy-demo-tfstate"
DYNAMODB_TABLE="cloud-deploy-demo-tflock"

echo "==> Creating S3 bucket: $BUCKET"
if aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  echo "    Bucket already exists, skipping."
else
  aws s3api create-bucket \
    --bucket "$BUCKET" \
    --region "$REGION" \
    $([ "$REGION" != "us-east-1" ] && echo "--create-bucket-configuration LocationConstraint=$REGION" || true)

  aws s3api put-bucket-versioning \
    --bucket "$BUCKET" \
    --versioning-configuration Status=Enabled

  aws s3api put-bucket-encryption \
    --bucket "$BUCKET" \
    --server-side-encryption-configuration '{
      "Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]
    }'

  aws s3api put-public-access-block \
    --bucket "$BUCKET" \
    --public-access-block-configuration \
      "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"

  echo "    Bucket created and secured."
fi

echo "==> Creating DynamoDB lock table: $DYNAMODB_TABLE"
if aws dynamodb describe-table --table-name "$DYNAMODB_TABLE" --region "$REGION" 2>/dev/null; then
  echo "    Table already exists, skipping."
else
  aws dynamodb create-table \
    --table-name "$DYNAMODB_TABLE" \
    --attribute-definitions AttributeName=LockID,AttributeType=S \
    --key-schema AttributeName=LockID,KeyType=HASH \
    --billing-mode PAY_PER_REQUEST \
    --region "$REGION"
  echo "    Table created."
fi

echo ""
echo "✅ Bootstrap complete."
echo "   Now update terraform/main.tf backend block with:"
echo "   bucket = \"$BUCKET\""
echo "   dynamodb_table = \"$DYNAMODB_TABLE\""
echo "   region = \"$REGION\""
