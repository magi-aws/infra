# Hạ tầng MAGI

Xem [kế hoạch phát hành trên AWS](RELEASE-PLAN.md) để theo dõi CloudFormation,
Cognito, Lambda, ECS Fargate, SageMaker AI, CloudWatch, ElastiCache và điều kiện mở beta.
Các profile dưới đây phục vụ local. Cấu hình production dự kiến chỉ dùng dịch vụ AWS.

## Hạ tầng AWS

Dùng `https://<WebHost>` để trò chuyện và `https://<AdminHost>` để quản trị. Cấu hình cả hai địa chỉ trong Cognito.

[GitHub Actions cho ba repo](ci/README.md) chạy CI riêng. App và agent xuất image
vào các kho ECR riêng. Infra dùng [OIDC](aws/delivery.yml) và [workflow staging](.github/workflows/staging.yml)
để duyệt change set và cập nhật đúng image trên dịch vụ Fargate dùng chung.

[Tự cập nhật web khi có bản phát hành](systemd/README.md): tạo release trên GitHub, máy chủ tự lấy bản mới.

[Tạo và xóa tài nguyên bằng GitHub Actions](stacks/README.md): mỗi file trong `stacks/` là một stack, chạy bằng workflow **Stacks**.

[Hướng dẫn staging](aws/README.md) mô tả bốn template CloudFormation cho mạng riêng và RDS for PostgreSQL 17, Cognito, SageMaker và Fargate. Kiểm tra cục bộ bằng `uv run --no-project --with cfn-lint==1.64.0 make check-aws` trong thư mục `infra`.

## Hạ tầng local

`make postgres` tạo mật khẩu chủ DB ngẫu nhiên trong `.env.pg-password` (600,
Git bỏ qua). Đợi container healthy, rồi chạy `../app/scripts/postgres_setup.py`
bằng Python của backend để tạo hai schema và hai role có quyền tối thiểu.
Xem [hướng dẫn chuyển dữ liệu](../app/docs/postgresql.md).

Chạy trong thư mục `infra/`, cần Docker và Docker Compose v2. Không cần build app.
Các profile độc lập: cần phần nào thì bật phần đó.

```bash
make postgres                 # PostgreSQL cho app
make mcp                      # Terraform MCP + AWS API MCP
make langfuse                 # tùy chọn legacy: Langfuse local
make all                      # PostgreSQL + MCP; tracing dùng LangSmith Cloud
make all-with-langfuse        # thêm toàn bộ Langfuse local nếu cần
make ps

make down PART=mcp            # Tắt và xóa container MCP, giữ các phần khác
make down PART=langfuse       # Tắt toàn bộ nhóm Langfuse
make down PART=postgres
make down-all                 # Tắt tất cả, giữ dữ liệu
make logs PART=langfuse
```

`make up` mặc định chỉ bật PostgreSQL. Có thể dùng `make up PART=mcp` hoặc
`make up PART=langfuse`. Các lệnh tắt ở trên giữ nguyên named volume.

Không dùng Make cũng được:

```bash
make .env.pg-password
docker compose --profile postgres up -d --wait
docker compose --profile mcp up -d
docker compose --profile langfuse up -d

# Bật đúng một MCP server:
docker compose up -d terraform-mcp
docker compose up -d aws-api-mcp

# Tắt riêng một nhóm, giữ dữ liệu và các nhóm khác:
docker compose --profile mcp rm --stop --force terraform-mcp aws-api-mcp

# Tắt toàn bộ, giữ dữ liệu:
docker compose --profile '*' down
```

Không có profile mặc định trong Compose, nên lệnh `docker compose up` cần thêm
`--profile` hoặc tên service. Có thể bật nhiều nhóm cùng lúc bằng
`docker compose --profile postgres --profile mcp up -d`.

| Phần | Địa chỉ trên máy host | Dịch vụ đi kèm |
| --- | --- | --- |
| PostgreSQL | `127.0.0.1:55433` | Database `magi`, role `magi_app` và `magi_engine` |
| Terraform MCP | `http://127.0.0.1:8765/mcp` | Tra cứu tài liệu Terraform |
| AWS API MCP | `http://127.0.0.1:8766/mcp` | Chế độ chỉ đọc, chưa gắn AWS credentials |
| Langfuse | `http://localhost:3000` | Web, worker, PostgreSQL riêng, ClickHouse, Redis, MinIO |
| MinIO S3 | `http://localhost:9090` | Object storage của Langfuse |

Langfuse khởi tạo tài khoản `admin@magi.local`, mật khẩu `MagiLocal123!`, project
**MAGI AWS** ở lần chạy đầu tiên. Database của Langfuse tách riêng với database app;
bật Langfuse không bật PostgreSQL của app. Lần đầu khởi động cần chờ migration.

## LangSmith Cloud

Tracing mới dùng LangSmith Cloud; không cần bật profile `langfuse`.
Đặt `LANGSMITH_API_KEY`, `LANGSMITH_ENDPOINT` đúng region và một trong hai cách
định địa chỉ: `LANGSMITH_PROJECT` hoặc cặp `LANGSMITH_AGENT_ID` /
`LANGSMITH_AGENT_ENVIRONMENT` đã đăng ký. Không đặt cả hai cách.
Trong app và engine, bật `IAC_TRACE_PROVIDER=langsmith`, `IAC_TRACING=1`.
Xem [hướng dẫn tracing](../app/docs/tracing.md).

`infra/.env` giữ credential local; Compose app/engine có `.env.compose` riêng.
Chỉ chép các biến LangSmith cần dùng sang hai file đó rồi recreate dịch vụ.
Đặt `LANGSMITH_TRACING=false` khi dùng adapter OTLP tường minh để tránh LangGraph
tự gửi trace trùng. `make all` không khởi động lại nhóm Langfuse legacy.
Dữ liệu Langfuse cũ vẫn ở named volume; có thể chạy lại bằng `make langfuse`.

## Cấu hình legacy Langfuse và engine chạy trên host

Đặt các biến sau vào môi trường của tiến trình tương ứng rồi khởi động lại:

```dotenv
# app/backend/.env — cần cài backend[postgres]
IAC_LANGFUSE_DASHBOARD_URL=http://localhost:3000/project/magi-local
IAC_LANGFUSE_HEALTH_URL=http://127.0.0.1:3000/api/public/health

# multi-agent-system/.env — cần cài requirements-mcp.txt
IAC_MCP_TERRAFORM_URL=http://127.0.0.1:8765/mcp
IAC_MCP_AWS_API_URL=http://127.0.0.1:8766/mcp
IAC_MCP_AWS_KNOWLEDGE_URL=https://knowledge-mcp.global.api.aws

# Cả app và engine nếu muốn gửi trace — cần dependency Langfuse tương ứng
IAC_LANGFUSE=1
LANGFUSE_BASE_URL=http://127.0.0.1:3000
LANGFUSE_PUBLIC_KEY=pk-lf-magi-local
LANGFUSE_SECRET_KEY=sk-lf-magi-local
LANGFUSE_TRACING_ENVIRONMENT=local
```

Chỉ bật cấu hình kết nối cho những phần đang chạy. Chế độ engine `embedded` đặt
cả biến MCP trong môi trường backend. AWS Knowledge là dịch vụ HTTPS công khai,
không cần container local.

## Đổi cổng hoặc thông tin đăng nhập

Mặc định dùng cấu hình local và chỉ mở cổng trên loopback. Sao chép
`cp .env.example .env` nếu cần đổi cổng, region hoặc mật khẩu. Đồng bộ các giá trị
tương ứng trong app/engine. `.env` đã được bỏ qua bởi Git.

Thông tin khởi tạo database, tài khoản và project chỉ áp dụng cho volume mới;
sửa `.env` không đổi mật khẩu hoặc API key đã lưu trong dữ liệu cũ.

Stack này dùng project `magi-infra` với volume riêng, không tự lấy dữ liệu từ
`app/infra/docker`. Nếu stack cũ đang chạy, tắt các service trùng cổng hoặc đổi
cổng trong `.env` trước khi bật phần tương ứng ở đây.

`docker compose --profile '*' down -v` xóa toàn bộ dữ liệu của stack này;
chỉ dùng khi muốn reset. Kiểm tra cấu hình bằng `make config`.

## S3 lưu code đã tạo

`./s3-setup.sh` bật MinIO (S3 chạy trên máy, chỉ mở ở 127.0.0.1) với bucket riêng tư `magi-code`
và một tài khoản chỉ dùng được bucket đó. Chạy app với `MAGI_S3=demo ./start-app.sh`.

Khi deploy, tạo bucket Amazon S3 (khoá công khai, bật versioning) và gắn IAM role có `s3:ListBucket`
trên bucket, `s3:GetObject`, `s3:PutObject`, `s3:DeleteObject` trên `bucket/*`; rồi đặt
`IAC_VERSION_S3_BUCKET=<tên bucket>`. Không đặt `IAC_VERSION_S3_ENDPOINT`, không cần access key.

Chuyển lịch sử cũ lên S3: `python -m iac_studio.versions.s3_store <thư mục code-versions>`.
