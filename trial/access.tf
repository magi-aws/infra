locals {
  account      = data.aws_caller_identity.current.account_id
  instance_arn = "arn:aws:ec2:ap-southeast-1:${local.account}:instance/${aws_instance.trial.id}"
}
resource "aws_iam_role" "host" {
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }] })
}
resource "aws_iam_instance_profile" "host" { role = aws_iam_role.host.name }
resource "aws_iam_role_policy" "host" {
  role = aws_iam_role.host.id
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = ["ssm:UpdateInstanceInformation", "ssmmessages:CreateControlChannel", "ssmmessages:CreateDataChannel", "ssmmessages:OpenControlChannel", "ssmmessages:OpenDataChannel", "ecr:GetAuthorizationToken"], Resource = "*" },
    { Effect = "Allow", Action = ["ssm:GetParameter"], Resource = [for key in ["master", "app", "engine", "token", "edge", "hosts"] : "arn:aws:ssm:ap-southeast-1:${local.account}:parameter/trial/${key}"] },
    { Effect = "Allow", Action = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"], Resource = aws_ecr_repository.trial.arn },
    { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.trial.arn}:*" }
  ] })
}
resource "aws_ssm_document" "release" {
  name          = "trial-release"
  document_type = "Command"
  content = jsonencode({
    schemaVersion = "2.2"
    parameters    = { Digest = { type = "String", allowedPattern = "^sha256:[0-9a-f]{64}$" } }
    mainSteps     = [{ action = "aws:runShellScript", name = "release", inputs = { timeoutSeconds = "900", runCommand = ["/opt/trial/operate '{{ Digest }}'"] } }]
  })
}
resource "aws_iam_role" "deploy" {
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{
    Effect    = "Allow", Principal = { Federated = var.oidc_arn }, Action = "sts:AssumeRoleWithWebIdentity",
    Condition = { StringEquals = { "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com", "token.actions.githubusercontent.com:sub" = "repo:magi-aws/infra:environment:trial" } }
  }] })
}
resource "aws_iam_role_policy" "deploy" {
  role = aws_iam_role.deploy.id
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = ["ecr:GetAuthorizationToken", "ssm:GetCommandInvocation"], Resource = "*" },
    { Effect = "Allow", Action = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart", "ecr:CompleteLayerUpload", "ecr:PutImage", "ecr:DescribeImages"], Resource = aws_ecr_repository.trial.arn },
    { Effect = "Allow", Action = ["ssm:SendCommand"], Resource = [aws_ssm_document.release.arn, local.instance_arn] }
  ] })
}
resource "aws_iam_role" "snapshots" {
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = { Service = "dlm.amazonaws.com" }, Action = "sts:AssumeRole" }] })
}
resource "aws_iam_role_policy" "snapshots" {
  role = aws_iam_role.snapshots.id
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = ["ec2:DescribeVolumes", "ec2:DescribeSnapshots", "ec2:DescribeTags"], Resource = "*" },
    { Effect = "Allow", Action = ["ec2:CreateSnapshot", "ec2:CreateTags"], Resource = [aws_ebs_volume.history.arn, "arn:aws:ec2:ap-southeast-1::snapshot/*"] },
    { Effect = "Allow", Action = ["ec2:DeleteSnapshot"], Resource = "arn:aws:ec2:ap-southeast-1::snapshot/*", Condition = { StringEquals = { "ec2:ResourceTag/Backup" = "trial-history" } } }
  ] })
}
resource "aws_dlm_lifecycle_policy" "trial" {
  description        = "Daily trial history"
  execution_role_arn = aws_iam_role.snapshots.arn
  policy_details {
    resource_types = ["VOLUME"]
    target_tags    = { Backup = "trial-history" }
    schedule {
      name = "daily"
      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["10:00"]
      }
      retain_rule { count = 7 }
      tags_to_add = { Backup = "trial-history" }
    }
  }
}
resource "aws_iam_role" "timer" {
  count              = var.night ? 1 : 0
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = { Service = "scheduler.amazonaws.com" }, Action = "sts:AssumeRole", Condition = { StringEquals = { "aws:SourceAccount" = local.account } } }] })
}
resource "aws_iam_role_policy" "timer" {
  count  = var.night ? 1 : 0
  role   = aws_iam_role.timer[0].id
  policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = ["ec2:StartInstances", "ec2:StopInstances"], Resource = local.instance_arn }] })
}
resource "aws_scheduler_schedule" "night" {
  for_each                     = var.night ? { start = 8, stop = 20 } : {}
  name                         = "trial-${each.key}"
  schedule_expression_timezone = "Asia/Singapore"
  schedule_expression          = "cron(0 ${each.value} * * ? *)"
  flexible_time_window { mode = "OFF" }
  target {
    arn      = "arn:aws:scheduler:::aws-sdk:ec2:${each.key}Instances"
    role_arn = aws_iam_role.timer[0].arn
    input    = jsonencode({ InstanceIds = [aws_instance.trial.id] })
  }
}
