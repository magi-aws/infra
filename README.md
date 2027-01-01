# Hạ tầng của Multi-Agent-Generation-IaC-for-AWS

Hạ tầng viết bằng CloudFormation và triển khai qua GitHub Actions.

## Các thành phần

Mỗi thành phần có một template và một workflow riêng.

| Workflow | Template | Tạo ra |
| --- | --- | --- |
| App - Network | [stacks/app/network.yml](stacks/app/network.yml) | VPC, 2 public subnet, 2 private subnet, security group |
| App - Storage | [stacks/app/storage.yml](stacks/app/storage.yml) | S3 bucket chứa code được tạo |
| App - Database | [stacks/app/database.yml](stacks/app/database.yml) | RDS PostgreSQL Multi-AZ, mật khẩu trong Secrets Manager |
| App - Images | [stacks/app/images.yml](stacks/app/images.yml) | Kho ECR, build và đẩy image |
| App - Load Balancer | [stacks/app/loadbalancer.yml](stacks/app/loadbalancer.yml) | Application Load Balancer |
| App - Sign-in | [stacks/app/signin.yml](stacks/app/signin.yml) | Cognito user pool |
| App - IAM roles | [stacks/app/iam.yml](stacks/app/iam.yml) | Role cho server và container |
| App - Servers | [stacks/app/servers.yml](stacks/app/servers.yml) | ECS cluster, 2 EC2 trong Auto Scaling group |
| App - Containers | [stacks/app/containers.yml](stacks/app/containers.yml) | ECS service chạy frontend, backend, engine |
| LLM - Storage | [stacks/llm/storage.yml](stacks/llm/storage.yml) | S3 bucket chứa dữ liệu huấn luyện và file mô hình |
| LLM - IAM role | [stacks/llm/iam.yml](stacks/llm/iam.yml) | Role cho SageMaker |
| LLM - Model Registry | [stacks/llm/registry.yml](stacks/llm/registry.yml) | SageMaker Model Registry |

## Cách chạy

Vào tab **Actions**, chọn workflow, bấm **Run workflow** rồi chọn:

- `plan`: xem trước thay đổi
- `apply`: tạo hoặc cập nhật
- `destroy`: xóa

Sửa thành phần nào thì chỉ chạy lại workflow đó. Lần đầu tạo thì đi từ trên xuống theo bảng, khi xóa thì đi từ dưới lên.

GitHub mượn role trong [aws/github-access.yml](aws/github-access.yml) để làm việc với AWS, không dùng access key.

Phiên bản app và engine nằm trong [images/versions.env](images/versions.env).

## Thư mục

| Thư mục | Nội dung |
| --- | --- |
| `stacks/` | Template CloudFormation |
| `aws/` | Role cho GitHub Actions |
| `ci/` | Script các workflow dùng chung |
| `images/` | Dockerfile và script chuẩn bị database |

## Chạy trên máy local

`docker-compose.yml` có PostgreSQL, Terraform MCP và Langfuse cho lúc phát triển.

```bash
make postgres
make mcp
make down-all
```

Kiểm tra template: `make ci` (cần `cfn-lint`).
