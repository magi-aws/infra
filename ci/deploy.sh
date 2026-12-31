#!/usr/bin/env bash
set -euo pipefail

[[ $COMPONENT =~ ^(app-(network|storage|database|images|loadbalancer|signin|iam|servers|containers)|llm-(storage|iam|registry))$ ]] || { echo 'Unknown component' >&2; exit 1; }
stack="iac-generator-prod-$COMPONENT"
source images/versions.env
release="${APP_SHA:0:7}-${ENGINE_SHA:0:7}"
parameters=()
case $COMPONENT in
  app-servers|app-containers) parameters=(--parameters "ParameterKey=Release,ParameterValue=$release") ;;
esac
change="deploy-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}"
account=$(cut -d: -f5 <<< "$BUILDER_ARN")
[[ $account =~ ^[0-9]{12}$ ]] || { echo 'Check CLOUDFORMATION_ROLE_ARN' >&2; exit 1; }

summary() { tee -a "$GITHUB_STEP_SUMMARY"; }
cfn() {
  local command=$1
  shift
  aws cloudformation "$command" --stack-name "$stack" "$@"
}

# Only a missing stack is safe to treat as absent.
lookup() {
  local response
  if response=$(cfn describe-stacks --output json 2>&1); then
    jq -er '.Stacks[0]' <<< "$response"
  elif [[ $response == *ValidationError*"Stack with id $stack does not exist"* ]]; then
    echo '{}'
  else
    echo "$response" >&2
    return 1
  fi
}

delete_stack() {
  cfn delete-stack --role-arn "$BUILDER_ARN"
  aws cloudformation wait stack-delete-complete --stack-name "$stack"
}

cleanup_plan() {
  cfn delete-change-set --change-set-name "$change"
  # A CREATE change set reserves the stack name even after the plan is gone.
  if [[ $kind == CREATE ]]; then
    local state
    state=$(lookup)
    if [[ $(jq -r .StackStatus <<< "$state") == REVIEW_IN_PROGRESS ]]; then
      delete_stack
    fi
  fi
}

plan() {
  local state details reason
  state=$(lookup)
  case $(jq -r .StackStatus <<< "$state") in
    null|REVIEW_IN_PROGRESS) kind=CREATE ;;
    CREATE_COMPLETE|UPDATE_COMPLETE|UPDATE_ROLLBACK_COMPLETE) kind=UPDATE ;;
    *) echo 'Check stack events and finish cleanup before retrying.' >&2; return 1 ;;
  esac
  cfn create-change-set --change-set-name "$change" --change-set-type "$kind" \
    --role-arn "$BUILDER_ARN" --capabilities CAPABILITY_NAMED_IAM \
    "${parameters[@]}" --template-body "file://stacks/${COMPONENT/-//}.yml" >/dev/null
  trap cleanup_plan EXIT
  if ! aws cloudformation wait change-set-create-complete --stack-name "$stack" \
    --change-set-name "$change" 2>/dev/null; then
    details=$(cfn describe-change-set --change-set-name "$change" --output json)
    reason=$(jq -r '.StatusReason' <<< "$details")
    if [[ $kind == UPDATE && $(jq -r .Status <<< "$details") == FAILED &&
          ( $reason == *"didn't contain changes"* || $reason == *"No updates are to be performed"* ) ]]; then
      echo 'No changes.' | summary
      echo 'PLAN=NONE' >> "$GITHUB_ENV"
      return
    fi
    echo "$reason" >&2
    return 1
  fi
  cfn describe-change-set --change-set-name "$change" --output json |
    jq -r '"## Planned changes", "| Action | Resource | Type | Replacement |", "|---|---|---|---|",
      (.Changes[].ResourceChange | "| \(.Action) | \(.LogicalResourceId) | \(.ResourceType) | \(.Replacement // "-") |")' | summary
  if [[ $ACTION == apply ]]; then
    echo "PLAN=$kind" >> "$GITHUB_ENV"
    trap - EXIT
  fi
}

create() {
  if [[ $PLAN == NONE ]]; then return 0; fi
  if ! cfn execute-change-set --change-set-name "$change" ||
     ! aws cloudformation wait "stack-${PLAN,,}-complete" --stack-name "$stack"; then
    cfn describe-stack-events --output json |
      jq -r '.StackEvents[] | select(.ResourceStatus | endswith("_FAILED")) |
        [.LogicalResourceId, .ResourceStatus, .ResourceStatusReason] | @tsv'
    return 1
  fi
}

outputs() {
  cfn list-stack-resources --output json |
    jq -r '"## Resources", "| Resource | Type | Physical ID | Status |", "|---|---|---|---|",
      (.StackResourceSummaries[] | "| \(.LogicalResourceId) | \(.ResourceType) | \(.PhysicalResourceId) | \(.ResourceStatus) |")' | summary
  cfn describe-stacks --output json |
    jq -r '"## Outputs", "| Name | Value |", "|---|---|",
      (.Stacks[0].Outputs[] | "| \(.OutputKey) | \(.OutputValue) |")' | summary
}

# Create the database accounts and tables before the first container starts.
setup_database() {
  local task cluster arn code
  task=$(aws cloudformation describe-stacks --stack-name iac-generator-prod-app-servers \
    --query "Stacks[0].Outputs[?OutputKey=='DatabaseSetup'].OutputValue" --output text)
  cluster=iac-generator-prod
  for _ in {1..30}; do
    if (( $(aws ecs list-container-instances --cluster "$cluster" --query 'length(containerInstanceArns)') > 0 )); then break; fi
    sleep 10
  done
  arn=$(aws ecs run-task --cluster "$cluster" --task-definition "$task" --launch-type EC2 --query 'tasks[0].taskArn' --output text)
  [[ $arn == arn:* ]] || { echo 'The setup task did not start.' >&2; return 1; }
  aws ecs wait tasks-stopped --cluster "$cluster" --tasks "$arn"
  code=$(aws ecs describe-tasks --cluster "$cluster" --tasks "$arn" --query 'tasks[0].containers[0].exitCode' --output text)
  [[ $code == 0 ]] || { echo "Database setup ended with $code. See the setup log." >&2; return 1; }
  echo 'Database accounts and tables are ready.' | summary
}

empty_bucket() {
  local bucket=$1 result
  [[ $bucket == iac-generator-prod-*"-$account-$AWS_REGION" ]] || { echo 'Unexpected bucket name.' >&2; return 1; }
  # Fetch the first page again after deleting it, including any delete markers.
  while true; do
    aws s3api list-object-versions --bucket "$bucket" --expected-bucket-owner "$account" \
      --no-paginate --max-keys 1000 --output json |
      jq -c '{Objects: [(.Versions[]?, .DeleteMarkers[]?) | {Key, VersionId}], Quiet: true}' > "$batch"
    if jq -e '.Objects | length == 0' "$batch" >/dev/null; then break; fi
    result=$(aws s3api delete-objects --bucket "$bucket" --expected-bucket-owner "$account" \
      --delete "file://$batch" --output json)
    if [[ -n $result ]] && jq -e '.Errors | length > 0' <<< "$result" >/dev/null; then
      echo 'Some versions could not be deleted.' >&2
      return 1
    fi
  done
}

empty_buckets() {
  local state bucket
  state=$(lookup)
  # Use a file so a page of long keys cannot exceed the shell argument limit.
  batch=$(mktemp)
  trap 'rm -f "$batch"' EXIT
  while read -r bucket; do
    empty_bucket "$bucket"
  done < <(jq -r '.Outputs[]? | select(.OutputKey | endswith("BucketName")) | .OutputValue' <<< "$state")
}

case "$1" in
  plan) plan ;;
  apply) create ;;
  outputs) outputs ;;
  database) setup_database ;;
  empty) empty_buckets ;;
  delete)
    state=$(lookup)
    if [[ $state != '{}' ]]; then delete_stack; fi
    echo 'Stack removed or already absent.' | summary ;;
  *) exit 2 ;;
esac
