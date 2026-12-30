#!/usr/bin/env bash
# usage: stack.sh preview|apply|delete NAME [CONFIRM]. stacks/NAME.yml describes the stack magi-NAME on AWS.
set -euo pipefail
action=${1:?} short=${2:?} confirm=${3:-}
[[ $short =~ ^[a-z][a-z0-9-]+$ ]] || { echo "Invalid stack name." >&2; exit 2; }
# The AWS roles only reach stacks with this prefix.
name="magi-$short"
file="$(dirname "$0")/../stacks/$short.yml"
: "${STACKS_BUILDER_ARN:?}"

status() { aws cloudformation describe-stacks --stack-name "$name" --query 'Stacks[0].StackStatus' --output text 2>/dev/null || true; }

# Creates a change set, shows it and leaves its name in $change. Empty means nothing would change.
propose() {
  local before kind=UPDATE parameters='[]' reason
  before=$(status)
  [[ -z $before || $before == REVIEW_IN_PROGRESS ]] && kind=CREATE
  if [[ $kind == UPDATE ]]; then
    # Keep every value the stack already has, secrets included. New parameters take their default.
    parameters=$(jq -n --argjson has "$(aws cloudformation describe-stacks --stack-name "$name" --query 'Stacks[0].Parameters[].ParameterKey' --output json | jq '. // []')" \
      --argjson wants "$(aws cloudformation get-template-summary --template-body "file://$file" --query 'Parameters[].ParameterKey' --output json | jq '. // []')" \
      '[$wants[] | select(. as $key | $has | index($key)) | {ParameterKey: ., UsePreviousValue: true}]')
  fi
  change="github-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
  aws cloudformation create-change-set --stack-name "$name" --change-set-name "$change" --change-set-type "$kind" \
    --template-body "file://$file" --parameters "$parameters" --capabilities CAPABILITY_IAM --role-arn "$STACKS_BUILDER_ARN" > /dev/null
  if ! aws cloudformation wait change-set-create-complete --stack-name "$name" --change-set-name "$change" 2>/dev/null; then
    reason=$(aws cloudformation describe-change-set --stack-name "$name" --change-set-name "$change" --query StatusReason --output text)
    aws cloudformation delete-change-set --stack-name "$name" --change-set-name "$change"
    change=
    [[ $reason == *"didn't contain changes"* || $reason == *"No updates are to be performed"* ]] || { echo "$reason" >&2; exit 1; }
    echo "$name: nothing to change." | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
    return
  fi
  { echo "### $name ($kind)"; echo "| Action | Resource | Type | Replaced |"; echo "| --- | --- | --- | --- |"
    aws cloudformation describe-change-set --stack-name "$name" --change-set-name "$change" --query 'Changes[].ResourceChange' --output json |
      jq -r '.[] | "| \(.Action) | \(.LogicalResourceId) | \(.ResourceType) | \(.Replacement // "-") |"'
  } | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
}

case $action in
  preview)
    propose
    [[ -z $change ]] || aws cloudformation delete-change-set --stack-name "$name" --change-set-name "$change"
    # A first preview leaves an empty shell behind.
    [[ $(status) != REVIEW_IN_PROGRESS ]] || aws cloudformation delete-stack --stack-name "$name" --role-arn "$STACKS_BUILDER_ARN" ;;
  apply)
    propose
    [[ -n $change ]] || exit 0
    aws cloudformation execute-change-set --stack-name "$name" --change-set-name "$change"
    for _ in {1..120}; do
      sleep "${POLL_SECONDS:-10}"; state=$(status)
      case $state in
        CREATE_COMPLETE|UPDATE_COMPLETE) echo "$name: $state"; exit 0 ;;
        *_IN_PROGRESS) ;;
        *) aws cloudformation describe-stack-events --stack-name "$name" --output text \
             --query "StackEvents[?contains(ResourceStatus,'FAILED')].[LogicalResourceId,ResourceStatusReason]" | head -10 >&2
           echo "$name: $state" >&2; exit 1 ;;
      esac
    done
    echo "$name is still working. Check the CloudFormation console." >&2; exit 1 ;;
  delete)
    [[ $confirm == "$short" ]] || { echo "Type $short in the confirm box to delete it." >&2; exit 2; }
    # CloudFormation itself refuses when termination protection is on.
    aws cloudformation delete-stack --stack-name "$name" --role-arn "$STACKS_BUILDER_ARN"
    aws cloudformation wait stack-delete-complete --stack-name "$name"
    echo "$name: deleted." | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}" ;;
  *) echo "Use preview, apply or delete." >&2; exit 2 ;;
esac
