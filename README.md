# Dịch Truyện Browser (iOS) — Trình duyệt Đọc & Dịch Truyện Tranh Offline trên iPhone

Ứng dụng iOS viết bằng **Swift thuần (`SwiftUI` + `WKWebView` + `Apple Vision` + `Apple Translation`)**, thiết kế riêng để đọc truyện tranh Raw (Manhua Trung, Manhwa Hàn, Manga Nhật, Comic Anh) trên Web và dịch đè Tiếng Việt trực tiếp vào bong bóng thoại.

---

## Tính năng nổi bật

1. **Trình duyệt Đọc Truyện tự dịch khi cuộn (`WKWebView`):**
   - Tự động bắt ảnh truyện ở độ phân giải gốc và **dịch đón đầu trước ~2.500px** bên dưới khi bạn đang đọc.
   - **Tự cắt lát ảnh dải dài** (Webtoon/Manhwa/Manhua cao 8.000px – 15.000px) thành từng lát chồng mép để chữ OCR sắc nét, không bị thu nhỏ mù chữ.
   - **Gom bong bóng thoại thông minh:** Hỗ trợ cả chữ ngang (Trung/Hàn/Anh) và chữ dọc đọc từ phải qua trái (Manga Nhật), tự lấy màu nền sáng/tối (hỗ trợ cả hộp thoại hệ thống nền đen trong Manhwa Hàn).
   - **Chạm nhẹ vào ô thoại** để làm mờ tạm thời và xem lại chữ gốc bên dưới.
   - **Chặn quảng cáo & Popup nhảy tab** hay gặp trên các trang truyện Raw.
2. **Dịch Offline 100% (Miễn phí trọn đời):**
   - Quét chữ OCR Offline bằng **Apple Vision** (chạy trên chip Neural Engine).
   - Dịch Offline bằng **Apple Translation (iOS 18+)** sau khi tải gói ngôn ngữ Tiếng Việt về máy 1 lần.
   - Tích hợp sẵn chế độ **Google Dịch dự phòng** cho máy chạy iOS 16 / iOS 17 hoặc khi chưa kịp tải gói Offline.
3. **Lưu Chương Đọc Offline 100% & Dịch Ảnh Trong Máy:**
   - Bấm nút **Tải chương** ở góc dưới trình duyệt để lưu toàn bộ ảnh chương truyện vào tab **Kho Offline** — bật Chế độ Máy bay vẫn đọc và dịch được bình thường.
   - Tab **Dịch Ảnh Máy** cho phép chọn 1–50 ảnh truyện từ Thư viện Ảnh iPhone để ghép dải dọc và dịch ngay.

---

## Hướng dẫn Build `.ipa` từ PC Windows & Cài vào iPhone (Miễn phí 100%)

### Bước 1: Đẩy code lên GitHub để lấy file `.ipa`
1. Đăng nhập GitHub và vào https://github.com/new tạo 1 repository mới:
   - Đặt tên bất kỳ (ví dụ `dich-truyen-ios`).
   - **Quan trọng:** Chọn chế độ **Public** (GitHub miễn phí **không giới hạn** phút máy chủ macOS cho repo Public!).
   - Bấm **Create repository**.
2. Trong thư mục `c:\TOOL\TOOL DOC TRUYEN`, nháy đúp chạy file **`DAY_LEN_GITHUB.bat`** (hoặc chạy lệnh Git trong Terminal) và dán link repo vừa tạo vào.
3. Mở trang GitHub repo của bạn trên trình duyệt → bấm vào tab **Actions** ở thanh menu trên cùng:
   - Bạn sẽ thấy tiến trình **`Build iOS IPA (Unsigned for Sideloadly / SideStore)`** đang chạy.
   - Đợi khoảng **2 – 3 phút** tới khi hiện dấu tích xanh ✅ → bấm vào tiến trình đó → kéo xuống cuối mục **Artifacts** → bấm tải **`ComicTransBrowser-IPA`** về PC và giải nén ra file **`ComicTransBrowser-Unsigned.ipa`**.

---

### Bước 2: Cài file `.ipa` từ PC Windows vào iPhone bằng Sideloadly
1. Trên PC Windows, tải và cài đặt:
   - **iTunes** & **iCloud** bản cài trực tiếp từ Apple (bản `.exe`, không dùng bản Microsoft Store — trang chủ Sideloadly có sẵn link tải chính chủ).
   - **Sideloadly**: https://sideloadly.io/
2. Cắm cáp nối iPhone với PC (bấm **Tin cậy / Trust** trên màn hình iPhone nếu được hỏi).
3. Mở **Sideloadly**:
   - Kéo thả file **`ComicTransBrowser-Unsigned.ipa`** vào ô **IPA** bên trái.
   - Nhập **Apple ID** cá nhân của bạn vào ô **Apple Account** (tài khoản miễn phí bình thường, không cần gói trả phí).
   - Bấm **Start** và đợi khoảng 30 giây là app **Dịch Truyện** xuất hiện ngay trên màn hình iPhone!
4. Lần đầu cài trên iPhone, thực hiện 2 thao tác mở khóa của Apple:
   - Vào **Cài đặt (Settings) → Cài đặt chung (General) → Quản lý VPN & Thiết bị (VPN & Device Management)** → chọn email Apple ID của bạn → bấm **Tin cậy (Trust)**.
   - Vào **Cài đặt → Quyền riêng tư & Bảo mật (Privacy & Security) → kéo xuống cuối bật Chế độ nhà phát triển (Developer Mode)** rồi khởi động lại máy.

*(Mẹo: Với Apple ID miễn phí, chứng chỉ có hạn 7 ngày; hết 7 ngày chỉ cần cắm lại Sideloadly bấm Start đè lên là gia hạn tiếp và giữ nguyên dữ liệu, hoặc cài **SideStore** để tự gia hạn qua Wi-Fi ngay trên iPhone không cần bật PC).*

---

### Bước 3: Tải Gói Ngôn Ngữ Offline lần đầu trên iPhone (iOS 18+)
1. Mở app **Dịch Truyện** trên iPhone (khi đang có Wi-Fi) → chuyển sang tab **Cài Đặt**.
2. Ở mục **Gói Ngôn Ngữ Offline (Apple iOS 18+)**, bấm **Tải gói** cho ngôn ngữ truyện bạn hay đọc (`Trung → Tiếng Việt`, `Hàn → Tiếng Việt`, `Nhật → Tiếng Việt`, `Anh → Tiếng Việt`).
3. Hệ thống iOS sẽ tải gói ngôn ngữ về máy (~30–50MB/gói). Tải xong hiện dấu tích xanh là từ nay bạn có thể dịch hoàn toàn **Offline không tốn 1KB mạng**!
