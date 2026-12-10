# MagicApple — Thiết kế bản 1

Ngày: 2026-12-01 · Trạng thái: chờ duyệt

## 1. Mục đích và lý do

Thay thế BetterTouchTool (BTT) cho đúng những gì người dùng đang dùng trên MacBook Pro 13" M2 có Touch Bar (Mac14,7, macOS 27, 16 GB RAM). BTT đang chiếm ~157 MB RAM + ~30 MB ở 3 tiến trình phụ, CPU ~6.5% lúc đo. Người dùng muốn một app **tối thiểu tài nguyên nhưng nhạy và trải nghiệm tốt**.

Trước mắt là tự dùng; về lâu dài có thể phát hành. Bản sau sẽ có giao diện cài đặt để tự thêm/sửa cử chỉ, action, widget — nên bản 1 phải tổ chức "trigger → action" thành dữ liệu, không hard-code vào logic nhận cử chỉ.

Hai điểm khác biệt người dùng đã đồng ý theo đuổi:
1. **Cử chỉ là "núm vặn"** (continuous control), không chỉ là phím tắt: ngón tay điều khiển trực tiếp một giá trị theo thời gian thực.
2. **Tự hiệu chỉnh theo tay người dùng**: app tự điều chỉnh ngưỡng nhận diện dựa trên tín hiệu nhận nhầm / suýt nhận.

## 2. Mục tiêu (bản 1)

### 2.1 Cử chỉ trackpad (trackpad tích hợp **và** Magic Trackpad rời)

Mọi cử chỉ dưới đây hoạt động trên cả trackpad tích hợp lẫn Magic Trackpad rời (Bluetooth/USB). Xem 2.7 cho các yêu cầu đa thiết bị.


| # | Trigger | Action |
|---|---------|--------|
| 1 | 3 Finger Tap | Middle Click tại vị trí con trỏ hiện tại |
| 2 | 4 Finger Click (bấm vật lý khi 4 ngón đang chạm) | ⌘W (click gốc bị nuốt, không truyền đi). *(Quyết định của Devin)* Mỗi lần bấm chỉ bắn một lần; nhấn sâu force click không bắn thêm; không cố chặn rung haptic của phần cứng. |
| 3 | TipTap Left (1 ngón giữ yên, ngón thứ 2 tap bên **trái** nó) | ⌥⌘← |
| 4 | TipTap Right (1 ngón giữ yên, ngón thứ 2 tap bên **phải** nó) | ⌥⌘→ |
| 5 | 1 ngón vuốt dọc ở mép trái | **Âm lượng kiểu thanh trượt** (continuous, xem 2.2) |
| 6 | 3 Finger Swipe Down | Mở Finder (activate Finder; nếu chưa có cửa sổ thì mở cửa sổ mới — hành vi "reopen" chuẩn) |
| 7 | 3 ngón kéo ngang | **Lướt tab** (continuous, xem 2.3) |

### 2.2 Âm lượng kiểu thanh trượt
- Kích hoạt khi 1 ngón **bắt đầu chạm** trong vùng mép trái (mặc định ~1 cm vật lý tính từ mép trái của trackpad đang dùng) và di chuyển chủ yếu theo chiều dọc.
- **Tương đối**: âm lượng thay đổi theo quãng ngón tay di chuyển, tính từ mức hiện tại (không nhảy theo vị trí tuyệt đối). Mặc định: đi hết chiều cao trackpad ≈ 100% dải âm lượng (hằng số chỉnh được).
- Đặt âm lượng trực tiếp qua CoreAudio trên thiết bị output mặc định (virtual main volume), mượt, không theo nấc.
- Nếu đang mute và người dùng kéo lên → bỏ mute. Kéo về 0 → giữ ở 0 (không tự bật mute).
- Hiển thị **HUD riêng** (panel không viền, giống HUD hệ thống, giữa-dưới màn hình chứa con trỏ), cập nhật theo thời gian thực, mờ dần ~1s sau khi nhấc tay.
- **Con trỏ không được di chuyển** trong lúc kéo âm lượng (chặn mouseMoved bằng CGEventTap khi gesture đang hoạt động).
- *(Quyết định của Devin)* Chính sách "giành" touch: khi 1 ngón **đặt xuống** trong vùng mép trái, app tạm giữ (buffer) các mouseMoved ngay từ đầu cho đến khi xác định được hướng (vài mm). Nếu hướng chủ đạo là dọc → giành touch làm thanh trượt, bỏ các chuyển động đã giữ. Nếu là ngang / không rõ, hoặc có ngón thứ 2 chạm, hoặc có click → nhả, phát lại chuyển động đã giữ thành một delta để con trỏ bắt kịp. Mục tiêu: không có volume bắn nhầm và con trỏ không bị "đứng hình" giữa chừng.
- Thiết bị output không hỗ trợ chỉnh âm lượng phần mềm (vd. một số HDMI) → HUD hiển thị trạng thái không hỗ trợ, không làm gì.

### 2.3 Lướt tab bằng 3 ngón
- Khi 3 ngón chạm và hướng di chuyển chủ đạo là ngang (khóa hướng sau một ngưỡng nhỏ) → bắt đầu lướt tab.
- Người dùng **không** giữ phím nào. Lúc bắt đầu, app tự nhấn giữ ⌃ (sự kiện tổng hợp). Mỗi khi quãng ngang đạt một bước (mặc định ~1 cm **vật lý**, để cảm giác giống nhau trên mọi trackpad) → gửi Tab (sang phải) hoặc ⇧Tab (sang trái). Khi nhấc tay → nhả ⌃.
- **Giữ ở mép để chạy tiếp:** nếu các ngón đã đến sát mép trái/phải của trackpad và đứng yên ở đó, tab tiếp tục tự chuyển theo hướng đó với nhịp đều (builder chọn nhịp, khoảng vài tab/giây) cho đến khi nhấc tay hoặc kéo ngón vào trong.
- Nhờ giữ ⌃ suốt gesture: trình duyệt (Safari/Chrome/Arc) đổi tab trực tiếp theo ngón tay; app dạng MRU (VS Code…) hiện danh sách và **chọn khi thả tay**.
- Đảm bảo ⌃ luôn được nhả kể cả khi tracking bị gián đoạn (mất thiết bị, sleep, app crash-guard), tránh kẹt phím.
- Phân biệt với 3 Finger Swipe Down (#6) bằng khóa hướng; vuốt **lên** 3 ngón để nguyên cho Mission Control của hệ thống (app bỏ qua).

### 2.4 Touch Bar
Thay Touch Bar mặc định bằng Touch Bar của app (system-modal), giữ Control Strip của hệ thống ở bên phải. Từ trái sang phải:
1. Nút ✕ (close box của hệ thống) — đóng Touch Bar app, trả lại Touch Bar hệ thống.
2. Ngày giờ, định dạng `Tue 01/12 12:08 AM` (`EEE dd/MM h:mm a`), cập nhật đúng biên phút.
3. Thời gian pin còn lại: `∞` khi đang cắm sạc (AC), `h:mm` khi chạy pin, ký hiệu chờ khi hệ thống đang ước tính. Cập nhật theo thông báo thay đổi nguồn điện (IOPowerSources), không polling.
4. Dock widget: icon các app đang chạy (activation policy `.regular`), chấm nhỏ dưới mỗi icon, chạm để activate app. Cuộn ngang nếu tràn. Cập nhật theo thông báo NSWorkspace (launch/terminate/activate). Icon được cache ở kích thước nhỏ.
- Mở lại Touch Bar app sau khi đã đóng: đường chính là menu bar. *(Quyết định của Devin)* Item trên Control Strip là tùy chọn: làm nếu API riêng cho phép đặt item vào Control Strip (như MTMR/Pock), không làm thì cũng không sao.
- Tự hiện lại khi app khởi động và sau khi máy wake. *(Quyết định của Devin)* Trạng thái đã đóng bằng ✕ chỉ có tác dụng trong phiên chạy, không lưu vào cấu hình.
- *(Quyết định của Devin)* Ngày giờ dùng locale `en_US_POSIX` để ra đúng `Tue 01/12 12:08 AM`, không phụ thuộc ngôn ngữ hệ thống.

### 2.5 Tự hiệu chỉnh (calibration)
- Các ngưỡng có thể tự chỉnh, mỗi ngưỡng có **giới hạn trên/dưới** cứng: thời lượng tap tối đa, độ dịch chuyển tap tối đa, độ rộng vùng mép trái, ngưỡng quãng vuốt/khóa hướng, độ "yên" của ngón giữ trong TipTap.
- Tín hiệu (chỉ ở mức gesture, **không** theo dõi bàn phím):
  - *Nhận nhầm*: một action rời rạc vừa chạy thì trong ~1.5s người dùng làm gesture ngược lại (TipTap trái rồi phải, hoặc ngược lại) hoặc lướt tab ngắn rồi đảo chiều ngay → siết ngưỡng liên quan một bước nhỏ.
  - *Suýt nhận*: gesture gần đạt ngưỡng nhưng bị loại, rồi trong ~1.5s người dùng thử lại và gesture đó được nhận → nới ngưỡng liên quan một bước nhỏ.
- *(Quyết định của Devin)* Tín hiệu nhận nhầm chỉ áp dụng cho các gesture có hành động ngược lại quan sát được: TipTap trái/phải và lướt tab. ⌘W, 3 ngón tap, 3 ngón vuốt xuống chỉ dùng tín hiệu suýt nhận (vuốt lên 3 ngón thuộc về Mission Control, app không thấy được).
- Bước chỉnh nhỏ, có kìm (clamp), lưu bền vững cùng cấu hình. Menu bar có "Reset calibration" và công tắc bật/tắt tự hiệu chỉnh.

### 2.6 App shell
- App menu bar (LSUIElement, không có Dock icon, không cửa sổ ở bản 1).
- *(Quyết định của Devin)* Khi tắt toàn bộ cử chỉ, event tap cho mọi sự kiện đi qua nguyên vẹn (không nuốt click, không chặn con trỏ).
- *(Quyết định của Devin)* Phát hiện BTT: kiểm tra lúc khởi động và lắng nghe NSWorkspace khi app khác mở; nếu BTT đang chạy thì hiện cảnh báo trên menu bar (icon + dòng chữ "BetterTouchTool đang chạy, hãy thoát nó"). Không tự kill BTT.
- Menu: Bật/tắt toàn bộ cử chỉ · Hiện Touch Bar · Tự hiệu chỉnh (bật/tắt) · Reset calibration · Mở khi đăng nhập (SMAppService) · Thoát.
- Lần đầu chạy: hướng dẫn cấp quyền Accessibility; chỉ ra các cài đặt hệ thống cần đổi (mục 4).
- Tự đăng ký lại thiết bị multitouch sau wake / khi danh sách thiết bị thay đổi.

### 2.7 Đa thiết bị (trackpad tích hợp + Magic Trackpad rời)
- Theo dõi mọi thiết bị multitouch dạng trackpad; Magic Mouse bỏ qua ở bản 1.
- Kết nối/ngắt Bluetooth lúc đang chạy (hot-plug), sleep/wake: tự đăng ký lại thiết bị, không cần khởi động lại app.
- Mỗi thiết bị có máy trạng thái gesture riêng; không ghép ngón tay giữa hai thiết bị (2 ngón trên trackpad này + 1 ngón trên trackpad kia **không** là 3 ngón).
- Ngưỡng tính theo **đơn vị vật lý (mm)** dựa trên kích thước cảm biến từng thiết bị, không theo tỉ lệ, vì Magic Trackpad lớn hơn trackpad 13" đáng kể.
- Calibration lưu **riêng theo từng thiết bị** (định danh ổn định của thiết bị, vd. loại thiết bị + serial/ID nếu có).
- 4 Finger Click: sự kiện click của hệ thống không cho biết đến từ thiết bị nào → gán cho thiết bị đang có đúng 4 ngón chạm tại thời điểm click.
- Chặn mouseMoved khi kéo âm lượng chỉ cần tác động lên con trỏ chung; vẫn phải đúng khi người dùng đang dùng trackpad kia.

## 3. Ngoài phạm vi / Chống mục tiêu

**Không làm ở bản 1:** giao diện cài đặt; Magic Mouse (bản ngay sau — dự kiến: chạm giữa chuột + click → middle click; 2 ngón vuốt dọc → âm lượng thanh trượt); cấu hình theo từng app; tạo cử chỉ bằng cách "làm thử" (người dùng chưa cần); App Store / sandbox; Intel.

**Chống mục tiêu — coi là thất bại dù "chạy được":**
- RAM nền vượt ~40 MB, hoặc CPU không về ~0% khi không chạm trackpad.
- Có độ trễ cảm nhận được với cử chỉ liên tục (âm lượng, lướt tab).
- Cử chỉ bắn nhầm khi gõ phím, cuộn 2 ngón, click/kéo thông thường; phá vỡ click thường hoặc 4 ngón chuyển desktop.
- Kẹt phím ⌃ hoặc con trỏ bị khóa sau gesture.

## 4. Ràng buộc

- **Private API bắt buộc:** MultitouchSupport.framework (đọc từng ngón trên trackpad) và DFRFoundation / API system-modal của NSTouchBar (Touch Bar toàn hệ thống). Hệ quả: không lên App Store; có thể hỏng khi macOS cập nhật — cô lập phần gọi private API sau một lớp mỏng để dễ sửa. Tham khảo cách gọi từ các dự án mở MTMR/Pock (Touch Bar) và Jitouch (multitouch), không lấy làm nền.
- **App không chặn được cử chỉ hệ thống**, chỉ đọc song song. Người dùng phải đổi trong System Settings → Trackpad → More Gestures: *Swipe between full-screen applications* → **"Swipe Left or Right with Four Fingers"** (hiện đang là "ba hoặc bốn ngón" cho cả trackpad tích hợp lẫn Magic Trackpad rời, sẽ xung đột với lướt tab; cài đặt này áp dụng chung cho cả hai). Hiện trạng đã xác minh: Look Up 3 ngón tap = tắt, App Exposé = tắt, Mission Control = vuốt lên 3/4 ngón (giữ nguyên).
- **Phải thoát BTT** khi chạy MagicApple (nếu không cả hai cùng bắn action).
- Quyền **Accessibility** (CGEvent posting + event tap để nuốt click 4 ngón và chặn mouseMoved). Quyền này gắn với chữ ký code: ký ad-hoc thay đổi mỗi lần build sẽ làm mất quyền → cần chữ ký ổn định (vd. chứng chỉ self-signed cục bộ).
- Swift 6.3, toolchain có sẵn trên máy; không dùng thư viện bên thứ ba. AppKit cho bản 1 (SwiftUI dành cho giao diện cài đặt sau, chỉ nạp khi mở).
- Hiệu năng: hoàn toàn hướng sự kiện (callback multitouch, thông báo hệ thống, timer canh biên phút). Không polling. Callback multitouch phải rẻ (chỉ toán trên tọa độ), không cấp phát nặng mỗi frame.

## 5. Các cách đã cân nhắc

1. **Tự viết app Swift, trigger→action là dữ liệu** — *đã chọn*. Tốn công hơn một chút so với hard-code, nhưng giao diện cài đặt sau này chỉ là thêm UI sửa dữ liệu, không viết lại lõi; gần như không tốn thêm RAM.
2. Tự viết, hard-code 7 cử chỉ + 3 widget — nhanh nhất cho bản 1 nhưng phải viết lại lõi khi làm cài đặt; đi ngược kế hoạch.
3. Ghép MTMR + Jitouch — có sẵn widget/cử chỉ nhưng hai codebase khác kiểu (Swift / Objective-C cũ, ít bảo trì), gánh code thừa, khó đạt mục tiêu tài nguyên.

## 6. Mô hình cấu hình (đã quyết)

- Cấu hình là dữ liệu Codable, lưu JSON tại `~/Library/Application Support/MagicApple/config.json`; lần đầu chạy ghi bộ mặc định ở mục 2. Calibration lưu cùng chỗ (file riêng hoặc cùng file — builder chọn).
- Hai loại trigger: **rời rạc** (tap, click, swipe, TipTap) và **liên tục** (edge slide, 3-finger horizontal drag). Mỗi trigger có tham số (số ngón, vùng, hướng…) và một danh sách action.
- Action bản 1: `middleClick`, `keyShortcut(modifiers, key)`, `openApp(bundleID)`, `volumeSlider` (liên tục), `tabScrub` (liên tục). Thiết kế để thêm loại mới (độ sáng, tua video…) mà không đổi lõi.
- Danh sách widget Touch Bar cũng là dữ liệu (`closeBox`, `dateTime(format)`, `batteryRemaining`, `dock`).

## 7. Tiêu chí thành công

- Cả 7 cử chỉ + Touch Bar hoạt động tương đương BTT trong dùng thực tế hằng ngày; người dùng có thể gỡ BTT.
- Đo trên máy người dùng: RSS nền ≤ ~40 MB, CPU ~0% khi không chạm, so sánh trực tiếp với BTT (157 MB).
- Không có bắn nhầm đáng kể sau vài ngày dùng; calibration không làm trôi ngưỡng ra ngoài giới hạn.

## 8. Để lại cho builder

- Cấu trúc project và cách đóng gói `.app` (SwiftPM + script, hoặc Xcode project), cách ký ổn định.
- Giá trị mặc định chính xác của các ngưỡng (trong giới hạn hợp lý), thuật toán nhận diện cụ thể, máy trạng thái gesture.
- Thiết kế HUD âm lượng cụ thể (miễn giống tinh thần HUD hệ thống).
- Cách bố trí code private API (bridging header / dlopen), xử lý lỗi khi không nạp được framework (báo trên menu bar, không crash).
- Có hot-reload `config.json` hay không.
- Chiến lược test: tách bộ nhận diện gesture thành logic thuần (input là chuỗi frame chạm) để test bằng dữ liệu ghi lại/giả lập.
