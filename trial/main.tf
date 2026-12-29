terraform {
  required_version = ">= 1.11"
  required_providers {
    aws = { source = "hashicorp/aws", version = "6.36.0" }
  }
}
provider "aws" { region = "ap-southeast-1" }
data "aws_ssm_parameter" "ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}
variable "prefix" { type = string }
variable "email" { type = string }
variable "oidc_arn" { type = string }
variable "aliases" {
  type    = object({ app = string, admin = string, certificate = string })
  default = null
}
variable "protect" {
  type    = bool
  default = true
}
variable "night" {
  type    = bool
  default = false
}
data "aws_caller_identity" "current" {}
data "aws_ec2_managed_prefix_list" "edge" { name = "com.amazonaws.global.cloudfront.origin-facing" }
resource "aws_vpc" "trial" {
  cidr_block           = "10.74.0.0/16"
  enable_dns_hostnames = true
}
resource "aws_default_security_group" "unused" {
  vpc_id = aws_vpc.trial.id
}
resource "aws_subnet" "trial" {
  count             = 3
  vpc_id            = aws_vpc.trial.id
  cidr_block        = cidrsubnet(aws_vpc.trial.cidr_block, 8, count.index)
  availability_zone = count.index == 2 ? "ap-southeast-1b" : "ap-southeast-1a"
}
resource "aws_internet_gateway" "trial" { vpc_id = aws_vpc.trial.id }
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.trial.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.trial.id
  }
}
resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.trial[0].id
  route_table_id = aws_route_table.public.id
}
resource "aws_security_group" "host" {
  description = "Trial origin"
  vpc_id      = aws_vpc.trial.id
  ingress {
    description     = "HTTP only from CloudFront"
    protocol        = "tcp"
    from_port       = 80
    to_port         = 80
    prefix_list_ids = [data.aws_ec2_managed_prefix_list.edge.id]
  }
  egress {
    description = "HTTPS for AWS APIs and updates"
    protocol    = "tcp"
    from_port   = 443
    to_port     = 443
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    description = "PostgreSQL in private subnets"
    protocol    = "tcp"
    from_port   = 5432
    to_port     = 5432
    cidr_blocks = [for i in [1, 2] : aws_subnet.trial[i].cidr_block]
  }
}
resource "aws_security_group" "db" {
  description = "Trial PostgreSQL"
  vpc_id      = aws_vpc.trial.id
  ingress {
    description     = "TLS from trial host"
    protocol        = "tcp"
    from_port       = 5432
    to_port         = 5432
    security_groups = [aws_security_group.host.id]
  }
}
resource "aws_db_subnet_group" "trial" {
  subnet_ids = [for i in [1, 2] : aws_subnet.trial[i].id]
}
resource "aws_db_parameter_group" "trial" {
  family = "postgres17"
  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
}
data "aws_ssm_parameter" "secret" {
  for_each = toset(["master", "edge"])
  name     = "/trial/${each.key}"
}
resource "aws_db_instance" "trial" {
  identifier                 = "trial"
  engine                     = "postgres"
  copy_tags_to_snapshot      = true
  auto_minor_version_upgrade = true
  engine_version             = "17"
  instance_class             = "db.t4g.micro"
  multi_az                   = false
  availability_zone          = aws_subnet.trial[1].availability_zone
  storage_type               = "gp3"
  allocated_storage          = 20
  storage_encrypted          = true
  publicly_accessible        = false
  db_subnet_group_name       = aws_db_subnet_group.trial.name
  parameter_group_name       = aws_db_parameter_group.trial.name
  vpc_security_group_ids     = [aws_security_group.db.id]
  username                   = "magiadmin"
  password_wo                = data.aws_ssm_parameter.secret["master"].value
  password_wo_version        = data.aws_ssm_parameter.secret["master"].version
  backup_retention_period    = 7
  deletion_protection        = var.protect
  skip_final_snapshot        = false
  final_snapshot_identifier  = "trial-final-${var.prefix}"
}
resource "aws_ebs_volume" "history" {
  availability_zone = aws_subnet.trial[0].availability_zone
  size              = 20
  type              = "gp3"
  encrypted         = true
  tags              = { Backup = "trial-history" }
}
resource "aws_instance" "trial" {
  depends_on                  = [aws_route_table_association.public]
  ami                         = data.aws_ssm_parameter.ami.value
  private_ip                  = "10.74.0.10"
  associate_public_ip_address = true
  lifecycle {
    ignore_changes = [ami]
    precondition {
      condition     = length(base64encode(local.boot)) <= 21844
      error_message = "EC2 user data must be smaller than 16 KiB."
    }
  }
  ebs_optimized          = true
  instance_type          = "t4g.small"
  subnet_id              = aws_subnet.trial[0].id
  vpc_security_group_ids = [aws_security_group.host.id]
  iam_instance_profile   = aws_iam_instance_profile.host.name
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  root_block_device {
    volume_type = "gp3"
    volume_size = 16
    encrypted   = true
  }
  user_data_replace_on_change = true
  user_data                   = local.boot
}
locals {
  boot = templatefile("boot.sh", {
    volume = replace(aws_ebs_volume.history.id, "-", "")
    db     = aws_db_instance.trial.address
    repo   = aws_ecr_repository.trial.repository_url
    pool   = aws_cognito_user_pool.trial.id
    prefix = var.prefix
    files  = { for f in ["compose.yaml", "release", "operate"] : f => filebase64(f) }
  })
}
resource "aws_volume_attachment" "history" {
  device_name                    = "/dev/sdf"
  instance_id                    = aws_instance.trial.id
  volume_id                      = aws_ebs_volume.history.id
  stop_instance_before_detaching = true
}
resource "aws_ecr_repository" "trial" {
  name                 = "trial"
  image_tag_mutability = "IMMUTABLE"
  image_scanning_configuration { scan_on_push = true }
}
resource "aws_cloudwatch_log_group" "trial" {
  name              = "/trial"
  retention_in_days = 14
}
resource "aws_budgets_budget" "trial" {
  name         = "trial"
  budget_type  = "COST"
  limit_amount = "55"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.email]
  }
}
output "trial" {
  value = { hosts = local.hosts, instance = aws_instance.trial.id, role = aws_iam_role.deploy.arn, repo = aws_ecr_repository.trial.repository_url, pool = aws_cognito_user_pool.trial.id }
}
