"""Static staging boundaries. No credentials, stack creation or AWS calls."""
from pathlib import Path
import unittest

from cfnlint.decode import decode


def resources(name):
    doc, errors = decode(str(Path(__file__).resolve().parents[1] / "aws" / (name + ".yml")))
    if errors:
        raise ValueError(errors)
    return {key: row["Properties"] for key, row in doc["Resources"].items()}


class StagingTests(unittest.TestCase):
    def test_invitation_mfa_and_public_client(self):
        stack = resources("identity")
        pool = stack["Pool"]
        self.assertTrue(pool["AdminCreateUserConfig"]["AllowAdminCreateUserOnly"])
        self.assertEqual("ON", pool["MfaConfiguration"])
        self.assertEqual(["SOFTWARE_TOKEN_MFA"], pool["EnabledMfas"])
        client = stack["BrowserClient"]
        self.assertIs(False, client["GenerateSecret"])
        self.assertEqual(["code"], client["AllowedOAuthFlows"])
        self.assertIn("magi/api", client["AllowedOAuthScopes"])
        self.assertEqual([{"Fn::Sub": "${AppOrigin}/"}, {"Fn::Sub": "${AdminOrigin}/"}], client["CallbackURLs"])
        self.assertEqual(client["LogoutURLs"], client["CallbackURLs"])

    def test_private_task_and_restricted_egress(self):
        stack = resources("runtime")
        service = stack["Service"]
        network = service["NetworkConfiguration"]["AwsvpcConfiguration"]
        self.assertEqual("DISABLED", network["AssignPublicIp"])
        self.assertEqual({"Ref": "AppSubnets"}, network["Subnets"])
        self.assertEqual(1, service["DesiredCount"])
        self.assertEqual(dict(GroupId={"Ref": "AlbGroup"}, IpProtocol="tcp", FromPort=8080, ToPort=8080,
                              DestinationSecurityGroupId={"Fn::GetAtt": ["TaskGroup", "GroupId"]}),
                         stack["AlbToFrontend"])
        group = stack["TaskGroup"]
        self.assertEqual([dict(IpProtocol="tcp", FromPort=8080, ToPort=8080,
                               SourceSecurityGroupId={"Ref": "AlbGroup"})], group["SecurityGroupIngress"])
        self.assertEqual([(443, "EndpointGroup"), (443, "S3PrefixList"), (3128, "JwksProxyGroup")],
                         [(rule["FromPort"], (rule.get("DestinationSecurityGroupId")
                                             or rule["DestinationPrefixListId"])["Ref"])
                          for rule in group["SecurityGroupEgress"]])
        for rule in group["SecurityGroupEgress"]:
            self.assertEqual("tcp", rule["IpProtocol"])
            self.assertEqual(rule["FromPort"], rule["ToPort"])
            self.assertFalse({"CidrIp", "CidrIpv6"} & set(rule))

    def test_only_one_model_and_no_cloud_deployment(self):
        stack = resources("runtime")
        policies = stack["InferenceRole"]["Policies"]
        self.assertEqual(1, len(policies))
        self.assertEqual([{"Action": "sagemaker:InvokeEndpoint", "Effect": "Allow",
                           "Resource": {"Fn::Sub": "arn:${AWS::Partition}:sagemaker:${AWS::Region}:${AWS::AccountId}:endpoint/${EndpointName}"}}],
                         policies[0]["PolicyDocument"]["Statement"])
        containers = {c["Name"]: c for c in stack["Task"]["ContainerDefinitions"]}
        self.assertEqual(["frontend"], [name for name, c in containers.items() if c.get("PortMappings")])
        env = {name: {e["Name"]: e["Value"] for e in c.get("Environment", [])} for name, c in containers.items()}
        self.assertEqual({"Ref": "AdminHost"}, env["frontend"]["ADMIN_HOST"])
        self.assertEqual({"Fn::Sub": "localhost,${AdminHost}"}, env["backend"]["IAC_ADMIN_ALLOWED_HOSTS"])
        self.assertEqual({"Fn::Sub": "https://${AdminHost}"}, env["backend"]["IAC_ADMIN_ALLOWED_ORIGIN"])
        self.assertEqual("cognito", env["backend"]["IAC_AUTH_PROVIDER"])
        self.assertEqual("1", env["backend"]["IAC_MANAGED_POSTGRES"])
        self.assertEqual("0", env["engine"]["IAC_DEPLOYMENT_ENABLED"])
        for name in ("backend", "engine"):
            self.assertEqual("staging", env[name]["IAC_ENVIRONMENT"])
            self.assertEqual("sagemaker", env[name]["IAC_LLM_PROVIDER"])
            self.assertEqual("1", env[name]["IAC_CLOUDWATCH_EMF"])
            self.assertNotIn("IAC_CONVERSATION_DATABASE_URL", env[name])
            self.assertNotIn("IAC_ENGINE_DATABASE_URL", env[name])
        self.assertEqual({"IAC_API_TOKEN": {"Ref": "EngineSecret"},
                          "IAC_ENGINE_DATABASE_URL": {"Ref": "EngineDatabaseUrlSecret"}},
                         {s["Name"]: s["ValueFrom"] for s in containers["engine"]["Secrets"]})
        self.assertNotIn("IAC_ENGINE_DATABASE_URL", [s["Name"] for s in containers["backend"]["Secrets"]])

    def test_endpoint_isolation_scaling_and_alerts(self):
        stack = resources("inference")
        self.assertIs(True, stack["Model"]["EnableNetworkIsolation"])
        self.assertEqual({"Ref": "ModelPackageArn"}, stack["Model"]["PrimaryContainer"]["ModelPackageName"])
        self.assertEqual((1, 2), tuple(stack["VariantCapacity"][k] for k in ("MinCapacity", "MaxCapacity")))
        for name in ("InvocationErrors", "ApplicationInferenceErrors"):
            self.assertEqual([{"Ref": "AlarmTopicArn"}], stack[name]["AlarmActions"])
