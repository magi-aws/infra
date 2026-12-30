# Tạo và xóa tài nguyên AWS

Mỗi file ở đây là một stack. Tên file chính là tên stack, ví dụ `magi-identity.yml`.

| Muốn | Làm |
| --- | --- |
| Thêm tài nguyên | Thêm file `magi-<tên>.yml`, thêm tên đó vào `options` trong [stacks.yml](../.github/workflows/stacks.yml), merge vào `main` |
| Xem trước | GitHub → Actions → **Stacks** → Run workflow → `preview` |
| Tạo hoặc cập nhật | như trên, chọn `apply` |
| Xóa | như trên, chọn `delete` và gõ lại tên stack |

Không tạo hay sửa tay trên AWS Console, vì lần chạy sau có thể ghi đè.
Xóa file khỏi thư mục này **không** xóa tài nguyên. `magi-identity` giữ tài khoản người dùng nên đang khóa xóa.

## Cài một lần

1. Tạo stack `github-stacks` từ [github-stacks.yml](../aws/github-stacks.yml). Stack này cho GitHub mượn quyền tạm thời, không cần access key.
2. Trong repo infra trên GitHub, tạo environment `aws`: chỉ cho nhánh `main`, thêm người duyệt.
3. Thêm variables: `AWS_REGION`, `AWS_ACCOUNT_ID`, `STACKS_ROLE_ARN` (output `RunnerRoleArn`), `STACKS_BUILDER_ARN` (output `BuilderRoleArn`).

Role chỉ tạo được Amazon Cognito và bucket Amazon S3 tên `magi-*-<số tài khoản>`. Cần dịch vụ khác thì thêm quyền trong `BuilderRole` trước.
