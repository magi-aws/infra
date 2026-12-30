# Tự cập nhật khi có release

1. Đưa code lên `main` của repo `app` hoặc `multi-agent-system`.
2. Trên GitHub, vào **Releases → Draft a new release**, đặt tag dạng `v1.2.0`, bấm **Publish**.
3. Workflow **Release** chạy test. Qua hết thì nhánh `live` được chuyển tới bản đó.
4. Server xem nhánh `live` hai phút một lần, build riêng, khởi động lại app rồi kiểm tra. App không lên thì tự quay về bản cũ.

Server tự hỏi GitHub nên không cần để SSH key hay AWS access key trên GitHub.

- **Quay về bản cũ:** tạo release mới từ commit cũ.
- **Xem nhật ký:** `journalctl -u magi-release`
- **Dừng tự cập nhật:** `sudo systemctl disable --now magi-release.timer`
- **Khi release có đổi thư viện** (`package-lock.json`, `pyproject.toml`): server giữ bản cũ và ghi vào log. Cài thư viện bằng tay trước.
- **Khi release đổi cấu trúc database:** chạy migration trước khi publish.
- Ai đẩy được lên nhánh `live` là chạy được code trên server. Vào Settings → Rules, chỉ cho GitHub Actions đẩy nhánh này.

Cài lần đầu:

```bash
sudo cp magi-release.service magi-release.timer /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now magi-release.timer
```
