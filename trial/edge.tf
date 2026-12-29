resource "aws_cloudfront_vpc_origin" "trial" {
  vpc_origin_endpoint_config {
    name                   = "trial"
    arn                    = aws_instance.trial.arn
    http_port              = 80
    https_port             = 443
    origin_protocol_policy = "http-only"
    origin_ssl_protocols {
      items    = ["TLSv1.2"]
      quantity = 1
    }
  }
}
resource "aws_ssm_parameter" "hosts" {
  name  = "/trial/hosts"
  type  = "String"
  value = join(" ", [local.hosts.app, local.hosts.admin, aws_cognito_user_pool_client.trial.id])
}
data "aws_cloudfront_response_headers_policy" "security" { name = "Managed-SecurityHeadersPolicy" }
data "aws_cloudfront_cache_policy" "disabled" { name = "Managed-CachingDisabled" }
data "aws_cloudfront_origin_request_policy" "viewer" { name = "Managed-AllViewerExceptHostHeader" }
resource "aws_cloudfront_distribution" "trial" {
  for_each = toset(["app", "admin"])
  enabled  = true
  aliases  = var.aliases == null ? [] : [var.aliases[each.key]]
  origin {
    domain_name = aws_instance.trial.private_dns
    origin_id   = "trial"
    custom_header {
      name  = "X-Trial-Key"
      value = data.aws_ssm_parameter.secret["edge"].value
    }
    custom_header {
      name  = "X-Trial-Site"
      value = each.key
    }
    vpc_origin_config {
      vpc_origin_id       = aws_cloudfront_vpc_origin.trial.id
      origin_read_timeout = 60
    }
  }
  default_cache_behavior {
    target_origin_id           = "trial"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD", "OPTIONS", "PUT", "PATCH", "POST", "DELETE"]
    cached_methods             = ["GET", "HEAD"]
    response_headers_policy_id = data.aws_cloudfront_response_headers_policy.security.id
    cache_policy_id            = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id   = data.aws_cloudfront_origin_request_policy.viewer.id
  }
  restrictions {
    geo_restriction { restriction_type = "none" }
  }
  viewer_certificate {
    cloudfront_default_certificate = var.aliases == null
    acm_certificate_arn            = try(var.aliases.certificate, null)
    ssl_support_method             = var.aliases == null ? null : "sni-only"
    minimum_protocol_version       = var.aliases == null ? "TLSv1" : "TLSv1.2_2021"
  }
}
locals {
  hosts = { for k, v in aws_cloudfront_distribution.trial : k => var.aliases == null ? v.domain_name : var.aliases[k] }
  urls  = [for h in local.hosts : "https://${h}/"]
}
output "distributions" { value = { for k, v in aws_cloudfront_distribution.trial : k => v.domain_name } }
resource "aws_cognito_user_pool" "trial" {
  name                     = "trial"
  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]
  admin_create_user_config { allow_admin_create_user_only = true }
  mfa_configuration = "ON"
  software_token_mfa_configuration { enabled = true }
}
resource "aws_cognito_user_group" "admins" {
  name         = "admins"
  user_pool_id = aws_cognito_user_pool.trial.id
}
resource "aws_cognito_user_pool_domain" "trial" {
  domain       = var.prefix
  user_pool_id = aws_cognito_user_pool.trial.id
}
resource "aws_cognito_resource_server" "trial" {
  identifier   = "magi"
  name         = "trial"
  user_pool_id = aws_cognito_user_pool.trial.id
  scope {
    scope_name        = "api"
    scope_description = "MAGI API"
  }
}
resource "aws_cognito_user_pool_client" "trial" {
  name                                 = "trial"
  user_pool_id                         = aws_cognito_user_pool.trial.id
  generate_secret                      = false
  supported_identity_providers         = ["COGNITO"]
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = ["openid", "email", "${aws_cognito_resource_server.trial.identifier}/api"]
  callback_urls                        = local.urls
  logout_urls                          = local.urls
  prevent_user_existence_errors        = "ENABLED"
}
