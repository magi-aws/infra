"""Prepare one staging change set. Only the separate, protected deployment job can execute it."""
import json
import os
from pathlib import Path
import re

STACK = "magi-runtime-staging"
AWS_DIR = Path(__file__).resolve().parents[1] / "aws"
IMAGES = {"FrontendImage": "magi/web", "BackendImage": "magi/backend", "EngineImage": "magi/engine"}


def pinned_images(ecr, account, region, app_tag, agent_tag):
    result = {}
    for name, repo in IMAGES.items():
        tag = agent_tag if name == "EngineImage" else app_tag
        if not tag:
            continue
        if not re.fullmatch(r"[a-f0-9]{40}-[0-9]+-[0-9]+", tag):
            raise ValueError("Expected a release tag from the app or agent workflow")
        image, = ecr.describe_images(registryId=account, repositoryName=repo, imageIds=[{"imageTag": tag}])["imageDetails"]
        digest = image["imageDigest"]
        if not re.fullmatch(r"sha256:[a-f0-9]{64}", digest):
            raise ValueError("Invalid digest returned by ECR")
        result[name] = f"{account}.dkr.ecr.{region}.amazonaws.com/{repo}@{digest}"
    return result


def prepare_request(stack, images, update_runtime, role, release):
    if stack is None and (not update_runtime or set(images) != set(IMAGES)):
        raise ValueError("First release requires both tags and update_runtime")
    if stack and stack["StackStatus"] not in {"CREATE_COMPLETE", "UPDATE_COMPLETE", "UPDATE_ROLLBACK_COMPLETE"}:
        raise ValueError("Resolve the current stack state before planning a release")
    if not images and not update_runtime:
        raise ValueError("Choose an app tag, an agent tag or update_runtime")
    request = dict(StackName=STACK, ChangeSetName=release, RoleARN=role,
                   ChangeSetType="UPDATE" if stack else "CREATE", Capabilities=["CAPABILITY_IAM"])
    previous = {p["ParameterKey"] for p in stack["Parameters"]} if stack else set()
    values = dict(images)
    if update_runtime:
        config = json.loads((AWS_DIR / "staging.json").read_text())
        settings = config["Parameters"]
        if (set(config) != {"Parameters"} or set(settings) & set(IMAGES)
                or not settings["DatabaseUrlSecret"].startswith("arn:aws:secretsmanager:")
                or not settings["EngineDatabaseUrlSecret"].startswith("arn:aws:secretsmanager:")
                or settings["DatabaseUrlSecret"] == settings["EngineDatabaseUrlSecret"]):
            raise ValueError("Use the staging config example with a secret ARN and no image overrides")
        values.update(settings)
        request["TemplateBody"] = (AWS_DIR / "runtime.yml").read_text()
        previous &= set(IMAGES)
    else:
        request["UsePreviousTemplate"] = True
        if not set(IMAGES) <= previous:
            raise ValueError("Expected a MAGI runtime stack with three image parameters")
    request["Parameters"] = [
        {"ParameterKey": name, "ParameterValue": values[name]} if name in values
        else {"ParameterKey": name, "UsePreviousValue": True}
        for name in sorted(previous | set(values))
    ]
    return request


def main():
    import boto3
    from botocore.exceptions import ClientError, WaiterError

    cf = boto3.client("cloudformation")
    try:
        stack, = cf.describe_stacks(StackName=STACK)["Stacks"]
    except ClientError as exc:
        error = exc.response["Error"]
        if error["Code"] != "ValidationError" or "does not exist" not in error["Message"]:
            raise
        stack = None
    env = os.environ
    images = pinned_images(boto3.client("ecr"), env["AWS_ACCOUNT_ID"], env["AWS_REGION"],
                           env["APP_TAG"], env["AGENT_TAG"])
    request = prepare_request(stack, images, env["UPDATE_RUNTIME"] == "true", env["STACK_ROLE_ARN"],
                              f"release-{env['GITHUB_RUN_ID']}-{env['GITHUB_RUN_ATTEMPT']}")
    arn = cf.create_change_set(**request)["Id"]
    try:
        cf.get_waiter("change_set_create_complete").wait(ChangeSetName=arn, WaiterConfig={"Delay": 5, "MaxAttempts": 100})
    except WaiterError:
        result = cf.describe_change_set(ChangeSetName=arn)
        if result["Status"] == "FAILED" and "didn't contain changes" in result.get("StatusReason", ""):
            print("Already deployed. No changes to execute.")
            return
        raise
    with open(env["GITHUB_STEP_SUMMARY"], "a") as summary:
        print(f"### Review `{arn}`", file=summary)
        print("Replacing the single staging task can lose local Git and SQLite data.", file=summary)
        for name, image in images.items():
            print(f"- {name} `{image}`", file=summary)
        for page in cf.get_paginator("describe_change_set").paginate(ChangeSetName=arn):
            for change in page["Changes"]:
                resource = change["ResourceChange"]
                print(f"- {resource['Action']} `{resource['LogicalResourceId']}` (replacement {resource.get('Replacement', 'n/a')})", file=summary)
    with open(env["GITHUB_OUTPUT"], "a") as output:
        print(f"change_set={arn}", file=output)
        print("waiter=stack-" + request["ChangeSetType"].lower() + "-complete", file=output)


if __name__ == "__main__":
    main()
