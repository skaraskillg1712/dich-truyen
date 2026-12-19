import SwiftUI

struct BrowserScreen: View {
    @ObservedObject var viewModel: BrowserViewModel
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var translationCoordinator: TranslationCoordinator
    @EnvironmentObject private var libraryStore: OfflineLibraryStore

    @State private var showBookmarksSheet = false
    @State private var showFontSheet = false
    @FocusState private var isAddressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            topAddressBar

            if viewModel.isLoading {
                ProgressView(value: max(0.05, viewModel.estimatedProgress))
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
            }

            liveNotificationBars

            ComicWebViewRepresentable(viewModel: viewModel)
                .edgesIgnoringSafeArea(.horizontal)

            bottomComicControlDock
        }
        .sheet(isPresented: $showBookmarksSheet) {
            BookmarksSheetView(
                currentTitle: viewModel.pageTitle,
                currentURL: viewModel.currentURLString,
                onSelectURL: { selectedURL in
                    showBookmarksSheet = false
                    viewModel.loadInput(selectedURL)
                }
            )
        }
        .sheet(isPresented: $showFontSheet) {
            FontQuickSettingsSheet(viewModel: viewModel)
                .presentationDetents([.height(295)])
        }
        .onChange(of: settings.autoTranslateOnScroll) { _ in
            viewModel.syncJSConfig()
        }
        .onChange(of: settings.fontScale) { _ in
            viewModel.syncJSConfig()
        }
        .onChange(of: settings.maxFontPx) { _ in
            viewModel.syncJSConfig()
        }
        .onChange(of: settings.fontStyleRaw) { _ in
            viewModel.syncJSConfig()
        }
    }

    // MARK: - Dải thông báo tiến độ Tự cuộn / Đang lưu / Đã lưu thành công

    @ViewBuilder
    private var liveNotificationBars: some View {
        if viewModel.isAutoPilotRunning, let autoText = viewModel.autoPilotStatusText {
            HStack(spacing: 8) {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(0.75)
                Text(autoText)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer()
                Button {
                    viewModel.stopAutoPilot()
                } label: {
                    Text("Dừng")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.22))
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.indigo.opacity(0.94))
        } else if let dlStatus = libraryStore.downloadStatusText {
            HStack(spacing: 8) {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(0.75)
                Text(dlStatus)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.blue.opacity(0.93))
        } else if let toast = viewModel.toastMessage {
            HStack(spacing: 8) {
                Text(toast)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(2)
                Spacer()
                Button {
                    viewModel.toastMessage = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.white.opacity(0.85))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.green.opacity(0.92))
        } else if let banner = translationCoordinator.lastStatusBanner {
            HStack(spacing: 8) {
                Text(banner)
                    .font(.caption)
                    .foregroundColor(.white)
                    .lineLimit(2)
                Spacer()
                Button {
                    translationCoordinator.lastStatusBanner = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.white.opacity(0.85))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.orange.opacity(0.92))
        }
    }

    // MARK: - Thanh địa chỉ Web trên cùng

    private var topAddressBar: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 28, height: 34)
            }
            .disabled(!viewModel.canGoBack)

            Button {
                viewModel.goForward()
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 26, height: 34)
            }
            .disabled(!viewModel.canGoForward)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundColor(.secondary)

                TextField("Nhập link web truyện hoặc từ khóa...", text: $viewModel.addressText)
                    .font(.subheadline)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .focused($isAddressFocused)
                    .submitLabel(.go)
                    .onSubmit {
                        isAddressFocused = false
                        viewModel.loadInput(viewModel.addressText)
                    }

                if !viewModel.addressText.isEmpty && isAddressFocused {
                    Button {
                        viewModel.addressText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                } else {
                    Button {
                        viewModel.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Button {
                isAddressFocused = false
                showBookmarksSheet = true
            } label: {
                Image(systemName: "book.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 30, height: 34)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color(.systemBackground))
    }

    // MARK: - Cụm điều khiển 2 tầng dưới đáy: Rõ ràng từng công tắc Bật/Tắt Tự dịch, Tự lưu, Tự cuộn & Lưu

    private var bottomComicControlDock: some View {
        VStack(spacing: 6) {
            // HÀNG 1: 3 Công tắc Bật / Tắt trực quan ngay trên màn hình
            HStack(spacing: 6) {
                // 1. Bật / Tắt Tự dịch khi cuộn
                Button {
                    settings.autoTranslateOnScroll.toggle()
                    viewModel.syncJSConfig()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: settings.autoTranslateOnScroll ? "bolt.fill" : "bolt.slash")
                            .font(.system(size: 11, weight: .bold))
                        Text(settings.autoTranslateOnScroll ? "Tự dịch: BẬT" : "Tự dịch: TẮT")
                            .font(.system(size: 11.5, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(settings.autoTranslateOnScroll ? Color.blue : Color(.secondarySystemBackground))
                    .foregroundColor(settings.autoTranslateOnScroll ? .white : .secondary)
                    .clipShape(Capsule())
                }

                // 2. Nút Bật / Tắt Tự động Lưu chương khi dịch xong
                Button {
                    settings.autoSaveTranslatedChapter.toggle()
                    viewModel.showToast(
                        settings.autoSaveTranslatedChapter
                            ? "💾 Đã BẬT Tự lưu: Đọc/dịch hết chương sẽ tự động lưu vào Kho Offline!"
                            : "Đã TẮT Tự động lưu chương."
                    )
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: settings.autoSaveTranslatedChapter ? "externaldrive.fill.badge.checkmark" : "externaldrive")
                            .font(.system(size: 11, weight: .bold))
                        Text(settings.autoSaveTranslatedChapter ? "Tự lưu: BẬT" : "Tự lưu: TẮT")
                            .font(.system(size: 11.5, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(settings.autoSaveTranslatedChapter ? Color.green : Color(.secondarySystemBackground))
                    .foregroundColor(settings.autoSaveTranslatedChapter ? .white : .secondary)
                    .clipShape(Capsule())
                }

                // 3. Nút Bật / Tắt Rảnh Tay: Tự Cuộn & Tự Lật Trang -> Dịch -> Gom Lưu lại
                Button {
                    viewModel.toggleAutoPilot()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.isAutoPilotRunning ? "stop.fill" : "play.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text(
                            viewModel.isAutoPilotRunning
                                ? (viewModel.sessionTotalSavedPages > 0 ? "Dừng (\(viewModel.sessionTotalSavedPages))" : "Dừng cày")
                                : "Tự cày & Lưu"
                        )
                        .font(.system(size: 11.5, weight: .bold))
                        .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(viewModel.isAutoPilotRunning ? Color.red : Color.indigo)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
                }
            }

            // HÀNG 2: Ngôn ngữ, Dịch ngay/Dịch lại, Font chữ Aa, Khiên chặn QC, Ẩn/Hiện chữ & Lưu ngay
            HStack(spacing: 8) {
                Menu {
                    Picker("Ngôn ngữ truyện", selection: Binding(
                        get: { settings.sourceLanguage },
                        set: { newLang in
                            settings.sourceLanguage = newLang
                            viewModel.retranslateEntirePage()
                        }
                    )) {
                        ForEach(ComicSourceLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("\(settings.sourceLanguage.shortBadge)→VI")
                            .font(.caption.weight(.bold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.14))
                    .foregroundColor(.accentColor)
                    .clipShape(Capsule())
                }

                Button {
                    viewModel.translateVisibleNow()
                } label: {
                    HStack(spacing: 4) {
                        if viewModel.pendingCount > 0 || translationCoordinator.activeJobsCount > 0 {
                            ProgressView()
                                .scaleEffect(0.68)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.caption2.weight(.bold))
                        }
                        Text(statusButtonTitle)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
                }
                .contextMenu {
                    Button {
                        viewModel.retranslateEntirePage()
                    } label: {
                        Label("Quét & Dịch lại toàn trang", systemImage: "arrow.triangle.2.circlepath")
                    }
                }

                Spacer(minLength: 0)

                // Dịch lại nhanh 1 chạm
                Button {
                    viewModel.retranslateEntirePage()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13.5, weight: .bold))
                        .frame(width: 31, height: 31)
                        .background(Color(.secondarySystemBackground))
                        .foregroundColor(.primary)
                        .clipShape(Circle())
                }

                // Chỉnh Font & Cỡ chữ (Aa)
                Button {
                    showFontSheet = true
                } label: {
                    Image(systemName: "textformat.size")
                        .font(.system(size: 13.5, weight: .bold))
                        .frame(width: 31, height: 31)
                        .background(Color(.secondarySystemBackground))
                        .foregroundColor(.primary)
                        .clipShape(Circle())
                }

                // Khiên chặn Quảng cáo & Chạm ẩn banner
                Menu {
                    Toggle("Khóa nhảy trang & Chặn quảng cáo", isOn: Binding(
                        get: { settings.adBlockEnabled },
                        set: { newVal in
                            settings.adBlockEnabled = newVal
                            viewModel.refreshAdBlocker(enabled: newVal)
                            viewModel.syncJSConfig()
                        }
                    ))

                    Button {
                        viewModel.toggleZapAdMode()
                    } label: {
                        Label(
                            viewModel.zapAdMode ? "Thoát chế độ chạm ẩn QC" : "Chạm tay ẩn banner quảng cáo",
                            systemImage: "hand.tap.fill"
                        )
                    }

                    Button(role: .destructive) {
                        viewModel.clearZappedAdsOnCurrentSite()
                    } label: {
                        Label("Khôi phục các mục đã bấm ẩn", systemImage: "arrow.uturn.backward")
                    }
                } label: {
                    Image(systemName: viewModel.zapAdMode ? "hand.tap.fill" : (settings.adBlockEnabled ? "shield.fill" : "shield.slash"))
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 31, height: 31)
                        .background(
                            viewModel.zapAdMode
                                ? Color.red.opacity(0.2)
                                : (settings.adBlockEnabled ? Color.teal.opacity(0.18) : Color(.secondarySystemBackground))
                        )
                        .foregroundColor(
                            viewModel.zapAdMode
                                ? .red
                                : (settings.adBlockEnabled ? .teal : .secondary)
                        )
                        .clipShape(Circle())
                }

                // Ẩn / Hiện bản dịch Tiếng Việt
                Button {
                    viewModel.toggleOverlays()
                } label: {
                    Image(systemName: viewModel.overlaysVisible ? "eye.fill" : "eye.slash")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 31, height: 31)
                        .background(Color(.secondarySystemBackground))
                        .foregroundColor(viewModel.overlaysVisible ? .primary : .secondary)
                        .clipShape(Circle())
                }

                // Menu Lưu ngay & Tùy chọn Tự sang ảnh / trang sau
                Menu {
                    Button {
                        Task { await viewModel.saveCurrentChapterToOfflineLibrary(isAutoTriggered: false) }
                    } label: {
                        Label("Lưu ngay trang hiện tại vào Kho Offline", systemImage: "square.and.arrow.down.fill")
                    }

                    Button {
                        viewModel.startAutoPilot()
                    } label: {
                        Label("Bắt đầu Tự cuộn + Tự lật trang → Dịch → Lưu", systemImage: "play.circle.fill")
                    }

                    Divider()

                    Toggle("Tự bấm sang ảnh / trang kế tiếp", isOn: $settings.autoPilotNextChapter)

                    Picker("Giới hạn gom tối đa", selection: $settings.autoPilotMaxPages) {
                        Text("Tối đa 50 ảnh/lần").tag(50)
                        Text("Tối đa 150 ảnh/lần").tag(150)
                        Text("Tối đa 300 ảnh/lần").tag(300)
                        Text("Tối đa 500 ảnh/lần").tag(500)
                    }
                } label: {
                    Image(systemName: "arrow.down.to.line.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 31, height: 31)
                        .background(Color(.secondarySystemBackground))
                        .foregroundColor(.accentColor)
                        .clipShape(Circle())
                }
                .disabled(viewModel.isSavingChapter)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(.systemBackground))
        .overlay(Divider(), alignment: .top)
    }

    private var statusButtonTitle: String {
        let jobs = max(viewModel.pendingCount, translationCoordinator.activeJobsCount)
        if jobs > 0 {
            return "Dịch (\(jobs))"
        }
        if viewModel.translatedCount > 0 {
            return "Đã dịch \(viewModel.translatedCount)"
        }
        return "Dịch"
    }
}

// MARK: - Bảng quản lý Dấu trang Web Truyện

struct BookmarksSheetView: View {
    @EnvironmentObject private var libraryStore: OfflineLibraryStore
    @Environment(\.dismiss) private var dismiss

    let currentTitle: String
    let currentURL: String
    let onSelectURL: (String) -> Void

    var body: some View {
        NavigationStack {
            List {
                if !currentURL.isEmpty {
                    Section("Trang đang mở") {
                        Button {
                            libraryStore.addBookmark(title: currentTitle, urlString: currentURL)
                        } label: {
                            Label("Lưu trang hiện tại vào Dấu trang", systemImage: "plus.circle.fill")
                        }
                    }
                }

                Section("Danh sách Web Truyện đã lưu") {
                    ForEach(libraryStore.bookmarks) { item in
                        Button {
                            onSelectURL(item.urlString)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title)
                                    .font(.body.weight(.medium))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                Text(item.urlString)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .onDelete(perform: libraryStore.deleteBookmarks)
                }
            }
            .navigationTitle("Dấu trang Truyện")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Bảng chỉnh nhanh Font chữ, Cỡ chữ & Trần chữ to nhất

struct FontQuickSettingsSheet: View {
    @ObservedObject var viewModel: BrowserViewModel
    @EnvironmentObject private var settings: AppSettingsStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Picker("Font chữ Tiếng Việt", selection: Binding(
                    get: { settings.fontStyle },
                    set: {
                        settings.fontStyle = $0
                        viewModel.syncJSConfig()
                    }
                )) {
                    ForEach(ComicFontStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Tỷ lệ cỡ chữ")
                        Spacer()
                        Text("\(Int(settings.fontScale * 100))%")
                            .foregroundColor(.secondary)
                    }
                    Slider(value: $settings.fontScale, in: 0.55...1.50, step: 0.05)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Giới hạn chữ to nhất")
                        Spacer()
                        Text("\(Int(settings.maxFontPx))px")
                            .foregroundColor(.secondary)
                    }
                    Slider(value: $settings.maxFontPx, in: 10...26, step: 1)
                }
            }
            .navigationTitle("Chỉnh Chữ Truyện Tranh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") { dismiss() }
                }
            }
        }
    }
}
