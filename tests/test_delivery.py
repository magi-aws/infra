"""Check independent releases, least privilege and the staging approval boundary offline."""
import json
from pathlib import Path
import unittest
from unittest.mock import Mock, patch

from cfnlint.decode import decode
import yaml

from ci import prepare


ROOT = Path(__file__).resolve().parents[1]
ACCOUNT = "111122223333"
REGION = "ap-southeast-1"
TAG = "a" * 40 + "-123-1"
DIGEST = "sha256:" + "b" * 64


def template(name):
    data, errors = decode(str(ROOT / "aws" / (name + ".yml")))
    if errors:
        raise AssertionError(errors)
    return data


class DeliveryTests(unittest.TestCase):
    def setUp(self):
        self.resources = template("delivery")["Resources"]
        self.runtime = template("runtime")
        self.ecr = Mock()
        self.ecr.describe_images.return_value = {"imageDetails": [{"imageDigest": DIGEST}]}
        self.stack = {"StackStatus": "UPDATE_COMPLETE",
                      "Parameters": [{"ParameterKey": k} for k in self.runtime["Parameters"]]}

    def role(self, name, repo, subject="ref:refs/heads/main"):
        props = self.resources[name + "Role"]["Properties"]
        trust, = props["AssumeRolePolicyDocument"]["Statement"]
        self.assertEqual("sts:AssumeRoleWithWebIdentity", trust["Action"])
        claims = trust["Condition"]["StringEquals"]
        self.assertEqual("sts.amazonaws.com", claims["token.actions.githubusercontent.com:aud"])
        self.assertEqual({"Fn::Sub": "repo:${" + repo + "Repository}:" + subject},
                         claims["token.actions.githubusercontent.com:sub"])
        return props["Policies"][0]["PolicyDocument"]["Statement"]

    def test_publishers_cannot_write_other_images_or_deploy(self):
        for owner, repos in [("App", {"WebRepo", "BackendRepo"}), ("Agent", {"EngineRepo"})]:
            login, push = self.role(owner + "Publish", owner)
            self.assertEqual("ecr:GetAuthorizationToken", login["Action"])
            self.assertEqual(repos, {ref["Fn::GetAtt"][0] for ref in push["Resource"]})
            self.assertIn("ecr:PutImage", push["Action"])
            self.assertTrue(all(action.startswith("ecr:") for action in push["Action"]))
            for repo in repos:
                props = self.resources[repo]["Properties"]
                self.assertEqual("IMMUTABLE", props["ImageTagMutability"])
                self.assertTrue(props["ImageScanningConfiguration"]["ScanOnPush"])

    def test_only_staging_environment_can_execute(self):
        plan = self.role("Plan", "Infra")
        deploy, = self.role("Deploy", "Infra", "environment:staging")
        self.assertNotIn("ExecuteChangeSet", json.dumps(plan))
        self.assertIn("CreateChangeSet", json.dumps(plan))
        self.assertEqual({"cloudformation:ExecuteChangeSet", "cloudformation:DescribeStacks"}, set(deploy["Action"]))
        self.assertIn("stack/magi-runtime-staging/*", deploy["Resource"]["Fn::Sub"])
        workflow = yaml.safe_load((ROOT / ".github/workflows/staging.yml").read_text())
        self.assertEqual({"group": "magi-runtime-staging", "queue": "max"}, workflow["concurrency"])
        self.assertEqual("plan", workflow["jobs"]["deploy"]["needs"])
        self.assertEqual("staging", workflow["jobs"]["deploy"]["environment"])
        self.assertIn("STAGING_ENABLED", workflow["jobs"]["deploy"]["if"])

    def test_partial_releases_preserve_other_images_and_configuration(self):
        for app, agent, changed in [(TAG, "", {"FrontendImage", "BackendImage"}), ("", TAG, {"EngineImage"})]:
            images = prepare.pinned_images(self.ecr, ACCOUNT, REGION, app, agent)
            self.assertEqual(changed, set(images))
            request = prepare.prepare_request(self.stack, images, False, "role", "release")
            self.assertTrue(request["UsePreviousTemplate"])
            self.assertNotIn("TemplateBody", request)
            self.assertEqual("UPDATE", request["ChangeSetType"])
            self.assertEqual(len(self.runtime["Parameters"]), len(request["Parameters"]))
            for param in request["Parameters"]:
                name = param["ParameterKey"]
                if name in changed:
                    repo = prepare.IMAGES[name]
                    self.assertEqual(f"{ACCOUNT}.dkr.ecr.{REGION}.amazonaws.com/{repo}@{DIGEST}", param["ParameterValue"])
                else:
                    self.assertTrue(param["UsePreviousValue"])
                    self.assertNotIn("ParameterValue", param)

    def test_empty_unstable_or_unpinned_releases_are_blocked(self):
        with self.assertRaises(ValueError):
            prepare.pinned_images(self.ecr, ACCOUNT, REGION, "latest", "")
        self.ecr.describe_images.return_value = {"imageDetails": [{"imageDigest": "broken"}]}
        with self.assertRaises(ValueError):
            prepare.pinned_images(self.ecr, ACCOUNT, REGION, "", TAG)
        for stack, images, update in [(None, {}, True), (self.stack, {}, False),
                                      ({"StackStatus": "UPDATE_IN_PROGRESS"}, {"EngineImage": DIGEST}, False)]:
            with self.assertRaises(ValueError):
                prepare.prepare_request(stack, images, update, "role", "release")

    def test_first_release_and_health_gates(self):
        images = prepare.pinned_images(self.ecr, ACCOUNT, REGION, TAG, TAG)
        example = (ROOT / "aws/staging.json.example").read_text()
        runtime = (ROOT / "aws/runtime.yml").read_text()
        with patch.object(Path, "read_text", side_effect=[example, runtime]):
            request = prepare.prepare_request(None, images, True, "role", "release")
        self.assertEqual("CREATE", request["ChangeSetType"])
        self.assertEqual(runtime, request["TemplateBody"])
        self.assertEqual(set(self.runtime["Parameters"]), {p["ParameterKey"] for p in request["Parameters"]})
        for path in (ROOT / "aws").glob("staging.json*"):
            config = json.loads(path.read_text())
            self.assertEqual({"Parameters"}, set(config))
            self.assertEqual(set(self.runtime["Parameters"]) - set(images), set(config["Parameters"]))
            self.assertTrue(config["Parameters"]["DatabaseUrlSecret"].startswith("arn:aws:secretsmanager:"))
        service = self.runtime["Resources"]["Service"]["Properties"]
        self.assertEqual({"Enable": True, "Rollback": True},
                         service["DeploymentConfiguration"]["DeploymentCircuitBreaker"])
        containers = self.runtime["Resources"]["Task"]["Properties"]["ContainerDefinitions"]
        self.assertEqual(set(images), {c["Image"]["Ref"] for c in containers})
        for container in containers:
            if container["Name"] != "frontend":
                self.assertIn("/healthz", container["HealthCheck"]["Command"][-1])
