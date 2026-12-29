# GitHub Actions cho ba repo MAGI

Mỗi repo có CI riêng trên pull request vào `main`, push vào `main` và Run workflow.
Không cần AWS để chạy test. Chỉ job phát hành từ `main` mới xin quyền AWS tạm thời.
Bảo vệ nhánh `main` và yêu cầu review khi thay đổi workflow, script CI hay Dockerfile.

| Repo | Kiểm tra | Phát hành |
| --- | --- | --- |
| [app](https://github.com/magi-aws/app/blob/main/.github/workflows/ci.yml) | Backend, PostgreSQL tạm, build TypeScript và Chromium với một bản agent được ghim | Đẩy `magi/web` và `magi/backend` cùng tag |
| [multi-agent-system](https://github.com/magi-aws/multi-agent-system/blob/main/.github/workflows/ci.yml) | Test engine với SQLite và PostgreSQL 17, dữ liệu IaCGen trong repo và 1.000 ca fixture | Đẩy `magi/engine` |
| [infra](../.github/workflows/ci.yml) | cfn-lint ở hai vùng, test cấu hình, phân quyền và thay đổi từng thành phần | [Release staging](../.github/workflows/staging.yml) tạo và thực thi change set đã duyệt |

Cả ba container cùng chạy trong một task ECS. Chỉ infra cập nhật stack
`magi-runtime-staging`. [Hàng đợi GitHub Actions](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/control-workflow-concurrency)
tuần tự hóa các lượt phát hành. Khi chỉ nhận tag app, infra giữ nguyên image engine.
Khi chỉ nhận tag agent, infra giữ nguyên cả hai image app. Không tự động thay đổi
VPC, DB, Cognito, SageMaker, migration hay production.

## 1. Kích hoạt CI

- Đưa các file cần thiết lên từng repo, gồm workflow, script, test, dữ liệu fixture
  và mã nguồn mới. Loại secret, dữ liệu người dùng và môi trường ảo. Đưa bản agent
  lên trước và chạy CI của agent.
- Trong Settings → Secrets and variables → Actions của app, đặt variable `AGENT_SHA`
  bằng SHA đầy đủ 40 ký tự của commit agent đã duyệt. Nếu agent riêng tư, tạo SSH
  deploy key chỉ đọc cho repo agent và lưu private key trong secret `AGENT_READ_KEY`
  của app. [GITHUB_TOKEN](https://docs.github.com/en/actions/concepts/security/github_token)
  của app chỉ có quyền ở repo app. Không cấp quyền ghi cho khóa này. Chỉ cho phép
  người tin cậy tạo nhánh nội bộ vì họ có thể thay đổi workflow để đọc secret.
- PR từ fork và Dependabot của app chỉ build frontend, không tải agent riêng tư.
  Chạy đầy đủ trên nhánh tin cậy trước khi merge. Khi nâng phiên bản agent, cập nhật
  `AGENT_SHA` và chạy lại CI app để xác nhận tương thích. Agent không cần checkout app.

## 2. Kích hoạt phát hành image

[delivery.yml](../aws/delivery.yml) cấp bốn IAM role với [GitHub OIDC](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws)
và tạo ba ECR repo dùng tag bất biến, giữ lại khi xóa stack. Không lưu AWS access
key trong GitHub. Dùng tài khoản staging. Nếu đã có các ECR repo trùng tên,
cần import hoặc điều chỉnh template trước. Không xóa image đang chạy.

Từ `infra/`, sau khi đăng nhập SSO, xem trước change set bên dưới. Mặc định
`CreateProvider=false` dùng provider có sẵn trong tài khoản. Đặt `true` chỉ khi
chưa có provider cho `token.actions.githubusercontent.com`. Xác nhận định dạng
claim `sub` trước khi tạo stack. Nếu GitHub dùng ID bất biến, truyền thêm các
tham số `AppRepository`, `AgentRepository`, `InfraRepository` theo đúng định dạng
`magi-aws@OWNER_ID/app@REPO_ID` và tên repo tương ứng. Không dùng wildcard.

```bash
aws cloudformation deploy --region "${AWS_REGION:?}" --stack-name magi-delivery \
  --template-file aws/delivery.yml --capabilities CAPABILITY_IAM \
  --parameter-overrides CreateProvider=false --no-execute-changeset
```

Duyệt và thực thi thay đổi sau khi kiểm tra quyền và chi phí. Khai báo các
**Actions variables** sau tại từng repo, dùng outputs của stack.

| Repo | Cấu hình |
| --- | --- |
| Cả ba | `AWS_ACCOUNT_ID`, `AWS_REGION` |
| app | `PUBLISH_ROLE_ARN` từ `AppPublishRoleArn`, `RDS_CA_SHA256` của [CA RDS](https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem) đã kiểm duyệt |
| multi-agent-system | `PUBLISH_ROLE_ARN` từ `AgentPublishRoleArn`, `RDS_CA_SHA256` như app |
| infra | `PLAN_ROLE_ARN`, `DEPLOY_ROLE_ARN`, `STACK_ROLE_ARN` từ `PlanRoleArn`, `DeployRoleArn`, `StackRoleArn` |

Bật `PUBLISH_ENABLED=true` riêng ở app và agent khi sẵn sàng. Push hoặc chạy
workflow trên `main` để test, build, kiểm tra container không có mạng và push
image. Lấy tag `<commit>-<run_id>-<attempt>` và digest trong job summary.
Kiểm tra kết quả scan ECR trước khi duyệt. Scan khi push không tự chặn rollout.

## 3. Triển khai staging

1. Hoàn thành [đầu vào runtime](../aws/README.md), gồm migration và role
   `magi-staging-cloudformation` tin cậy CloudFormation. Role này do quản trị
   cấp riêng, chỉ quản lý tài nguyên runtime trong tài khoản staging. Giới hạn
   PassRole vào task role và execution role, áp dụng permissions boundary.
2. Sao chép [staging.json.example](../aws/staging.json.example) thành
   `aws/staging.json` trong repo infra riêng tư. Thay toàn bộ giá trị mẫu,
   chỉ đưa ARN secret DB vào Git. Ba image được tra theo digest trong ECR.
3. Tạo GitHub Environment `staging` trong infra, chỉ cho nhánh `main` và yêu cầu
   người duyệt độc lập. Xác nhận [gói GitHub hỗ trợ approval cho repo này](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments).
   Khi chưa có bảo vệ phù hợp, giữ `STAGING_ENABLED` tắt. Khi đó workflow chỉ
   tạo change set để duyệt thủ công trên AWS. Không bật tự động thực thi nếu
   chưa có người duyệt. Việc tạo change set đầu tiên có thể để lại stack ở
   `REVIEW_IN_PROGRESS`. Giải quyết change set đang chờ trước khi chạy lại.
4. Khi đã bảo vệ environment, đặt `STAGING_ENABLED=true` ở infra. Trong Actions →
   Release staging → Run workflow, chọn main, nhập cả `app_tag` và `agent_tag`,
   bật `update_runtime` cho lần đầu. Xem summary job plan, đối chiếu digest,
   quyền IAM và thay đổi tài nguyên. Chỉ duyệt sau khi đã bảo toàn dữ liệu cần giữ.
5. Các lần sau chỉ nhập tag của phần cần thay. Chỉ bật `update_runtime` khi chủ
   đích áp dụng lại cả template và cấu hình. Sau triển khai, kiểm tra ALB, ECS,
   đăng nhập Cognito và tải ZIP trên mạng nội bộ. Để quay lui, sử dụng lại tag
   bất biến đã kiểm tra. ECS chỉ tự quay lui được khi có deployment tốt trước đó.

**Tùy chọn tự động gửi yêu cầu staging.** Sau lần triển khai đầu, nếu muốn tự động
chuyển tag mới sang infra, dùng GitHub App riêng chỉ cài vào repo infra, quyền
Actions write để gọi workflow_dispatch. Cấu hình variable `DISPATCH_CLIENT_ID`
và secret `DISPATCH_PRIVATE_KEY` trong từng repo được phép yêu cầu phát hành.
Quyền này có thể kích hoạt workflow khác trong infra, nên giới hạn người sửa
workflow và dùng ứng dụng tách biệt với khóa đọc agent. Để trống hai giá trị này
nếu muốn nhập tag thủ công. Không cấp quyền CloudFormation cho app hoặc agent.

**Giới hạn** — thay task staging có thể làm gián đoạn dịch vụ và mất dữ liệu
SQLite/Git cục bộ kể cả khi chỉ đổi một image. Dùng dữ liệu tổng hợp trước khi
chuyển trạng thái sang kho bền vững. Chưa bật production.

## Chạy local

Dùng Python 3.12, Bash, Make, Git. App cần Node 22.12+, Chromium và PostgreSQL
server cục bộ. Chạy từng khối từ repo tương ứng. Dùng `PG_BIN` nếu `pg_config`
không trỏ tới bộ server. App tự tạo cluster tạm qua Unix socket, hoặc dùng
`IAC_TEST_POSTGRES_URL` trỏ tới DB test riêng có quyền tạo schema.

```bash
# multi-agent-system/
python3.12 -m venv .venv
bash ci/install.sh
make ci
```

```bash
# app/ với checkout agent bên cạnh hoặc đặt IAC_AGENT_DIR
python3.12 -m venv backend/.venv
bash scripts/ci/install.sh
(cd frontend && npm ci && npx playwright install --with-deps chromium)
make ci
```

```bash
# infra/
uv run --no-project --with cfn-lint==1.64.0 make ci
```
