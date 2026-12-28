# MAGI AWS — kế hoạch mở beta cho người dùng thật

Cập nhật ngày 27/12/2026. **Toàn bộ dịch vụ vận hành staging và production đặt trên AWS.** CloudFormation quản lý hạ tầng, Cognito quản lý danh tính, SageMaker AI quản lý LLM và CloudWatch theo dõi ứng dụng. Ưu tiên Lambda cho xử lý ngắn và ECS trên Fargate cho container chạy lâu. Đây là thiết kế đích cho ba repo cùng workspace. Chưa tạo stack hoặc xác nhận bản phát hành AWS.

Compose và các tùy chọn Supabase, LangSmith, Langfuse có thể tiếp tục phục vụ phát triển cục bộ. Production chỉ dùng nhà cung cấp AWS, vô hiệu hóa xuất trace, model fallback và MCP bên ngoài. Đóng gói sẵn model, dependency, Terraform và provider mirror vào S3/ECR khi build để lúc chạy không cần tải từ registry bên ngoài.

**Đích đầu tiên** là một người được mời có thể đăng nhập, mô tả hạ tầng bằng tiếng Việt hoặc tiếng Anh, trả lời phần còn thiếu, xem kiến trúc, chọn từng tài nguyên để đọc cấu hình hoặc Terraform, tải mã và mở lại đúng phiên bản. Bắt đầu với S3 riêng có versioning và VPC có subnet riêng, EC2 cô lập, security group và route table. Với yêu cầu ngoài phạm vi, nêu rõ phần chưa hỗ trợ và xin quyết định trước khi đổi thiết kế.

[Thử trình xem IaC](../app/docs/inspector-preview.html) bằng cách mở tệp trong trình duyệt từ checkout của app. Chọn EC2 → Mã IaC → Cả tệp → dòng khai báo S3 → khối versioning. Mẫu dùng dữ liệu tĩnh của ca `private-ec2-s3`, không kết nối AWS. [Đặc tả UI và các đoạn demo đã xem](../app/docs/inspector-design.md).

**Hai luồng có quyền riêng.** CloudFormation dựng môi trường chạy MAGI. Engine tiếp tục tạo Terraform cho người dùng. Đề xuất beta cho phép xem, kiểm tra và xuất mã. Đặt `IAC_DEPLOYMENT_ENABLED=0`, chặn cả route plan/apply và không cấp IAM tạo hạ tầng khách hàng cho API hoặc worker. Luồng [triển khai Terraform đã có](../multi-agent-system/docs/deployment.md) cần thử riêng trong tài khoản đích cô lập trước khi mở cho nhiều khách hàng.

**Trạng thái hiện tại.** [Kiểm thử local](../app/docs/testing.md#local-aws-integration-checks) đã đạt. [Staging nội bộ](aws/README.md) có bốn template runtime và một template IAM/ECR, còn thiếu các phụ thuộc mạng, image và xác minh AWS thật. Chưa mở beta. Sơ đồ serverless bên dưới mô tả kiến trúc đích.

## Việc cần làm trước

| Thứ tự | Phần việc và nơi sửa | Điều kiện nghiệm thu |
| --- | --- | --- |
| 1 · App | Đã sửa khởi tạo EmbeddedEngine khi tắt deployment. Chốt commit engine chứa agent_loop, deployment, intake và các phụ thuộc đang dùng. | Chạy lại từ checkout sạch với engine đúng phiên bản và PostgreSQL test riêng. Không bật apply để chữa test. |
| 2 · App | [App.tsx](../app/frontend/src/app/App.tsx) đã mở hội thoại thật tại `/`. Console mẫu chỉ tải tại `/?demo=console` trong chế độ phát triển hoặc build demo. Bản phát hành loại bỏ console mẫu. Kiểm tra tiếp phân quyền tài khoản và phục hồi phiên khi có tải. | Tài khoản mới thấy trang trống, tạo run được, reload từ API còn dữ liệu. Không có project hay số liệu giả trên màn hình thật. |
| 3 · App + engine | Bổ sung vị trí mã vào API tài nguyên, nối canvas với panel Cấu hình / Mã IaC và giữ Ask MAGI. Dùng một sơ đồ hiện có cho bản đầu. | Chọn đúng mã hai chiều, kể cả hai subnet cùng loại, S3 có nhiều block và lịch sử. Truy cập chéo trả 404. |
| 4 · Infra + model | Xác nhận tài khoản, vùng, hạn mức GPU, mục đích sử dụng model, ngân sách tối đa mỗi tháng và origin đăng nhập. Tạo change set staging cho lớp nền và Cognito, làm thử một lệnh gọi SageMaker với dữ liệu tổng hợp. | Có chi phí dự kiến, quyền sử dụng, latency và JSON hợp lệ cho từng vai trò của model. Có lệnh dừng tài nguyên tính phí. |
| 5 · App + engine | Đã có Cognito, SageMaker và chỉ số CloudWatch trong mã. Kiểm tra với dịch vụ thật, chuyển trạng thái engine và lịch sử sang Aurora/S3, tách Lambda và Fargate qua SQS, chuyển hội thoại sang nhận việc rồi poll. | Dừng worker giữa chừng, gửi trùng message, deploy phiên bản mới và mở lại chat vẫn giữ đúng nội dung, quyền và ngân sách. |
| 6 · Infra | Triển khai đủ stack staging, chạy nghiệm thu, diễn tập khôi phục. Đưa cùng bộ artifact đã kiểm tra lên production và mời nhóm nhỏ. | Đạt tất cả tiêu chí mở beta, theo dõi được một phiên đầu cuối và có thể quay lại bản trước. |

### Lịch dự kiến ban đầu

- **0–4 giờ** — chốt ba SHA, tái lập lỗi, sửa fixture và bộ đánh giá. Kiểm tra quota, giấy phép, quyền CI và chi phí GPU ngay song song với việc này. Chưa có quota thì vẫn làm tiếp bằng fixture.
- **4–24 giờ** — đưa luồng thật trở lại UI, chạy ca S3 từ chat tới tải ZIP. Tạo mẫu CloudFormation nền cho staging, kiểm tra mô hình chi phí và đường kết nối. Chốt giao diện JSON dùng chung cho model. Tạo thử luồng Cognito PKCE và đo một job thật để chọn Lambda hay Fargate cho engine.
- **24–48 giờ** — hoàn tất lựa chọn tài nguyên hai chiều cho hai ca mục tiêu, test bằng hai tài khoản, thử SageMaker nếu đã có hạn mức và ngân sách. Đầu ra kỳ vọng là bản trình diễn nội bộ có bằng chứng và danh sách phần còn thiếu.
- **Sau đó** — ưu tiên tuần tự việc lưu dữ liệu, hàng đợi, staging và kiểm tra phục hồi. Ước lượng lại lịch mở beta sau khi hoán đổi Cognito, chạy thử worker và đo model thật. Mốc 2–3 tuần trước đây chưa tính chuyển danh tính, cache, giám sát và vòng đời model trên AWS. Không lấy mốc 48 giờ làm cam kết mở công khai.

## Bằng chứng tại checkout

App `3aebceb`, infra `adbef67`, engine `17f00c5` kèm thay đổi chưa commit. Có file engine đang dùng nhưng Git chưa theo dõi. Lưu manifest phát hành gồm ba SHA, digest image, model revision, prompt version, hash provider lockfile và migration ID. Chỉ đưa file nguồn cần thiết vào bản phát hành, loại trừ dữ liệu thử nghiệm, secret và binary máy cá nhân.

| Kiểm tra ngày 27/12/2026 | Kết quả quan sát |
| --- | --- |
| Engine, Python 3.12 | 277/277 đạt. Bộ đánh giá hành vi 1.000/1.000 dùng fixture và catalog. Chưa đo khả năng triển khai AWS hoặc chất lượng LLM bằng bộ này. |
| App backend, fixture | 188/188 đạt, gồm 8 ca với PostgreSQL 17 thật. 10 tài khoản gửi lệnh đồng thời, gửi lại và mở dữ liệu sau khi khởi động lại app trên cùng ổ đĩa. Chưa thử mất ổ hay tải 30 phút. |
| Frontend | Node 22.16 build đạt. Chromium với engine HTTP đạt 86/86. [Hai ca AWS local](../app/docs/testing.md#local-aws-integration-checks) trong bộ này kiểm tra đăng nhập PKCE, refresh, logout, từ chối sai state và ID token, cô lập tài khoản và ZIP Terraform. Dùng mô phỏng Cognito, SageMaker, MCP và JWT ký bằng khóa test. Từng có một timeout khi reload ở lần chạy trước, chưa tái hiện được. |
| Bản mẫu IaC | Chromium kiểm tra 6 node, 2 chế độ, S3 versioning và quay từ mã về EC2 ở 320, 390, 820, 1024, 1440 px. |
| Terraform | 4/4 mẫu từ trình duyệt khớp manifest và qua `fmt -check`, `init -backend=false`, `validate` với provider AWS 6.36.0 từ mirror. Không chạy plan/apply. Mẫu website public vẫn là EC2 HTTP công khai, chỉ mở chiều ra TCP 443. Không dùng mẫu đó để chạy MAGI hoặc đưa vào beta private. |
| MCP | CLI đã phân biệt tra cứu tự động và lời gọi do Planner chọn. Luồng S3 tiếng Việt qua Chromium, API, engine, AWS Knowledge MCP thật, Terraform và tải ZIP đạt. Kiểm tra được hash tài liệu trong ZIP. Fixture tự tra cứu. [Kiểm tra riêng Planner](../multi-agent-system/scripts/check-planner-mcp.py) dùng model theo kịch bản, xác nhận tài liệu trả về model. Chưa kiểm tra Terraform MCP thật và AWS API MCP ở lần chạy này. |
| [Qwen 3B trên Kaggle CPU](../multi-agent-system/experiments/kaggle-local-model/results/planner-mcp-2026-12-27/README.md) | 3 cấu hình × 2 phiên bản prompt. AWS Knowledge MCP thật đạt 6/6. Sau khi rút gọn tài liệu và ràng buộc JSON, thiết kế hợp lệ tăng từ 1/6 lên 6/6. Sau tra cứu chỉ còn một thiết kế được phép. Chưa chứng minh khả năng thiết kế mở và chưa có quyền sử dụng model này cho production. |
| Infra | Compose config đạt cả ba repo. [Năm template, gồm CI/CD](aws/README.md) qua cfn-lint cho us-east-1 và ap-southeast-1 cùng 13/13 test cấu hình. Chưa build image staging, tạo stack, gọi Cognito hay SageMaker thật. |

## Kiến trúc đích trên AWS

```mermaid
flowchart LR
  B[Trình duyệt] -->|Đăng nhập PKCE| I[Cognito User Pool]
  B --> C[CloudFront + WAF]
  C -->|Tệp tĩnh| W[S3 web riêng qua OAC]
  C -->|API không cache| H[API Gateway HTTP API]
  H -->|JWT authorizer| A[FastAPI trên Lambda]
  A --> P[(Aurora PostgreSQL Serverless v2)]
  A -.-> V[(ElastiCache Serverless Valkey)]
  P -->|Outbox| D[Lambda chuyển việc]
  D --> Q[SQS hội thoại và sinh IaC]
  Q --> L[Worker Lambda]
  Q --> F[DLQ]
  L --> P
  L --> M[SageMaker real-time endpoint]
  L --> O[S3 artifact riêng]
  L --> T[SQS kiểm tra Terraform]
  T --> E[ECS worker trên Fargate]
  T --> X[DLQ kiểm tra]
  E -->|Báo cáo theo job| O
  E --> R[SQS kết quả]
  R -->|Đối chiếu và công bố| L
  A -->|Kiểm tra owner| O
  A -.-> Z[CloudWatch + X-Ray]
  L -.-> Z
  E -.-> Z
  M -.-> Z
```

**Mặc định cho beta** là React trên S3/CloudFront, FastAPI qua adapter ASGI trên Lambda, Lambda xử lý từng bước ngắn của hội thoại và engine, Fargate kiểm tra Terraform trong container riêng. GPU chạy trên endpoint SageMaker. Không cần quản trị máy EC2 cho ứng dụng. Chi phí GPU, cơ sở dữ liệu, mạng và cache có thể vẫn phát sinh khi không có request.

**Khi nào dùng Fargate cho phần còn lại?** Hai Dockerfile [app](../app/backend/Dockerfile) và [engine](../multi-agent-system/Dockerfile) hiện khởi động Uvicorn và trỏ tới SQLite trong `/data`. Chúng chưa phải Lambda handler hay SQS consumer. Đo thời gian, bộ nhớ, kích thước image và khả năng lưu checkpoint của mỗi bước trên staging. Nếu p99 thời gian vượt 80% timeout cấu hình, cần tiến trình sống lâu hoặc không thể tách bước an toàn, chuyển riêng worker này thành ECS Service trên Fargate đọc SQS. Nếu FastAPI cần tiến trình liên tục, dùng [API Gateway → VPC Link → ALB nội bộ](https://docs.aws.amazon.com/apigateway/latest/developerguide/http-api-develop-integrations-private.html) → ECS Fargate ở hai AZ, giữ nguyên JWT và đường dẫn API. Vẫn trả 202 cho việc lâu. Mỗi hàng đợi chỉ bật một kiểu consumer ở một thời điểm, chuyển sau khi ngừng nhận việc và xử lý hết job đang chạy.

### CloudFormation trong infra/aws/

| Stack theo thứ tự | Tài nguyên và quyết định triển khai |
| --- | --- |
| [private-data.yml](aws/private-data.yml) | Đã có template. VPC, hai subnet app và hai subnet DB cô lập, SG client → SG DB chỉ TCP 5432, Aurora PostgreSQL Serverless v2, TLS, mã hóa, backup, snapshot. Xem [kiểm tra trước triển khai](aws/README.md). |
| `foundation.yml` | Đề xuất dùng VPC và subnet ứng dụng từ private-data. Thêm ECR, KMS, Secrets Manager, S3 gateway endpoint. Cấp đường truy cập AWS cần thiết cho ECR, SQS, Logs, SageMaker Runtime và JWKS Cognito. Kiểm tra đường ra HTTPS tới issuer JWKS thật từ subnet riêng. Không thêm đường Internet vào bảng route DB. |
| [identity.yml](aws/identity.yml) | Đã có pool Cognito chỉ nhận thư mời, MFA TOTP, public client dùng code, refresh và thu hồi token, domain, scope `magi/api` và nhóm `admins`. Cần kiểm tra email, MFA và tách pool giữa các môi trường. |
| `data.yml` | S3 artifact và S3 lưu model có versioning, chặn public. Retain khi xóa/thay thế. Bật `AWS::ElastiCache::ServerlessCache` engine Valkey qua tham số sau khi có số liệu cache. |
| `observability.yml` | CloudWatch log groups có retention, dashboard, alarm, SNS, X-Ray và AWS Budgets. Tạo alarm dùng cho rollback trước khi cập nhật model. Gán tên dịch vụ, môi trường và endpoint ổn định để tránh phụ thuộc vòng giữa stack. |
| `model-lifecycle.yml` | S3 lưu bộ đánh giá đã phiên bản hóa, ECR, SageMaker Pipelines, Model Package Group, IAM cho pipeline và EventBridge nhận trạng thái phê duyệt. |
| [inference.yml](aws/inference.yml) | Stack tùy chọn tạo endpoint GPU tính phí, dùng package có phiên bản từ Model Registry, network isolation, autoscaling 1–2 máy và cảnh báo lỗi. Cần kiểm tra phê duyệt package, giới hạn chi phí và rollback trước khi dùng. |
| [runtime.yml](aws/runtime.yml) | Đã có cấu hình staging nội bộ, một task Fargate riêng chạy Nginx, backend và engine. Cần ALB, endpoint VPC, proxy JWKS, image và secret đã chuẩn bị. Trạng thái engine và lịch sử Git còn ở đĩa tạm. Chưa có Lambda, SQS, Valkey hay autoscaling ứng dụng. |
| `edge.yml` | S3 web riêng và [CloudFront OAC](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-restricting-access-to-s3.html), WAF, Route 53 và ACM nếu dùng tên miền riêng. Chứng chỉ CloudFront và web ACL phạm vi CloudFront triển khai ở `us-east-1`. Chuyển tiếp Authorization, Origin, Idempotency-Key, query, method và body tới API. Giữ nguyên lỗi JSON. |
| [delivery.yml](aws/delivery.yml) | [GitHub Actions](ci/README.md) riêng cho app, agent và infra. OIDC tách role publish, tạo change set và thực thi. Infra cập nhật theo digest từng thành phần trên cùng task. Cần bật bảo vệ environment staging, kiểm tra quyền và rollout thật. |

Dùng tham số riêng cho mỗi môi trường, chỉ truyền ARN secret và các ID công khai, không xuất mật khẩu. Nếu chưa có tên miền ổn định, dựng web trước ở trạng thái khóa, sau đó cập nhật callback, logout và origin chính xác trước khi mời người dùng. Kiểm tra `IAC_ALLOWED_HOSTS`, `IAC_ALLOWED_ORIGIN`, PKCE, CORS và giới hạn body trong [HTTP policy](../app/backend/iac_studio/http.py). Áp dụng throttling và xác thực ngay tại API, kiểm tra cả đường gọi trực tiếp không qua CloudFront.

### Cognito và dữ liệu người dùng

1. **Đăng nhập.** Dùng Cognito Managed Login với [Authorization Code + PKCE S256](https://docs.aws.amazon.com/cognito/latest/developerguide/authorization-endpoint.html), public client không có secret, kiểm tra state và nonce, callback HTTPS chính xác. Tắt tự đăng ký ở beta, yêu cầu MFA cho pool production. Kiểm tra SES gửi thư mời và khôi phục đến địa chỉ đã xác minh. Không cấp AWS credentials cho trình duyệt.
2. **Frontend.** [Cognito](../app/frontend/src/features/auth/Cognito.tsx) dùng code + PKCE, sessionStorage, tự refresh và thu hồi refresh token khi logout. `/api/v1/auth/config` trả cấu hình công khai. Kiểm tra callback và vòng đời phiên trên domain thật trước khi mở beta.
3. **Backend.** [configured_auth](../app/backend/iac_studio/identity/configuration.py) hỗ trợ Cognito, Supabase và tắt auth cục bộ. Với staging và production, bắt buộc Cognito. [Bộ xác thực](../app/backend/iac_studio/identity/cognito.py) kiểm tra chữ ký RS256, issuer, thời hạn, `token_use=access`, client, scope `magi/api`, sub và nhóm admins. Khi thêm API Gateway, dùng [JWT authorizer](https://docs.aws.amazon.com/apigateway/latest/developerguide/http-api-jwt-authorizer.html) có scope cho route riêng tư.
4. **Quyền sở hữu.** Ánh xạ duy nhất `(issuer, sub)` sang ID nội bộ bất biến. Nếu đã có tài khoản Supabase, kiểm kê dữ liệu và lập bảng ánh xạ đã xác minh trước chuyển đổi. Không ghép chỉ theo email. So sánh số chat, phiên bản, run và artifact theo owner trước và sau migration. Worker phải nạp actor từ lệnh đã xác thực, không sử dụng mặc định admin của [context.py](../app/backend/iac_studio/identity/context.py). Kiểm tra quyền lại trước mỗi lần trả dữ liệu hoặc ký URL.

### Chuyển runtime

1. **Dữ liệu.** Tái dùng [PostgresConversationRepository](../app/backend/iac_studio/assistant/postgres.py). Đã tách DDL sang [migration](../app/backend/iac_studio/migrate.py) khi dùng PostgreSQL được quản lý. Thêm adapter PostgreSQL cho [RunStore](../multi-agent-system/iac_agent/repository.py), idempotency, lease, budget, checkpoint và project/cost nếu mở các route đó. Gắn owner vào từng khóa và truy vấn. Giới hạn concurrency theo tổng kết nối DB, đo thời gian resume trước khi bật [auto-pause](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-serverless-v2-auto-pause.html).
2. **Chấp nhận yêu cầu.** [Các POST hội thoại](../app/backend/iac_studio/assistant/routes.py) đang đợi service xử lý. HTTP API có [giới hạn tích hợp 30 giây](https://docs.aws.amazon.com/apigateway/latest/developerguide/http-api-quotas.html). Đưa cả intake và generation có gọi model ra khỏi request. Ghi lệnh, owner, revision dự kiến, idempotency key và outbox trong cùng transaction. Trả 202 cùng conversation ID, command ID, version và trạng thái. UI poll GET với backoff, giữ nguyên tin nhắn đang gửi. Cùng key và body trả cùng receipt, khác body trả 409.
3. **Chạy nền.** Sau commit gửi SQS ngay, quét lại outbox chưa chuyển. Chỉ gửi ID, worker nạp owner từ DB. Tách xử lý một job khỏi [RunService](../multi-agent-system/iac_agent/service.py) để Lambda không tạo thread dispatcher khi khởi động. Tái dùng claim, heartbeat và checkpoint. Dừng khi mất lease, bỏ qua job cũ hoặc đã kết thúc. WAITING_FOR_INPUT lưu trạng thái rồi kết thúc, câu trả lời tạo job mới. Với Lambda đặt batch 1, [visibility timeout tối thiểu 6 lần timeout worker](https://docs.aws.amazon.com/lambda/latest/dg/services-sqs-configure.html), giới hạn retry và đưa lỗi kéo dài vào DLQ. Dừng sớm và lưu checkpoint trước hạn Lambda. Không tự gọi lại tác vụ chưa biết kết quả nếu có tác động bên ngoài.
4. **Artifact.** Lưu nguồn, graph, manifest, check report và ZIP ở S3 theo owner/run/hash, công bố con trỏ sau khi xác minh hash. Thay [LocalGitVersionStore](../app/docs/generated-code-versions.md) bằng adapter giữ hợp đồng history/save/read/diff và tương thích ID commit. Có thể lưu Git bundle bất biến trên S3 và cập nhật head bằng so sánh phiên bản trong DB. Dùng thư mục tạm riêng cho từng job rồi dọn. Kiểm tra owner trước mỗi lần đọc và chỉ ký URL tải ngắn hạn cho đúng object. Không công khai state hay ghi prompt/mã vào log.
5. **Kiểm tra Terraform.** Chạy validator ECS Fargate ở subnet riêng với CLI và provider mirror đã pin, không có quyền deploy hay quyền đọc dữ liệu khách khác. Cấp URL ký ngắn hạn đúng input/output sau khi nhận job, không ghi URL vào log. Trả ID và hash qua queue kết quả. Worker kiểm tra lại job, owner, phiên bản và hash trước khi publish. Gia hạn thời gian ẩn message khi còn heartbeat. Chỉ xác nhận sau khi ghi kết quả để SQS có thể phát lại nếu validator dừng đột ngột. Đối chiếu hash, chạy fmt/check và validate với backend tắt. Hiển thị đúng tên và kết quả từng bước. Không suy ra đã deploy hay an toàn tuyệt đối từ một lần validate.

## SageMaker và điều kiện chọn model

- [Kết quả ngày 24/12](../multi-agent-system/experiments/kaggle-local-model/KAGGLE-RESULTS-2026-12-24.md) ghi nhận 24/54 ca đạt với Qwen2.5-3B, 4/54 khi chuyển intake sang 0.5B. Đây là số liệu trên bộ thử synthetic của engine. Đánh giá riêng luồng trò chuyện của app. [Giấy phép 3B đúng revision đã thử](https://huggingface.co/Qwen/Qwen2.5-3B-Instruct/blob/aa8e72537993ba99e69dfaafa59ed015b17504d1/LICENSE) giới hạn trong nghiên cứu và đánh giá. Nếu chưa có quyền khác, giữ model này ở môi trường thử nghiệm. Ưu tiên model người dùng đã có quyền triển khai. Có thể đối chứng [Qwen2.5-7B-Instruct, Apache 2.0](https://huggingface.co/Qwen/Qwen2.5-7B-Instruct/blob/main/LICENSE) nếu chưa chốt model.
- Nếu LLM cần GPU, đề xuất **SageMaker real-time GPU** cho chat, có chi phí khi giữ máy sẵn sàng. [Serverless Inference](https://docs.aws.amazon.com/sagemaker/latest/dg/serverless-endpoints.html) không hỗ trợ GPU, RAM tối đa 6 GB. Đo độ trễ từng call theo [giới hạn 60 giây của InvokeEndpoint](https://docs.aws.amazon.com/sagemaker/latest/APIReference/API_runtime_InvokeEndpoint.html). Nếu cần giảm về 0 khi rảnh và chấp nhận đợi, thử [Async Inference](https://docs.aws.amazon.com/sagemaker/latest/dg/async-inference.html) riêng với S3, thông báo hoàn tất, lưu checkpoint và tiếp tục job. Không giữ worker chờ GPU khởi động.
- Đã thêm provider `sagemaker` ở [app](../app/backend/iac_studio/llm/configuration.py) và [engine](../multi-agent-system/iac_agent/llm/configuration.py), kể cả override intake. Giữ contract `generate(prompt, context) -> dict`. Worker dùng SDK và quyền InvokeEndpoint trên đúng ARN. Khóa schema request/response theo container, giới hạn token và thời gian, kiểm tra cấu trúc và nguồn facts. Không fallback âm thầm sang fixture. Test JSON lỗi, timeout, throttling và vượt quota. Theo dõi version model, số token, độ trễ và lỗi theo vai trò.
- Ước chi phí theo vùng trước khi dựng GPU. Tổng tháng gồm giờ endpoint × đơn giá × số instance, ACU-giờ, lưu trữ, NAT/endpoint, truyền dữ liệu, log và số lượt chạy. Chia chi phí cho số run thành công để đánh giá. Đặt ngân sách và cảnh báo 50/80/100%, giới hạn job/user/ngày và concurrency. Cảnh báo ngân sách không tự dừng tính phí. Với staging, sau đo dừng runtime, xóa stack inference chuyên biệt và xác minh endpoint đã bị xóa. Không xóa endpoint dùng chung.

### Vòng đời LLM trên SageMaker AI

| Giai đoạn | Việc cần làm và bằng chứng |
| --- | --- |
| Chuẩn bị | Lưu phiên bản dataset tổng hợp hoặc đã ẩn danh, license, mã tiền xử lý, prompt, schema, tokenizer, model và hash lên S3. Cố định image ECR bằng digest. Tách dữ liệu train, dev và holdout. Không đưa hội thoại thật vào train mặc định. |
| Thử nghiệm | [SageMaker Pipelines](https://docs.aws.amazon.com/sagemaker/latest/dg/pipelines.html) điều phối xử lý, huấn luyện hoặc fine-tune khi cần và đánh giá. Cho phép bỏ qua huấn luyện với model có sẵn. Dùng [MLflow do SageMaker quản lý](https://docs.aws.amazon.com/sagemaker/latest/dg/mlflow.html) để so sánh tham số, độ trễ, chất lượng và chi phí giữa các lần chạy. Giới hạn quyền xem theo IAM. |
| Đánh giá | Chạy lại suite fixture để bắt lỗi logic, sau đó chạy luồng app + engine với model ứng viên trên holdout VI/EN. Tách kết quả intake, hỏi lại, thiết kế, validation và từ chối ngoài phạm vi. So với model đang phục vụ, không dùng tỷ lệ đạt fixture để duyệt LLM. |
| Duyệt | Đăng ký phiên bản vào [Model Registry](https://docs.aws.amazon.com/sagemaker/latest/dg/model-registry.html) với báo cáo, license, prompt version và schema. Chỉ package Approved mới được đưa vào change set production. EventBridge kích hoạt pipeline kiểm tra, người có quyền duyệt bản phát hành. |
| Đưa lên và quay lui | Test staging, kiểm tra quota đủ cho hai phiên bản và khả năng tương thích [deployment guardrails](https://docs.aws.amazon.com/sagemaker/latest/dg/deployment-guardrails.html). Với endpoint hỗ trợ, dùng blue/green, canary và CloudWatch alarm để tự quay lui khi lỗi hoặc latency tăng. Với ít lưu lượng, chạy bộ probe tổng hợp trước khi chuyển traffic. Giữ cặp endpoint config, prompt và schema tương thích để phục hồi. |
| Đánh giá lại và ngừng sử dụng | EventBridge lên lịch đánh giá hằng ngày trên mẫu chuẩn, chạy lại khi thay prompt, model, catalog hoặc provider. Khi chất lượng giảm, mở báo cáo và yêu cầu duyệt lại. Không tự huấn luyện hay tự đưa model mới lên production. Ngừng endpoint thừa sau cửa sổ rollback, giữ metadata và bằng chứng theo chính sách lưu trữ. |

## Vận hành trên AWS

### Giám sát ứng dụng và LLM

Dùng AWS Distro for OpenTelemetry (ADOT) cho [Lambda](https://docs.aws.amazon.com/lambda/latest/dg/monitoring-application-signals.html) và [ECS Fargate](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/application-metrics-cloudwatch.html), CloudWatch Application Signals, Logs, Metrics, Dashboards và X-Ray. Cần thêm adapter AWS vào [tracing app](../app/backend/iac_studio/tracing.py) và [tracing engine](../multi-agent-system/iac_agent/tracing.py). Hai nơi hiện chỉ nhận disabled, LangSmith hoặc Langfuse. Giữ giao diện span, nối trace qua outbox và SQS bằng metadata, tránh ghi hai lần cùng span. Chặn xuất dữ liệu ra SaaS ở production.

| Dashboard | Chỉ số và hành động |
| --- | --- |
| Ứng dụng | Dùng CloudWatch Synthetics kiểm tra trang đăng nhập và health. Chạy kiểm thử từ đăng nhập có MFA tới tải artifact bằng tài khoản staging riêng. Đo p95 API, 4xx/5xx, lỗi Cognito, Lambda Duration/Errors/Throttles, tuổi message, DLQ, Container Insights cho ECS, kết nối Aurora và hit rate cache. Đi từ request ID đến job, bước lỗi và trace tương ứng. |
| Inference | [SageMaker phát metric lên CloudWatch](https://docs.aws.amazon.com/sagemaker/latest/dg/monitoring-cloudwatch.html). Theo dõi Invocations, ModelLatency, OverheadLatency, Invocation4XXErrors, Invocation5XXErrors và GPU/memory khi có. Worker ghi thêm timeout, retry, token vào/ra khi container cung cấp, chi phí ước tính mỗi run thành công. |
| Chất lượng LLM | Phân tách theo role, phiên bản model và prompt. Đo JSON sai schema, số lượt hỏi lại, tỷ lệ qua kiểm tra IaC, tỷ lệ hiểu đúng trên holdout, tỷ lệ từ chối đúng và lỗi bỏ sót ràng buộc. [Model Monitor](https://docs.aws.amazon.com/sagemaker/latest/dg/model-monitor.html) dùng cho đặc trưng dạng bảng phù hợp. Chất lượng văn bản và Terraform cần bộ chấm riêng. |

Ngưỡng khởi điểm đề xuất cho staging là DLQ có ít nhất 1 message, tuổi job chờ vượt 60 giây trong 5 phút, hoặc 5xx vượt 2% hay JSON sai vượt 5% trong 5 phút khi có ít nhất 20 mẫu tương ứng. Khi ít lưu lượng, dùng cảnh báo theo số lỗi và probe tổng hợp. CloudWatch Alarm gửi SNS tới người trực, kèm dashboard và cách rollback. Lỗi phân quyền chéo phải chặn phát hành ngay. Không log prompt, câu trả lời, token đăng nhập, URL ký hoặc mã IaC. Chỉ để ID tương quan trong log/trace, không dùng ID người dùng, run hay chat làm dimension metric. Đặt thời hạn lưu và quyền đọc theo môi trường.

### Cache ứng dụng

- **CloudFront** cache lâu tệp JS/CSS có hash, dùng TTL ngắn hoặc revalidate cho HTML. Tắt cache toàn bộ `/api/*`, đặc biệt các endpoint auth, lịch sử và tải file. Khi phát hành chỉ đổi manifest và HTML sau khi tải xong tài nguyên tĩnh.
- **[ElastiCache Serverless for Valkey](https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-resource-elasticache-serverlesscache.html)** dùng kết nối riêng trong VPC, TLS và quyền tối thiểu. Bắt đầu với catalog công khai, schema provider và bảng giá theo region/version. TTL thử nghiệm 1 giờ cho giá, 24 giờ cho schema bất biến theo version. Làm mới khóa khi đổi phiên bản, thêm jitter để tránh nhiều worker cùng nạp lại. Đo hit rate, latency và chi phí trước khi bật cho production.
- Với dữ liệu đã phân tích từ artifact, chỉ cache sau khi xác thực owner, khóa phải bao gồm môi trường, owner, run, hash và phiên bản parser. Kiểm tra quyền lại trên mỗi lượt đọc. Xóa theo chính sách xóa dữ liệu. Không cache chung câu trả lời LLM, nội dung chat, token, URL ký hoặc quyền truy cập. Mất cache thì đọc Aurora/S3 với giới hạn tải. Lease, idempotency và quota bắt buộc dùng kho bền vững.

### Tự động mở rộng và kiểm soát chi phí

| Thành phần | Tín hiệu và giới hạn |
| --- | --- |
| HTTP API và Lambda | API Gateway throttle theo route, quota theo tài khoản ở backend. Lambda tăng theo yêu cầu, đặt reserved concurrency riêng cho API và worker, giới hạn concurrency của SQS event source theo kết nối DB và năng lực model. Chỉ thêm provisioned concurrency khi có số liệu cold start. |
| ECS Fargate | [Service Auto Scaling](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/service-auto-scaling.html) dựa trên [số message chờ mỗi task](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/service-autoscaling-queue.html). Với 1 job/task, backlog mục tiêu xấp xỉ thời gian chờ cho phép chia thời gian xử lý trung bình. Khi min=0, dùng alarm riêng khởi động 1 task nếu có message và chưa có task chạy. Giữ tối thiểu 1 worker nếu độ trễ khởi động vượt mục tiêu. Bảo vệ task đang xử lý khi scale-in và xử lý SIGTERM. API Fargate nếu dùng giữ tối thiểu 2 task trên 2 AZ, scale theo request/target, CPU và RAM. |
| SageMaker GPU | Đo tải tới khi p95 chạm mục tiêu, đặt [target tracking theo ConcurrentRequestsPerModel](https://docs.aws.amazon.com/sagemaker/latest/dg/endpoint-auto-scaling-add-code-define.html) thấp hơn điểm bão hòa cho variant hỗ trợ. Với real-time thông thường giữ ít nhất 1 instance khi mở dịch vụ, đặt max theo quota và ngân sách. Nếu không đủ năng lực, giới hạn job mới thay vì tăng worker vô hạn. |
| Aurora và Valkey | Đặt min/max ACU theo tải và số kết nối, giới hạn ECPU và dung lượng cache theo môi trường. Báo động khi gần trần. Đo độ trễ khôi phục sau thời gian không hoạt động trước khi giảm min. |

Theo dõi Cost Explorer theo tag môi trường, ứng dụng và vai trò. Bổ sung Fargate vCPU-giờ, GB-giờ, ALB nếu có, Valkey, MLflow, log, trace và email vào dự toán. AWS Budgets báo qua SNS. Áp trần tài nguyên và số lần gọi model trong runtime, thử tình huống chạm trần trước khi mở beta.

## Quyết định mở beta

Các ngưỡng dưới đây là mục tiêu đề xuất. Lưu báo cáo kèm SHA và môi trường cho từng mục.

- [ ] CI checkout sạch chạy lại các lệnh bên dưới, không bỏ qua PostgreSQL. Playwright kiểm tra theo đúng entry point production, cả VI/EN, màn nhỏ, đăng nhập và phục hồi phiên. Tách test demo khỏi luồng người dùng.
- [ ] 2 tài khoản chéo không đọc được conversation, run, project, source, diff, ZIP hoặc URL ký của nhau qua API. Người dùng thường không xem được operations. Thử token hết hạn, quyền admin và tắt đăng ký công khai.
- [ ] Dùng Cognito thật ở staging để test mời, MFA, đăng nhập, refresh, logout, khôi phục mật khẩu và quyền nhóm. Bác bỏ ID token thay cho access token, sai pool, sai client, thiếu scope và token hết hạn. Nếu chuyển dữ liệu cũ, đối chiếu owner trước và sau.
- [ ] Thử tăng tải từ hàng đợi rỗng tới khi worker scale-out rồi giảm về mức nền. Mô phỏng cache mất kết nối, model quá tải, task bị dừng giữa job và DLQ. Xác minh trace nối API → worker → model, cảnh báo SNS đến đúng nơi và rollback phiên bản model lỗi mà không lộ nội dung khách hàng.
- [ ] Bộ giữ lại ít nhất 40 hội thoại song ngữ, cân bằng ca đủ/thiếu thông tin, đổi ý và ngoài phạm vi. Đạt ít nhất 90% đúng hành vi, toàn bộ ca rủi ro phải hỏi lại hoặc từ chối đúng. Mọi artifact xuất đều khớp manifest và qua các kiểm tra bắt buộc. Không tự đổi private thành public.
- [ ] Chạy 10 người dùng đồng thời ở staging trong 30 phút. Đề xuất p95 nhận lệnh dưới 2 giây và p95 hoàn tất ca đơn giản dưới 90 giây khi model nóng. Đo cold start riêng. Không mất lệnh, không publish trùng. Mô phỏng worker chết và endpoint lỗi, kiểm tra DLQ và khôi phục DB + S3.
- [ ] Có người nhận cảnh báo, kênh hỗ trợ, chính sách giữ và xóa dữ liệu, mô tả dữ liệu gửi cho model, giới hạn chi phí và quy trình xử lý sự cố. Thử xóa dữ liệu của một tài khoản và kiểm tra tài khoản còn lại.
- [ ] Pipeline dùng thông tin xác thực ngắn hạn. Kiểm tra template bằng cfn-lint, validate-template và [CloudFormation change set](https://docs.aws.amazon.com/AWSCloudFormation/latest/UserGuide/using-cfn-updating-stacks-changesets.html). Chặn thay thế DB/bucket ngoài ý muốn. Chạy migration tương thích ngược, staging smoke và duyệt trước khi đưa cùng artifact lên production.

```bash
# Từ thư mục cha của ba repo, sau khi cài dependency và cấu hình DB test riêng
(cd app && IAC_LLM_PROVIDER=fixture backend/.venv/bin/python -m unittest discover -s backend/tests)
(cd multi-agent-system && IAC_LLM_PROVIDER=fixture .venv/bin/python -m unittest discover -s tests)
(cd app/frontend && npm ci && npm run test:aws-local && IAC_TEST_ENGINE_MODE=http npm run test:ui)
make -C infra config
(cd infra && uv run --no-project --with cfn-lint==1.64.0 make check-aws)
```

**Mở theo đợt.** Bắt đầu với 5–10 người được mời, theo dõi ít nhất 24 giờ trước khi mở rộng. CloudWatch báo khi có DLQ, lỗi 5xx kéo dài, tuổi message tăng, lỗi model, quá tải DB hoặc chi phí vượt ngưỡng. Bất kỳ rò rỉ dữ liệu chéo nào đều dừng phát hành ngay.

**Quay lui.** Chặn lệnh mới bằng `IAC_MAINTENANCE_MODE=1`, ngừng nhận message mới, chờ hoặc cô lập job đang xử lý. Quay Lambda alias, ECS task definition, frontend manifest, endpoint config và prompt về bộ phiên bản đã thử. Giữ nguyên Cognito User Pool và ánh xạ danh tính, không mở lại auth ẩn danh. Giữ nguyên DB, S3 và hàng đợi. Kiểm tra tương thích schema và các lệnh có kết quả chưa rõ trước khi bật lại worker. Chạy lại ca S3 và kiểm tra phân quyền bằng hai tài khoản rồi mới bỏ chế độ bảo trì.
