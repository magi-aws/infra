# Vận hành trial

Kiểm tra đầu tiên trên AWS là CloudFront có chấp nhận subnet EC2 có tuyến
ra Internet hay không. Tài liệu giả định subnet riêng. Giữ internet gateway
và quy tắc prefix list. Nếu AWS từ chối, dừng để xét lại mạng và chi phí
kết nối ra ngoài. Không mở cổng cho toàn Internet.

## Phát hành

1. Qua Session Manager, chạy `sudo -i`, `cloud-init status --wait`,
   `systemctl status trial`, `findmnt /srv/trial` và `nginx -t`.
   Máy chờ ổ và /trial/hosts (hai tên miền cùng client ID). Lần đầu đọc
   hết ổ trống trước khi định dạng. Nếu cloud-init lỗi, xem
   /var/log/cloud-init-output.log, sửa nguyên nhân và chạy lại
   `bash /var/lib/cloud/instance/scripts/part-001`. Nếu đổi tên hoặc client,
   dừng Nginx rồi chạy `systemctl restart trial` để đọc lại.
2. Chỉ **magi-aws/infra** phát hành trial. Tắt luồng publish cũ nếu chưa dùng staging.
   Bảo vệ main cả ba repo, bắt buộc CI và duyệt thay đổi workflow, Dockerfile,
   script và mã nguồn. Sau khi app chứa D1 và engine đã qua CI riêng, đặt hai
   biến repo infra TRIAL_APP_SHA và TRIAL_ENGINE_SHA bằng SHA đầy đủ 40 ký tự
   đã duyệt. Ghi hai SHA vào PR phát hành, giữ nguyên tới khi phát hành xong.
   Ba repo đang công khai nên không cần khóa đọc. Nếu đổi sang riêng tư, phải thêm
   khóa đọc và xem gói GitHub có cho người duyệt trên repo riêng tư không.
   PR từ fork không chạy kiểm tra image, cần đưa thay đổi đã duyệt vào nhánh nội bộ. Không cấp quyền ghi repo cho người chưa tin cậy.
3. Tạo GitHub Environment trial chỉ cho main, bắt buộc người duyệt (Required reviewers).
   Làm một mình thì chọn chính mình. Có từ hai người thì bật cấm tự duyệt. Đặt TRIAL_ROLE, TRIAL_REPO, TRIAL_INSTANCE
   trong environment theo role, repo, instance của output trial. Không lưu khóa AWS.
   Cập nhật TRIAL_INSTANCE mỗi lần thay máy. Duyệt đúng SHA của cả hai repo.
4. Merge PR vào main của infra. Workflow xây một image ARM64 dùng cho app,
   engine và bảo trì, quét lỗi nghiêm trọng có bản vá rồi chuyển chính image
   đó sang job chờ duyệt. Duyệt khi EC2 đang chạy, tránh giờ sao lưu.
   OIDC cho phép push ECR và gọi đúng tài liệu SSM trial-release trên máy này.
   SSM nhận digest, chờ Compose báo engine và cả hai cổng app khỏe. Kiểm tra
   log Actions, trạng thái SSM và /srv/trial/current. Nếu sửa cấu hình Terraform
   hay file khởi động, quản trị viên phải xem plan và apply riêng trước khi phát hành.
   CI không tự thay hạ tầng.

## Dữ liệu, sự cố và khôi phục

Ổ Git gp3 mã hóa gắn riêng, không xóa theo máy. Khi thay máy giữ nguyên volume,
không đổi AZ. Máy mới đọc current, tải lại digest từ ECR và gắn đúng thư mục.
Giữ image đang dùng và image tương ứng mọi bản sao còn hạn. Theo dõi dung lượng
cả hai ổ, RDS và dọn image cũ có kiểm soát.

Khi phát hành, đóng Nginx, dừng hai dịch vụ. Dùng history_backup.py của bản
hiện tại để sao lưu và phục hồi sang DB và thư mục còn lại (trial_a, trial_b).
Chỉ sau đó chạy postgres_setup.py bằng image mới để migrate và cấp quyền từng
schema. Hai tài khoản chạy không có mật khẩu chủ DB. Nếu bước này hoặc health
check lỗi, script khởi động lại digest và cặp dữ liệu cũ. Lần đầu lỗi thì vẫn đóng.
Nếu ổ thiếu current nhưng RDS đã có trial_a hoặc trial_b, dừng để đối chiếu
và phục hồi đúng ổ. Chỉ dọn DB khởi tạo dở khi xác nhận chưa từng có dữ liệu.
Không đảo schema tại chỗ. Sau khi đã nhận ghi mới, không tự đổi về cặp cũ vì sẽ mất
dữ liệu. Nếu mất điện giữa chừng, kiểm tra current và hai slot trước khi mở lại.
Cần đủ chỗ cho hai DB, bản sao Git và các gói sao lưu. Không chạy migration
thay đổi role dùng chung hoặc đối tượng toàn cụm.

17h Singapore mỗi ngày, trial-backup.timer dừng dịch vụ để tạo gói chung DB và
Git trong /srv/trial/bundles, dọn gói quá 7 ngày sau khi thành công. Kiểm tra
journalctl -u trial-backup và manifest mỗi ngày. DLM chụp ổ lúc 18h, giữ 7 ảnh.
RDS tự sao lưu 7 ngày. Không ghép bản RDS bất kỳ với Git khác thời điểm.

Khi cứu dữ liệu, cô lập máy, dừng timer và dịch vụ, tạo ổ mới từ snapshot,
chọn gói có manifest hoàn chỉnh. Dùng image đúng thời điểm, kết nối TLS chủ DB
với PGDATABASE trống mới và IAC_VERSION_DIRECTORY chưa tồn tại. Chạy
`python /opt/app/scripts/history_backup.py restore /bundles/<tên-gói>`
theo app/docs/generated-code-versions.md. Kiểm tra hash bảng, Git và hai commit.
Chạy lại postgres_setup.py như trong operate để cấp quyền, đảm bảo versions thuộc
UID 10001, đặt current theo định dạng `repo@sha256:… trial_a` đúng slot vừa phục hồi
rồi chạy /opt/trial/operate resume và bật timer. Giữ bản cũ tới khi nghiệm thu.

## Điều kiện mở thử

- Mời hai email A và B trong pool, chỉ thêm B vào admins. Đổi mật khẩu tạm,
  đăng ký MFA, đăng nhập và đăng xuất từng người trên cả hai địa chỉ. Không cho tự
  đăng ký. Không token phải bị từ chối ở API riêng. A không vào được chức năng quản trị.
- A tạo hai phiên bản và lưu ID. B không đọc, sửa, xóa hay tải được dữ liệu của A,
  kể cả khi biết ID. B xem được quản trị. Kiểm tra ngược lại với dữ liệu của B.
- Thử truy cập thẳng origin và qua distribution thiếu khóa, cả hai phải bị chặn.
  Kiểm tra TLS RDS và quyền chéo schema. Thay máy, kiểm tra hai phiên bản và diff,
  thử phục hồi gói trên môi trường tách biệt rồi lặp lại với hai người.
- Thử image hỏng sau migration, lịch tắt mở, cảnh báo và backup. Không đạt thì
  dừng mời. Không có HA, WAF riêng, lọc HTTPS đi ra hay bản sao bất biến khác tài khoản.
  Root trên máy hoặc image bảo trì độc hại có thể đọc dữ liệu và bí mật. Người duyệt
  phát hành phải coi image như mã có đặc quyền. Budget không chống lạm dụng.

## Nếu mở model sau này

Chưa tạo tài nguyên model. VPC thứ hai nối peering chỉ định tuyến subnet cần thiết,
giới hạn cổng và SG, không cho đường về DB. Phải tự quản lý xác thực, vá máy,
TLS và chi phí máy model. Cùng AZ và không truyền liên AZ, peering không thêm
phí cố định. SageMaker qua API HTTPS công khai chỉ cấp InvokeEndpoint cho ARN
cụ thể, không nối hai mạng. IAM giới hạn ai được gọi, không ngăn gửi dữ liệu nhạy
cảm bởi ứng dụng đã được cấp quyền. Cả hai có chênh lệch mạng cố định 0 USD/tháng
trong giả định này. Nếu cần PrivateLink thêm 9,49 USD/tháng mỗi endpoint mỗi AZ
và phí dữ liệu. Chênh lệch tổng phải cộng giá inference trừ giá máy model và
lưu lượng tương ứng. Chưa chọn model nên chưa thể chốt phần này.


## Thay EC2 có bảo trì

AMI mới không tự thay máy. Khi cần vá bằng AMI mới hoặc plan thay EC2,
không áp dụng trực tiếp khi hai distribution đang gắn VPC origin. IP riêng
10.74.0.10 chỉ dùng được cho một máy. Giữ nguyên subnet, volume và RDS.

1. Dừng phát hành và lịch tắt máy. Qua Session Manager chạy
   `sudo systemctl stop trial-backup.timer`, `sudo /opt/trial/operate backup`,
   `sudo systemctl stop nginx`. Kiểm tra manifest, lưu bản sao và digest.
2. Sao lưu edge.tf. Trong distribution đặt enabled = false, thay toàn bộ
   khối origin (kể cả hai header bí mật) bằng khối tạm sau.

   ```hcl
   origin {
     domain_name = "maintenance.invalid"
     origin_id   = "trial"
     custom_origin_config {
       http_port              = 80
       https_port             = 443
       origin_protocol_policy = "https-only"
       origin_ssl_protocols   = ["TLSv1.2"]
     }
   }
   ```

3. Chạy `terraform apply -target=aws_cloudfront_distribution.trial`.
   Chỉ duyệt nếu cập nhật tại chỗ đúng hai distribution. Chờ cả hai Deployed
   và xác nhận VPC origin không còn liên kết.
4. Chạy `terraform destroy -target=aws_cloudfront_vpc_origin.trial`.
   Chỉ duyệt khi xóa đúng một origin. Khôi phục edge.tf từ bản sao.
5. Chạy `terraform plan -replace=aws_instance.trial -out=replace.tfplan`.
   Kiểm tra máy cũ bị hủy trước khi tạo máy mới, ổ chỉ tháo và gắn lại,
   không thay DB, volume, pool hay distribution. Chạy
   `terraform apply replace.tfplan`. Đợi CloudFront Deployed. Cập nhật
   TRIAL_INSTANCE, kiểm tra trial.service, current, hai trang và lịch sử
   trước khi bật lại lịch và phát hành. Thủ tục này cần thử trên AWS.

## Giới hạn thời gian

Các yêu cầu ghi hội thoại có thể chờ khóa PostgreSQL của lệnh trước
(pg_advisory_xact_lock trong assistant/postgres.py) quá 30 giây. CloudFront
và Nginx chờ đọc 60 giây. Không có hạn tổng cho khóa. Nếu gặp 504, kiểm tra
trạng thái lệnh trước khi thử lại để tránh ghi hai lần.
