mock_provider "aws" {
  mock_resource "aws_iam_role" { defaults = { arn = "arn:aws:iam::123456789012:role/trial" } }
  mock_resource "aws_instance" { defaults = { arn = "arn:aws:ec2:ap-southeast-1:123456789012:instance/i-1234567890abcdef0", private_dns = "ip-10-74-0-10.ap-southeast-1.compute.internal" } }
  mock_resource "aws_cognito_user_pool" { defaults = { id = "ap-southeast-1_Test" } }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_ec2_managed_prefix_list" {
    defaults = { id = "pl-12345678" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", version = 1 }
  }
}
variables {
  prefix   = "trial-test"
  email    = "ops@example.org"
  oidc_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
}
run "default" {
  command = plan
  assert {
    condition     = aws_db_instance.trial.storage_encrypted && !aws_db_instance.trial.publicly_accessible && aws_db_instance.trial.deletion_protection && !aws_db_instance.trial.skip_final_snapshot && aws_db_instance.trial.backup_retention_period == 7 && aws_ebs_volume.history.encrypted
    error_message = "Unsafe storage"
  }
  assert {
    condition     = aws_instance.trial.metadata_options[0].http_tokens == "required" && length(aws_cloudfront_distribution.trial) == 2 && length(aws_scheduler_schedule.night) == 0 && aws_cognito_user_pool.trial.admin_create_user_config[0].allow_admin_create_user_only
    error_message = "Unsafe access"
  }
}
run "custom" {
  command = plan
  variables {
    night   = true
    aliases = { app = "app.example.org", admin = "admin.example.org", certificate = "arn:aws:acm:us-east-1:123456789012:certificate/12345678-1234-1234-1234-123456789abc" }
  }
  assert {
    condition     = length(aws_scheduler_schedule.night) == 2 && contains(aws_cognito_user_pool_client.trial.callback_urls, "https://admin.example.org/")
    error_message = "Missing schedule or admin callback"
  }
}
run "private_origin" {
  command = apply
  assert {
    condition = (
      aws_instance.trial.private_ip == "10.74.0.10" &&
      aws_instance.trial.associate_public_ip_address &&
      aws_instance.trial.ami == data.aws_ssm_parameter.ami.value &&
      endswith(data.aws_ssm_parameter.ami.name, "al2023-ami-kernel-default-arm64")
    )
    error_message = "Unexpected host or AMI"
  }
  assert {
    condition = (
      one(aws_security_group.host.ingress).from_port == 80 &&
      one(aws_security_group.host.ingress).to_port == 80 &&
      one(one(aws_security_group.host.ingress).prefix_list_ids) == "pl-12345678" &&
      aws_cloudfront_vpc_origin.trial.vpc_origin_endpoint_config[0].arn == aws_instance.trial.arn &&
      aws_cloudfront_vpc_origin.trial.vpc_origin_endpoint_config[0].http_port == 80 &&
      aws_cloudfront_vpc_origin.trial.vpc_origin_endpoint_config[0].origin_protocol_policy == "http-only"
    )
    error_message = "Expected CloudFront HTTP ingress"
  }
  assert {
    condition = alltrue([for k, d in aws_cloudfront_distribution.trial : (
      d.default_cache_behavior[0].viewer_protocol_policy == "redirect-to-https" &&
      one(d.origin).domain_name == aws_instance.trial.private_dns &&
      one(d.origin).vpc_origin_config[0].vpc_origin_id == aws_cloudfront_vpc_origin.trial.id &&
      one(d.origin).vpc_origin_config[0].origin_read_timeout == 60 &&
      { for h in one(d.origin).custom_header : h.name => h.value } == {
        X-Trial-Site = k
        X-Trial-Key  = data.aws_ssm_parameter.secret["edge"].value
      } &&
      strcontains(aws_ssm_parameter.hosts.value, d.domain_name)
    )])
    error_message = "Missing routing or headers"
  }
  assert {
    condition = (
      strcontains(aws_ssm_parameter.hosts.value, aws_cognito_user_pool_client.trial.id) &&
      strcontains(aws_iam_role_policy.host.policy, "parameter/trial/hosts") &&
      strcontains(aws_iam_role_policy.deploy.policy, "ecr:BatchGetImage")
    )
    error_message = "Missing startup settings or push permissions"
  }
}
