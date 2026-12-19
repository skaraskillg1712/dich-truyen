# Hướng Dẫn Chi Tiết Cả 3 Cách Dịch Truyện Tranh Trên iPhone

Bạn có thể thử lần lượt cả 3 cách dưới đây (từ dễ nhất 30 giây đến bản App riêng chạy Offline 100%) để xem cách nào hợp thói quen đọc của bạn nhất!

---

## CÁCH 1: Chạy trực tiếp trên Safari bằng App **Stay** (Cài 1 phút, VĨNH VIỄN không hết hạn 7 ngày)

Cách này gắn nút **`🇻🇳 Dịch`** nổi ngay trong trình duyệt **Safari** trên iPhone, tự cắt lát ảnh dài và vẽ chữ Tiếng Việt đè lên đúng ô bong bóng thoại mà không cần cài file `.ipa`.

### Bước 1: Cài tiện ích Stay trên iPhone
1. Mở **App Store** trên iPhone, tìm và tải ứng dụng miễn phí **`Stay - Userscript Manager`** (biểu tượng chữ S màu tím/trắng).
2. Mở **Cài đặt (Settings)** của iPhone → kéo xuống chọn **Ứng dụng → Safari → Phần mở rộng (Extensions)** → chọn **Stay**:
   - Gạt bật **Cho phép phần mở rộng (Allow Extension)**.
   - Ở phần quyền truy cập trang web bên dưới (*Tất cả các trang web / All Websites*), chọn **Cho phép (Allow)**.

### Bước 2: Thêm script dịch truyện vào Stay
Mình đã tạo sẵn cho bạn file script hoàn chỉnh tại:
`c:\TOOL\TOOL DOC TRUYEN\Safari-Stay-Userscript\dich-truyen.user.js`

Bạn chọn 1 trong 2 cách chép qua iPhone:
- **Cách A (Copy nhanh không cần GitHub):** Mở file `dich-truyen.user.js` trên PC bằng Notepad → bấm `Ctrl + A` rồi `Ctrl + C` để copy toàn bộ → gửi qua **Zalo (Cloud của tôi)** hoặc **Ghi chú iCloud** sang iPhone → Mở app **Stay** trên iPhone → bấm dấu **`+`** ở góc trên → chọn **Create / Paste from Clipboard** → dán đoạn code vào và bấm **Create (Lưu)** ở góc phải trên cùng.
- **Cách B (Dán link 1 chạm nếu đã đẩy lên GitHub):** Mở app **Stay** → bấm dấu **`+`** → chọn **Link** → dán link Raw của file `dich-truyen.user.js` trên repo GitHub của bạn vào → bấm **Continue → Create**.

### Bước 3: Sử dụng khi đọc truyện trên Safari
1. Mở **Safari** vào bất kỳ web truyện Raw nào → góc dưới bên phải sẽ xuất hiện nút **`🇻🇳 Dịch`**.
2. Bấm vào nút **`🇻🇳 Dịch`** để mở bảng điều khiển nhỏ:
   - Chọn đúng ngôn ngữ gốc của truyện (**Trung Giản / Trung Phồn / Hàn / Nhật dọc / Nhật ngang / Anh**).
   - Bấm **`▶ Dịch trang`** (hoặc bật **`⚡ Tự cuộn`** để lướt tới đâu tự dịch tới đó).
   - **Chạm nhẹ vào bất kỳ ô thoại Tiếng Việt nào** để làm mờ xem lại chữ gốc bên dưới.
   - **Mẹo nâng cấp tốc độ & xưng hô siêu mượt:** Bấm nút **`⚙ Cài đặt AI`** trên bảng điều khiển, dán 1 mã **Gemini API Key miễn phí** (lấy miễn phí trong 10 giây tại https://aistudio.google.com/apikey) → tốc độ dịch sẽ tăng vọt lên <1 giây/trang và văn phong xưng hô (*ta/ngươi, huynh/muội, đại ca...*) mượt như nhóm dịch! Nếu để trống thì script tự dùng bộ OCR `Tesseract.js` ngay trên máy + Google Dịch hoàn toàn miễn phí.

---

## CÁCH 2: Dùng **Phím tắt iOS (Shortcuts) + Gõ 2 lần mặt lưng** (30 giây, không cần PC, Offline 100%)

Cách này tận dụng chip nhận diện chữ và dịch Offline có sẵn của **iOS 18+** ngay trên iPhone, không cần cài bất cứ app hay script nào.

### Bước 1: Tải sẵn gói Tiếng Việt Offline của iPhone
1. Trên iPhone, vào **Cài đặt → Ứng dụng → Dịch thuật (Translate) → Ngôn ngữ đã tải về (Downloaded Languages)**.
2. Bấm nút tải xuống bên cạnh **Tiếng Việt** và các ngôn ngữ bạn hay đọc (**Tiếng Trung, Tiếng Hàn, Tiếng Nhật, Tiếng Anh**).
3. *(Tùy chọn)* Gạt bật **Chế độ trên thiết bị (On-Device Mode)** nếu muốn ép dịch Offline 100% kể cả khi tắt mạng.

### Bước 2: Tạo Phím tắt trong 30 giây
1. Mở ứng dụng **Phím tắt (Shortcuts)** có sẵn trên iPhone → bấm dấu **`+`** ở góc trên bên phải.
2. Bấm vào tên ở trên cùng, đổi tên thành **`Dịch Truyện Offline`**.
3. Ở thanh tìm kiếm tác vụ dưới đáy, lần lượt tìm và bấm thêm **4 khối sau theo đúng thứ tự**:
   - **Khối 1:** Tìm **`Chụp ảnh màn hình`** (*Take Screenshot*).
   - **Khối 2:** Tìm **`Trích xuất văn bản từ hình ảnh`** (*Extract Text from Image*) — tự động nối với *Ảnh màn hình*.
   - **Khối 3:** Tìm **`Dịch văn bản`** (*Translate Text*) — tự động lấy *Văn bản từ Hình ảnh*; bấm vào ô ngôn ngữ đích đổi thành **`Tiếng Việt`**.
   - **Khối 4:** Tìm **`Hiển thị kết quả`** (*Show Result*) — tự động hiển thị *Văn bản đã dịch*.
4. Bấm **Xong (Done)** ở góc trên bên phải để lưu.

### Bước 3: Gán vào thao tác Gõ 2 lần mặt lưng iPhone
1. Vào **Cài đặt → Trợ năng (Accessibility) → Cảm ứng (Touch)**.
2. Kéo xuống dòng cuối cùng chọn **Chạm vào mặt sau (Back Tap)** → chọn **Chạm hai lần (Double Tap)**.
3. Cuộn xuống mục **PHÍM TẮT (SHORTCUTS)** và tích chọn **`Dịch Truyện Offline`**.
   *(Nếu bạn dùng iPhone 15 Pro / iPhone 16 trở lên, bạn cũng có thể gán thẳng vào **Nút Tác vụ / Action Button** bên cạnh máy!).*
4. **Lưu ý lần chạy đầu tiên:** Khi đang mở trang truyện, gõ nhẹ 2 lần vào mặt lưng iPhone → máy sẽ hỏi quyền chụp màn hình và dịch, bạn bấm **`Luôn cho phép (Always Allow)`**. Từ lần thứ 2 trở đi, gõ lưng 1 phát là chưa tới 1 giây sau bảng dịch Tiếng Việt hiện ngay trên đầu màn hình!

---

## CÁCH 3: Cài App riêng **`Dịch Truyện.ipa`** qua **SideStore** (Mạnh nhất, Offline 100%, chỉ cắm PC 1 lần duy nhất)

Đây là cách để cài chính ứng dụng iOS Native (`ComicTransBrowser`) trong thư mục này lên iPhone mà **không bao giờ phải cắm lại PC sau 7 ngày** — SideStore tự động gia hạn ngầm ngay trên iPhone qua Wi-Fi!

### Phần A: Lấy file `ComicTransBrowser-Unsigned.ipa` từ GitHub (2 phút)
1. Vào https://github.com/new tạo 1 repository mới, chọn **Public**, bấm **Create repository**.
2. Trong thư mục `c:\TOOL\TOOL DOC TRUYEN`, nháy đúp chạy **`DAY_LEN_GITHUB.bat`**, dán link repo GitHub vào rồi nhấn Enter.
3. Trên web GitHub repo vừa tạo, mở tab **Actions** → đợi ~2–3 phút cho tiến trình **`Build iOS IPA`** hiện tích xanh ✅ → bấm vào tiến trình → kéo xuống cuối mục **Artifacts** tải **`ComicTransBrowser-IPA`** về giải nén lấy file **`ComicTransBrowser-Unsigned.ipa`** rồi gửi file `.ipa` này sang iPhone (qua Zalo / iCloud Drive / Telegram).

### Phần B: Cài SideStore từ PC Windows sang iPhone (Chỉ làm đúng 1 lần đầu)
1. **Trên PC Windows**, tải và cài đặt:
   - **iTunes** & **iCloud** bản cài `.exe` trực tiếp từ Apple (không dùng bản Microsoft Store).
   - **AltServer cho Windows** và file **`SideStore.ipa`** + công cụ **`jitterbugpair-win64.zip`** từ trang hướng dẫn chính thức https://sidestore.io/
2. **Tạo file ghép đôi (`.mobiledevicepairing`) để iPhone tự gia hạn không cần PC:**
   - Cắm cáp iPhone vào PC, mở khóa màn hình iPhone và bấm **Tin cậy (Trust)**.
   - Giải nén `jitterbugpair-win64.zip`, chạy `jitterbugpair.exe` → sẽ sinh ra 1 file đuôi `.mobiledevicepairing`. Gửi file này sang lưu trong ứng dụng **Tệp (Files)** trên iPhone.
3. **Đẩy SideStore vào iPhone:**
   - Chạy **AltServer** trên PC (biểu tượng hình thoi ở góc khay đồng hồ góc dưới phải màn hình).
   - Giữ phím **`Shift`** trên bàn phím đồng thời bấm chuột trái vào biểu tượng AltServer → chọn **Sideload .ipa** → chọn tên iPhone của bạn → chọn file **`SideStore.ipa`** → đăng nhập Apple ID của bạn.
4. **Mở khóa trên iPhone:**
   - Vào **Cài đặt → Cài đặt chung → Quản lý VPN & Thiết bị** → bấm **Tin cậy** email Apple ID của bạn.
   - Vào **Cài đặt → Quyền riêng tư & Bảo mật → kéo xuống cuối bật Chế độ nhà phát triển (Developer Mode)** → khởi động lại iPhone và xác nhận Bật.

### Phần C: Kích hoạt SideStore & Cài App `Dịch Truyện` ngay trên iPhone
1. Lên **App Store** trên iPhone tải app **`StosVPN`** (hoặc **`WireGuard`** kèm file cấu hình `SideStore.conf` theo hướng dẫn trên `sidestore.io`) — đây là cầu nối nội bộ (loopback) giúp iPhone tự ký chứng chỉ ngay trên máy mà không cần PC.
2. Bật kết nối trong **StosVPN / WireGuard** (khi đang kết nối Wi-Fi), sau đó mở app **SideStore**:
   - Chọn file `.mobiledevicepairing` đã lưu trong máy ở Phần B.
   - Vào tab **Settings** của SideStore đăng nhập đúng Apple ID lúc nãy.
   - Sang tab **My Apps** → bấm dấu **`+`** ở góc trên → chọn file **`ComicTransBrowser-Unsigned.ipa`**!
3. Đợi ~15 giây là app **Dịch Truyện** xuất hiện trên màn hình chính iPhone:
   - Mở app **Dịch Truyện** → vào tab **Cài Đặt** → bấm **Tải gói** ngôn ngữ Offline (`Trung / Hàn / Nhật / Anh → Tiếng Việt`).
   - Từ nay bạn có một trình duyệt đọc truyện riêng chặn sạch quảng cáo, dịch Offline bằng chip Apple Neural Engine cực nhanh, lưu cả chương về đọc Offline trên máy bay, và cứ vài ngày mở SideStore bấm **Refresh All** trên Wi-Fi 5 giây là dùng vĩnh viễn không cần PC nữa!
