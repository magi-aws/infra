# CloudFormation cho MAGI

## Phạm vi kiểm tra cục bộ

Từ `infra/`, chạy `uv run --no-project --with cfn-lint==1.64.0 make check-aws` để
kiểm tra năm template gồm [CI/CD](../ci/README.md) ở `us-east-1` và `ap-southeast-1` cùng các test cấu hình.
Từ `app/frontend/`, chạy `npm run test:aws-local` sau khi [cài môi trường test](../../app/docs/testing.md#local-aws-integration-checks).
Hai lệnh này không tạo tài nguyên AWS. Chưa xác nhận IAM, mạng, giá, quota hay khả năng tạo stack thật.

## Staging nội bộ

1. [private-data.yml](private-data.yml) cung cấp VPC, subnet và Aurora. Dùng các output
   `VpcId`, `AppSubnetIds` và `DatabaseClientSecurityGroupId` làm `VpcId`, `AppSubnets`
   và `DbClientGroup` của runtime. Xem yêu cầu DB bên dưới.
2. [identity.yml](identity.yml) tạo pool chỉ nhận thư mời, MFA bằng TOTP, public client,
   domain và nhóm `admins`. Truyền `AppOrigin=https://<WebHost>` và `AdminOrigin=https://<AdminHost>` không có dấu / cuối.
   Dùng hai tên miền riêng cho trò chuyện và quản trị. Cấu hình DNS, chứng chỉ và ALB cho cả hai,
   chuyển tới cùng target group trên cổng 8080. Nginx chọn ứng dụng theo tên miền.
   Dùng ba output của stack cho runtime. Xác nhận đăng nhập, email và MFA thật trước khi mời.
3. [inference.yml](inference.yml) là stack **tính phí GPU liên tục** nếu tạo. Có thể
   truyền tên endpoint hiện có cho runtime và bỏ qua stack này. Khi tạo mới, cần
   package đúng phiên bản đã được duyệt trong Model Registry, role chỉ truy cập
   image và model tương ứng, quota, role tự động mở rộng và SNS topic. Kiểm tra
   [giao thức inference](../../multi-agent-system/serving/README.md) trước khi chạy.
   Template bật network isolation, theo dõi lỗi và điều chỉnh từ 1 đến 2 máy theo
   số lượt gọi. Ngưỡng là giá trị khởi đầu, cần đo tải. Sau thử nghiệm, dừng runtime
   trước khi xóa stack inference chuyên biệt và xác nhận endpoint đã được xóa.
4. [runtime.yml](runtime.yml) chạy Nginx, backend và engine trên **một task Fargate riêng**.
   Task role chỉ gọi một endpoint SageMaker. Chỉ backend nhận secret DB. Các container
   cùng dùng ENI và task role, chưa tách quyền mạng từng container. Tắt triển khai
   Terraform và MCP ngoài, dùng kiểm tra catalog. Cấu hình staging buộc đăng nhập
   Cognito, PostgreSQL có TLS và engine HTTP có token. CloudWatch thu log, chỉ số
   ứng dụng và model, chuyển cảnh báo tới SNS.

### Đầu vào cần chuẩn bị ngoài bốn template

- ALB nội bộ có HTTPS, chứng chỉ và DNS phù hợp, target group kiểu `ip` cổng HTTP
  8080 đã gắn listener, health check `/healthz`. Chỉ cho phép mạng thử nghiệm truy cập.
  Dùng SG riêng, bỏ egress mặc định. Runtime thêm đường ALB đến task trên TCP 8080.
- Interface endpoint bật private DNS cho ECR API, ECR DKR, Logs, Secrets Manager và
  SageMaker Runtime. Dùng SG riêng `EndpointGroup`. Gắn S3 gateway endpoint vào
  `AppRouteTableId`, truyền ID managed prefix list S3 của vùng cho `S3PrefixList`.
  Proxy CONNECT nội bộ `JwksProxyHost:3128` có SG riêng và chỉ cho tới
  `cognito-idp.<region>.amazonaws.com:443`. Kiểm tra DNS, TLS và đường ra của proxy.
- SNS topic có subscription đã xác nhận. Image ECR trong `magi/*` cùng tài khoản
  và vùng, truyền URI có digest SHA-256. Build engine từ `multi-agent-system/`
  bằng `docker build --target staging -t magi/engine:staging .`. Target này dùng
  workflow Python, SageMaker và CloudWatch. Các gói MCP, LangGraph của engine và
  tracing bên ngoài vẫn có ở image local.
  Build hai image còn lại từ `app/` bằng BuildKit. Cung cấp đường dẫn bundle CA
  RDS công khai và SHA-256 đã đối chiếu qua kênh tin cậy.

```bash
docker build -f frontend/Dockerfile --build-arg NGINX_CONFIG=fargate.conf -t magi/web:staging .
docker build -f backend/Dockerfile --target staging \
  --secret id=rds_ca,src="${RDS_CA_FILE:?}" --build-arg RDS_CA_SHA256="${RDS_CA_SHA256:?}" \
  -t magi/backend:staging .
```

Chạy `python -m iac_studio.migrate` trong mạng riêng với `IAC_MIGRATION_DATABASE_URL`
của chủ schema. Tách role runtime, chỉ cấp CONNECT, USAGE trên schema và SELECT,
INSERT, UPDATE trên `assistant_conversations`, `assistant_commands`, `user_memory`.
Không cấp DDL hay quyền quản trị. Đặt search path cho cả hai role cùng trỏ vào
schema riêng. Truyền ARN secret chứa URL kết nối runtime dạng chuỗi cho
`DatabaseUrlSecret`. Dùng DNS cluster và
`sslmode=verify-full&sslrootcert=/etc/ssl/certs/magi-rds.pem` cho cả hai role.

**Chưa dùng cho production.** Khi thay task, SQLite của engine và lịch sử Git cục bộ
có thể mất, dịch vụ cũng có thể gián đoạn. Trước khi tăng số task cần lưu trạng thái
chung trên PostgreSQL và S3, tách quyền, kiểm tra khôi phục và đo tải. Xem
[kế hoạch mở beta](../RELEASE-PLAN.md) cho Lambda, SQS, cache và autoscaling ứng dụng.

## Mạng riêng và Aurora

[private-data.yml](private-data.yml) tạo VPC `10.80.0.0/16`, hai subnet ứng dụng và hai subnet riêng cho Aurora PostgreSQL Serverless v2 ở hai AZ. Chọn vùng có ít nhất hai AZ phù hợp, dải IP không trùng mạng sẽ kết nối và kiểm tra hạn mức trước khi tạo change set. Mỗi môi trường dùng VPC riêng.

| Thành phần | Đường kết nối |
| --- | --- |
| Lambda hoặc ECS cần DB | Chỉ dùng `AppSubnetIds`. Với Fargate đặt `AssignPublicIp: DISABLED`. Gắn `DatabaseClientSecurityGroupId` cho đúng workload cần PostgreSQL. |
| Aurora | Chỉ nhận TCP 5432 từ SG client. Writer và reader không có IP công cộng. Bảng định tuyến DB chỉ có đường nội bộ VPC. |
| Validator Terraform | Không gắn SG client DB, không có quyền đọc secret DB. Dùng provider mirror đã kiểm tra. |
| Truy cập dịch vụ AWS | Chưa có endpoint hay NAT trong stack này. Bổ sung interface endpoint với SG nhận TCP 443 từ từng SG workload và S3 gateway endpoint ở bảng route ứng dụng. Kiểm tra DNS, ECR, Secrets Manager, Logs, SQS, SageMaker và đường truy cập JWKS cần thiết trước khi chạy app. |

[CloudFormation mặc định cho phép egress khi không khai báo rule](https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-resource-ec2-securitygroup.html). SG DB chỉ có một rule tới loopback để không cấp đường ra có thể định tuyến. SG client chỉ được đi tới SG DB trên TCP 5432. Kiểm tra **tất cả** SG gắn vào mỗi ENI vì quyền của chúng cộng dồn. Không gắn SG mặc định. Không thêm tuyến Internet, NAT hay peering vào bảng route DB.

## Kiểm tra trước khi tạo stack

Từ thư mục `infra`, lệnh sau chỉ chạy kiểm tra cục bộ.

```bash
uv run --no-project --with cfn-lint==1.64.0 make check-private-data
```

Trước khi duyệt change set, chọn `Environment` là `staging` hoặc `production` và truyền `EngineVersion` là bản 16.x hỗ trợ [Aurora Serverless v2](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-serverless-v2.create.html) trong vùng đích. Có thể kiểm tra với lệnh chỉ đọc sau khi đặt biến vùng.

```bash
aws rds describe-orderable-db-instance-options --region "$AWS_REGION" \
  --engine aurora-postgresql --db-instance-class db.serverless \
  --query 'OrderableDBInstanceOptions[].EngineVersion' --output text
aws cloudformation validate-template --region "$AWS_REGION" --template-body file://aws/private-data.yml
```

Tạo stack phát sinh phí. Dải đề xuất là 0,5–4 ACU mỗi instance. Staging có một writer, sao lưu 7 ngày. Production có thêm reader ở AZ thứ hai, sao lưu 14 ngày và bật chặn xóa. Stack tạo snapshot khi thay thế hoặc xóa cluster. Tính chi phí cho snapshot và log, thiết lập retention cho log trước beta. Duyệt riêng mọi thay đổi có thể thay thế cluster.

Aurora mã hóa ổ đĩa, buộc TLS và quản lý mật khẩu quản trị trong Secrets Manager. Không cấp secret quản trị cho app. Bước bootstrap riêng cần tạo role migration và role runtime chỉ có quyền cần thiết trên schema của app. Dùng endpoint DNS của cluster, CA RDS và `sslmode=verify-full`. Kiểm tra ở staging bằng một tác vụ có SG client, một tác vụ không có SG và một kết nối không TLS. Chỉ kết nối đầu tiên với đúng danh tính và chứng chỉ được thành công. Thử khôi phục snapshot vào mạng cô lập trước khi nhận dữ liệu người dùng.
