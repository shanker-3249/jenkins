#!/usr/bin/env bash
# scripts/setup-oidc.sh
# Creates the IAM OIDC provider + role that GitHub Actions uses via keyless auth.
# Run once per AWS account. Outputs the role ARN to store as AWS_ROLE_ARN secret.

set -euo pipefail

GITHUB_ORG="YOUR_GITHUB_ORG"          # <-- change this
GITHUB_REPO="YOUR_GITHUB_REPO"        # <-- change this
ROLE_NAME="cloud-deploy-demo-github-actions"
POLICY_ARN="arn:aws:iam::aws:policy/PowerUserAccess"  # tighten in production

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
OIDC_URL="https://token.actions.githubusercontent.com"
OIDC_THUMBPRINT="6938fd4d98bab03faadb97b34396831e3780aea1"

echo "==> Account: $ACCOUNT_ID"

# Create OIDC provider (idempotent)
if aws iam get-open-id-connect-provider \
    --open-id-connect-provider-arn "arn:aws:iam::${ACCOUNT_ID}:oidc-provider/token.actions.githubusercontent.com" \
    2>/dev/null; then
  echo "==> OIDC provider already exists."
else
  echo "==> Creating OIDC provider…"
  aws iam create-open-id-connect-provider \
    --url "$OIDC_URL" \
    --client-id-list "sts.amazonaws.com" \
    --thumbprint-list "$OIDC_THUMBPRINT"
fi

# Trust policy — scoped to the specific repo + main branch
TRUST_POLICY=$(cat <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::${ACCOUNT_ID}:oidc-provider/token.actions.githubusercontent.com"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "token.actions.githubusercontent.com:aud": "sts.amazonaws.com"
        },
        "StringLike": {
          "token.actions.githubusercontent.com:sub": "repo:${GITHUB_ORG}/${GITHUB_REPO}:*"
        }
      }
    }
  ]
}
EOF
)

echo "==> Creating IAM role: $ROLE_NAME"
ROLE_ARN=$(aws iam create-role \
  --role-name "$ROLE_NAME" \
  --assume-role-policy-document "$TRUST_POLICY" \
  --description "GitHub Actions OIDC role for cloud-deploy-demo" \
  --query "Role.Arn" \
  --output text 2>/dev/null || \
  aws iam get-role --role-name "$ROLE_NAME" --query "Role.Arn" --output text)

aws iam attach-role-policy \
  --role-name "$ROLE_NAME" \
  --policy-arn "$POLICY_ARN"

echo ""
echo "✅ OIDC setup complete."
echo ""
echo "   Add this as a GitHub Actions secret:"
echo "   Name:  AWS_ROLE_ARN"
echo "   Value: $ROLE_ARN"
