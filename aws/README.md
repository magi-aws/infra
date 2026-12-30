# CloudFormation cho MAGI

## Phạm vi kiểm tra cục bộ

Từ `infra/`, chạy `uv run --no-project --with cfn-lint==1.64.0 make check-aws` để
kiểm tra các template gồm [CI/CD](../ci/README.md) ở `us-east-1` và `ap-southeast-1` cùng các test cấu hình.
Từ `app/frontend/`, chạy `npm run test:aws-local` sau khi [cài môi trường test](../../app/docs/testing.md#local-aws-integration-checks).
Hai lệnh này không tạo tài nguyên AWS. Chưa xác nhận IAM, mạng, giá, quota hay khả năng tạo stack thật.

## Staging nội bộ

1. [private-data.yml](private-data.yml) cung cấp VPC, subnet và RDS for PostgreSQL 17. Dùng các output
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
   Task role chỉ gọi một endpoint SageMaker. Backend và engine nhận hai secret DB riêng. Các container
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
  bằng `docker build --target staging --secret id=rds_ca,src="$RDS_CA_FILE" --build-arg RDS_CA_SHA256="$RDS_CA_SHA256" -t magi/engine:staging .`. Target này dùng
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

Dùng [hướng dẫn PostgreSQL](../../app/docs/postgresql.md) để tạo schema, chạy
`python -m iac_studio.migrate` và `python -m iac_agent.migrate` riêng bằng chủ
schema trước khi khởi động. Đặt ARN secret kết nối của `magi_app` vào
`DatabaseUrlSecret`, của `magi_engine` vào `EngineDatabaseUrlSecret`. Hai role
runtime chỉ có quyền trên schema tương ứng. Dùng DNS instance và
`sslmode=verify-full&sslrootcert=/etc/ssl/certs/magi-rds.pem` cho mọi kết nối.

**Trước production**, cần gắn ổ bền vững cho lịch sử Git và thử phục hồi cùng
database. Thay task hiện có thể làm mất thư mục Git cục bộ.

## Mạng riêng và RDS

[private-data.yml](private-data.yml) tạo VPC `10.80.0.0/16`, hai subnet ứng dụng và hai subnet riêng cho RDS for PostgreSQL 17 ở hai AZ. Chọn vùng có ít nhất hai AZ phù hợp, dải IP không trùng mạng sẽ kết nối và kiểm tra hạn mức trước khi tạo change set. Mỗi môi trường dùng VPC riêng.

| Thành phần | Đường kết nối |
| --- | --- |
| Lambda hoặc ECS cần DB | Chỉ dùng `AppSubnetIds`. Với Fargate đặt `AssignPublicIp: DISABLED`. Gắn `DatabaseClientSecurityGroupId` cho đúng workload cần PostgreSQL. |
| RDS | Chỉ nhận TCP 5432 từ SG client. Instance không có IP công cộng. Bảng định tuyến DB chỉ có đường nội bộ VPC. |
| Validator Terraform | Không gắn SG client DB, không có quyền đọc secret DB. Dùng provider mirror đã kiểm tra. |
| Truy cập dịch vụ AWS | Chưa có endpoint hay NAT trong stack này. Bổ sung interface endpoint với SG nhận TCP 443 từ từng SG workload và S3 gateway endpoint ở bảng route ứng dụng. Kiểm tra DNS, ECR, Secrets Manager, Logs, SQS, SageMaker và đường truy cập JWKS cần thiết trước khi chạy app. |

[CloudFormation mặc định cho phép egress khi không khai báo rule](https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-resource-ec2-securitygroup.html). SG DB chỉ có một rule tới loopback để không cấp đường ra có thể định tuyến. SG client chỉ được đi tới SG DB trên TCP 5432. Kiểm tra **tất cả** SG gắn vào mỗi ENI vì quyền của chúng cộng dồn. Không gắn SG mặc định. Không thêm tuyến Internet, NAT hay peering vào bảng route DB.

## Kiểm tra trước khi tạo stack

Từ thư mục `infra`, lệnh sau chỉ chạy kiểm tra cục bộ.

```bash
uv run --no-project --with cfn-lint==1.64.0 make check-private-data
```

Chọn `EngineVersion` là bản 17.x được vùng đích hỗ trợ cho `db.t4g.medium`.
Cấu hình ban đầu dùng 20 GiB gp3. Staging sao lưu 7 ngày. Production dùng
Multi-AZ, sao lưu 14 ngày và chặn xóa. Tạo stack phát sinh phí. Khi thay thế
hoặc xóa, CloudFormation giữ snapshot. Chuyển từ cluster Aurora cũ sang RDS
cần kế hoạch chép dữ liệu và đổi endpoint riêng, không cập nhật trực tiếp vào
stack đang phục vụ người dùng.

RDS mã hóa ổ đĩa, buộc TLS và quản lý mật khẩu quản trị trong Secrets Manager. Không cấp secret quản trị cho app. Bước bootstrap riêng cần tạo role migration và role runtime chỉ có quyền cần thiết trên schema của app. Dùng endpoint DNS của instance, CA RDS và `sslmode=verify-full`. Kiểm tra ở staging bằng một tác vụ có SG client, một tác vụ không có SG và một kết nối không TLS. Chỉ kết nối đầu tiên với đúng danh tính và chứng chỉ được thành công. Thử khôi phục snapshot vào mạng cô lập trước khi nhận dữ liệu người dùng.
