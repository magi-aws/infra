#!/bin/bash
set -euo pipefail
export AWS_DEFAULT_REGION=ap-southeast-1
for key in master app engine token edge; do
    name=/trial/$key
    if ! aws ssm get-parameter --name "$name" --query Parameter.Name >/dev/null 2>&1; then
        value=$(openssl rand -hex 32)
        printf %s "$value" | aws ssm put-parameter --name "$name" --type SecureString \
            --value file:///dev/stdin --no-overwrite >/dev/null
    fi
done
