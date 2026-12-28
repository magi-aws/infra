"""Regression tests for MAGI's CloudFormation network and Aurora trust boundary."""
from pathlib import Path
import unittest

from cfnlint.decode import decode


class PrivateDataTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        template, errors = decode(str(Path(__file__).resolve().parents[1] / "aws/private-data.yml"))
        if errors:
            raise ValueError(errors)
        cls.resources = template["Resources"]

    def of_type(self, resource_type):
        return {key: value["Properties"] for key, value in self.resources.items()
                if value["Type"] == resource_type}

    def test_no_public_address_or_internet_route(self):
        for kind in ("InternetGateway", "NatGateway", "EgressOnlyInternetGateway", "Route", "EIP"):
            self.assertFalse(self.of_type("AWS::EC2::" + kind))
        subnets = self.of_type("AWS::EC2::Subnet")
        associations = self.of_type("AWS::EC2::SubnetRouteTableAssociation")
        self.assertEqual(4, len(subnets))
        self.assertEqual(4, len(associations))
        for tier in ("App", "Database"):
            for index, suffix in enumerate("AB"):
                name = tier + "Subnet" + suffix
                subnet = subnets[name]
                self.assertIs(False, subnet["MapPublicIpOnLaunch"])
                self.assertIs(False, subnet["AssignIpv6AddressOnCreation"])
                self.assertEqual({"Fn::Select": [index, {"Fn::GetAZs": ""}]}, subnet["AvailabilityZone"])
                self.assertIn({"RouteTableId": {"Ref": tier + "Routes"}, "SubnetId": {"Ref": name}},
                              associations.values())

    def test_only_client_to_database_on_tcp_5432(self):
        groups = self.of_type("AWS::EC2::SecurityGroup")
        self.assertEqual({"DatabaseSecurityGroup", "DatabaseClientSecurityGroup"}, set(groups))
        for group in groups.values():
            self.assertFalse(group.get("SecurityGroupIngress"))
        db = {"Fn::GetAtt": ["DatabaseSecurityGroup", "GroupId"]}
        client = {"Fn::GetAtt": ["DatabaseClientSecurityGroup", "GroupId"]}
        tcp = {"IpProtocol": "tcp", "FromPort": 5432, "ToPort": 5432}
        self.assertEqual([dict(tcp, GroupId=db, SourceSecurityGroupId=client)],
                         list(self.of_type("AWS::EC2::SecurityGroupIngress").values()))
        self.assertFalse(self.of_type("AWS::EC2::SecurityGroupEgress"))
        self.assertEqual([dict(tcp, DestinationSecurityGroupId=db)],
                         groups["DatabaseClientSecurityGroup"]["SecurityGroupEgress"])
        self.assertEqual([dict(IpProtocol="tcp", FromPort=1, ToPort=1, CidrIp="127.0.0.1/32")],
                         groups["DatabaseSecurityGroup"]["SecurityGroupEgress"])
        self.assertEqual([db], self.resources["Database"]["Properties"]["VpcSecurityGroupIds"])

    def test_database_instances_in_isolated_subnets(self):
        self.assertEqual([{"Ref": "DatabaseSubnetA"}, {"Ref": "DatabaseSubnetB"}],
                         self.resources["DatabaseSubnets"]["Properties"]["SubnetIds"])
        self.assertEqual({"Ref": "DatabaseSubnets"}, self.resources["Database"]["Properties"]["DBSubnetGroupName"])
        instances = self.of_type("AWS::RDS::DBInstance")
        self.assertEqual({"Writer", "Reader"}, set(instances))
        for name, zone in (("Writer", "A"), ("Reader", "B")):
            self.assertIs(False, instances[name]["PubliclyAccessible"])
            self.assertEqual({"Ref": "Database"}, instances[name]["DBClusterIdentifier"])
            self.assertEqual({"Fn::GetAtt": ["DatabaseSubnet" + zone, "AvailabilityZone"]},
                             instances[name]["AvailabilityZone"])

    def test_tls_credentials_encryption_and_recovery(self):
        cluster = self.resources["Database"]
        settings = cluster["Properties"]
        self.assertIs(True, settings["StorageEncrypted"])
        self.assertIs(True, settings["ManageMasterUserPassword"])
        self.assertNotIn("MasterUserPassword", settings)
        self.assertIs(False, settings["EnableHttpEndpoint"])
        self.assertEqual({"Ref": "DatabaseParameters"}, settings["DBClusterParameterGroupName"])
        self.assertEqual("1", self.resources["DatabaseParameters"]["Properties"]["Parameters"]["rds.force_ssl"])
        self.assertEqual({"Fn::If": ["IsProduction", True, False]}, settings["DeletionProtection"])
        self.assertEqual({"Fn::If": ["IsProduction", 14, 7]}, settings["BackupRetentionPeriod"])
        for policy in ("DeletionPolicy", "UpdateReplacePolicy"):
            self.assertEqual("Snapshot", cluster[policy])
