# Chạy thử MAGI tại Singapore

Dùng hai địa chỉ cloudfront.net có sẵn. Không cần mua tên miền, tạo chứng chỉ
hay chuẩn bị ảnh máy. Trình duyệt dùng HTTPS. **Từ CloudFront đến máy là HTTP
không mã hóa trên đường riêng bên trong AWS.** Máy chỉ dùng IPv4 công cộng
để kết nối ra ngoài. Chỉ cho phép nguồn CloudFront vào cổng 80 và kiểm tra
thêm khóa bí mật. Không mở SSH.

**Việc đầu tiên cần xác minh trên AWS** là VPC origin có chấp nhận subnet
có tuyến Internet không. Nếu bị từ chối, dừng và xem [vận hành](OPERATIONS.md).

## Tạo lần đầu

1. Dùng tài khoản AWS riêng cho thử nghiệm. Cài Terraform 1.13.5, AWS CLI v2,
   Bash và OpenSSL. Đăng nhập bằng quyền quản trị tạm thời. Trong IAM → Identity
   providers thêm OpenID Connect với URL `https://token.actions.githubusercontent.com`
   và audience `sts.amazonaws.com` nếu chưa có. Sao chép ARN vừa tạo.
   Làm trên ổ mã hóa có sao lưu. State và plan chứa bí mật, không gửi lên Git.
2. Từ repo infra chạy các lệnh sau. Kiểm tra đúng số tài khoản trước khi tạo
   năm bí mật. Script giữ nguyên giá trị đã có.

   ```bash
   cd trial
   export AWS_DEFAULT_REGION=ap-southeast-1
   aws sts get-caller-identity
   ./secrets.sh
   ```

3. Tạo file terraform.tfvars. Thay email nhận cảnh báo, tiền tố miền Cognito
   duy nhất (chữ thường và số, bắt đầu bằng chữ) và ARN của bạn.

   ```hcl
   email    = "ops@example.org"
   prefix   = "magitrial123abc"
   oidc_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
   ```

4. Chạy từng lệnh. Đọc kế hoạch và chi phí trước khi chạy apply, bước bắt đầu tính phí.

   ```bash
   terraform init
   terraform validate
   terraform plan -out=first.tfplan
   terraform apply first.tfplan
   terraform output trial
   ```

5. Mở Systems Manager → Session Manager, chọn instance trong kết quả.
   Chạy `sudo systemctl status trial`. Chờ active. Hai trang chỉ hoạt động
   sau khi [cấu hình GitHub và phát hành](OPERATIONS.md#phát-hành).
6. Mở hai tên trong hosts bằng HTTPS. Trong Cognito chọn pool từ kết quả,
   mời hai tài khoản thử và chỉ thêm một vào nhóm admins. Kiểm tra MFA,
   quyền quản trị và lịch sử riêng theo [danh sách kiểm tra](OPERATIONS.md#điều-kiện-mở-thử).

Chỉ dùng dữ liệu mẫu. Một máy ở một vùng sẵn sàng có thể ngừng hoạt động.
Có gián đoạn khi sao lưu hoặc cập nhật. Không có WAF, bản sao bất biến
hay bảo vệ trước quản trị viên độc hại. Dùng model giả lập, tắt triển khai IaC.

## Chi phí dự tính

USD/tháng, 730 giờ. Cột 12 giờ chỉ tắt EC2 từ 20h đến 8h giờ Singapore khi đặt `night = true`.
IPv4 tự cấp chỉ tính khi chạy. RDS chạy cả ngày.

| Khoản | 24/7 | 12 giờ/ngày |
|---|---:|---:|
| t4g.small × 0,0212/giờ | 15,48 | 7,74 |
| IPv4 × 0,005/giờ | 3,65 | 1,83 |
| EBS gp3 16 + 20 GiB × 0,096 | 3,46 | 3,46 |
| RDS PostgreSQL 17 db.t4g.micro Single-AZ × 0,025/giờ | 18,25 | 18,25 |
| RDS gp3 20 GiB × 0,138 | 2,76 | 2,76 |
| Tổng cố định xấp xỉ | **43,60** | **34,04** |

Giá EC2, IPv4 do nhóm cung cấp. Giá ổ và RDS lấy từ
multi-agent-system/experiments/candidate-judge/prices.json, cần kiểm tra lại trước khi mua.
Cộng thêm snapshot theo phần dữ liệu thay đổi, bản sao vượt hạn mức, ECR,
log, CloudFront, lưu lượng, Cognito, tham số nâng cao, CPU credit
vượt hạn mức và thuế. Ví dụ 10 GB và 100.000 HTTPS theo cùng bảng giá khoảng
1,32 USD trước ưu đãi. Budget toàn tài khoản gửi email khi vượt 44 USD (80% của 55),
không tự cắt dịch vụ.

## Ngừng trả phí

Tắt workflow, timer, dừng ghi, tạo và kiểm tra gói cuối, lưu ngoài stack đã mã hóa.
Sau khi chủ dữ liệu đồng ý, chạy `terraform apply -var=protect=false`, chờ RDS
thực sự tắt bảo vệ. Xóa image trong ECR trial khi đã sao lưu bản cần thiết.
Xem `terraform plan -destroy -var=protect=false` rồi `terraform destroy -var=protect=false`.
Thao tác này xóa cả ổ dữ liệu độc lập. RDS tạo snapshot cuối trial-final-<prefix>.
Kiểm tra và xóa riêng snapshot RDS, EBS, bản sao lưu khi được phép,
dọn /trial/* trong Parameter Store, artifact và state theo chính sách.
Xác nhận đã nhả IPv4, không còn DB, volume hoặc tài nguyên tính phí. Giữ snapshot vẫn mất phí.
