import SwiftUI

struct SettingsScreen: View {
    @ObservedObject var tabManager: BrowserTabManager
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var translationCoordinator: TranslationCoordinator

    @State private var downloadingLang: ComicSourceLanguage? = nil
    @State private var alertMessage: String? = nil

    private let downloadableLanguages: [ComicSourceLanguage] = [
        .chineseSimplified,
        .chineseTraditional,
        .korean,
        .japanese,
        .english
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Bộ máy dịch", selection: Binding(
                        get: { settings.engineMode },
                        set: { settings.engineMode = $0 }
                    )) {
                        ForEach(TranslationEngineMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    Picker("Ngôn ngữ truyện mặc định", selection: Binding(
                        get: { settings.sourceLanguage },
                        set: { settings.sourceLanguage = $0 }
                    )) {
                        ForEach(ComicSourceLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }
                } header: {
                    Text("Công nghệ Dịch")
                } footer: {
                    Text("Trên iOS 18 trở lên, chế độ Offline Apple chạy 100% trên chip Neural Engine của iPhone, miễn phí và không cần mạng sau khi tải gói ngôn ngữ.")
                }

                Section {
                    ForEach(downloadableLanguages) { lang in
                        let status = translationCoordinator.packStatuses[lang] ?? .unknown
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(lang.displayName) → Tiếng Việt")
                                    .font(.body)
                                Text(status.label)
                                    .font(.caption)
                                    .foregroundColor(status == .installed ? .green : .secondary)
                            }
                            Spacer()
                            if downloadingLang == lang {
                                ProgressView()
                            } else if status == .installed {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundColor(.green)
                            } else if status != .unsupportedOnOS {
                                Button("Tải gói") {
                                    downloadPack(for: lang)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                    }

                    Button {
                        Task { await translationCoordinator.refreshOfflinePackStatuses() }
                    } label: {
                        Label("Kiểm tra lại trạng thái gói Offline", systemImage: "arrow.clockwise")
                    }
                } header: {
                    Text("Gói Ngôn Ngữ Offline (Apple iOS 18+)")
                } footer: {
                    Text("Mẹo: Bạn cũng có thể vào Cài đặt của iPhone → Ứng dụng → Dịch thuật (Translate) → Ngôn ngữ đã tải về để tải sẵn Tiếng Việt, Trung, Hàn, Nhật, Anh.")
                }

                Section {
                    Toggle("Tự động dịch ảnh truyện khi cuộn trang", isOn: $settings.autoTranslateOnScroll)

                    Toggle("Tự động dịch chữ giao diện Web (Anh/Trung/Hàn/Nhật → Việt)", isOn: Binding(
                        get: { settings.translateWebTextEnabled },
                        set: { newVal in
                            settings.translateWebTextEnabled = newVal
                            tabManager.syncAllJSConfigs()
                        }
                    ))

                    Toggle("Tự động lưu chương vào Kho Offline khi dịch xong", isOn: $settings.autoSaveTranslatedChapter)

                    Picker("Chế độ Cày & Lưu mặc định", selection: Binding(
                        get: { settings.autoPilotMode },
                        set: { settings.autoPilotMode = $0 }
                    )) {
                        ForEach(AutoPilotCrawlMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }

                    Picker("Giới hạn trang mỗi phiên (Chế độ 2)", selection: $settings.autoPilotMaxPages) {
                        Text("50 trang").tag(50)
                        Text("150 trang").tag(150)
                        Text("300 trang").tag(300)
                        Text("500 trang").tag(500)
                    }

                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .foregroundColor(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Đang bảo vệ tự động \(tabManager.tabs.count) Tab trình duyệt")
                                .font(.subheadline.weight(.semibold))
                            Text("Luôn lưu URL & vị trí cuộn qua mọi lần tắt, văng hay cập nhật App (chỉ xóa khi bạn tự bấm đóng Tab).")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                } header: {
                    Text("Tự động Dịch, Lưu & Bảo vệ Tab")
                }

                Section("Hiển thị & Trình duyệt") {
                    Toggle("Chặn quảng cáo & Khóa nhảy trang", isOn: Binding(
                        get: { settings.adBlockEnabled },
                        set: { newVal in
                            settings.adBlockEnabled = newVal
                            tabManager.refreshAllAdBlockers(enabled: newVal)
                        }
                    ))

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Cỡ chữ Tiếng Việt trong ô thoại")
                            Spacer()
                            Text("\(Int(settings.fontScale * 100))%")
                                .foregroundColor(.secondary)
                        }
                        Slider(value: $settings.fontScale, in: 0.75...1.45, step: 0.05)
                            .onChange(of: settings.fontScale) { _ in
                                tabManager.syncAllJSConfigs()
                            }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Trang chủ mặc định khi mở Tab mới")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField("https://...", text: $settings.homeURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                    }
                }

                Section("Bộ nhớ đệm") {
                    Button(role: .destructive) {
                        translationCoordinator.clearCaches()
                        alertMessage = "Đã xóa sạch bộ nhớ đệm ảnh và bản dịch tạm thời (các Tab đang mở vẫn được giữ nguyên)."
                    } label: {
                        Label("Xóa bộ nhớ đệm dịch & ảnh", systemImage: "trash")
                    }
                }
            }
            .navigationTitle("Cài Đặt")
            .task {
                await translationCoordinator.refreshOfflinePackStatuses()
            }
            .alert("Thông báo", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("Đóng", role: .cancel) { alertMessage = nil }
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    private func downloadPack(for lang: ComicSourceLanguage) {
        guard downloadingLang == nil else { return }
        downloadingLang = lang
        Task {
            defer { downloadingLang = nil }
            do {
                try await translationCoordinator.promptDownloadOfflinePack(for: lang)
            } catch {
                alertMessage = "Chưa hoàn tất tải gói \(lang.displayName): \(error.localizedDescription)"
            }
        }
    }
}
