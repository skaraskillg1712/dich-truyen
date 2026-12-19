import SwiftUI

struct BrowserScreen: View {
    @ObservedObject var viewModel: BrowserViewModel
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var translationCoordinator: TranslationCoordinator
    @EnvironmentObject private var libraryStore: OfflineLibraryStore

    @State private var showBookmarksSheet = false
    @State private var showFontSheet = false
    @State private var alertMessage: String? = nil
    @FocusState private var isAddressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            topAddressBar

            if viewModel.isLoading {
                ProgressView(value: max(0.05, viewModel.estimatedProgress))
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
            }

            if let dlStatus = libraryStore.downloadStatusText {
                statusBanner(text: dlStatus, color: .blue)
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

            ComicWebViewRepresentable(viewModel: viewModel)
                .edgesIgnoringSafeArea(.horizontal)

            bottomComicToolbar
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
        .alert("Thông báo", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("Đóng", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
        .sheet(isPresented: $showFontSheet) {
            FontQuickSettingsSheet(viewModel: viewModel)
                .presentationDetents([.height(290)])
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

    // MARK: - Thanh địa chỉ Web

    private var topAddressBar: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 30, height: 34)
            }
            .disabled(!viewModel.canGoBack)

            Button {
                viewModel.goForward()
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 28, height: 34)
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
                    .frame(width: 32, height: 34)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(.systemBackground))
    }

    // MARK: - Thanh công cụ Dịch Truyện chuyên dụng dưới đáy

    private var bottomComicToolbar: some View {
        HStack(spacing: 10) {
            // 1. Chọn ngôn ngữ gốc của truyện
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
                HStack(spacing: 4) {
                    Image(systemName: "character.bubble.fill")
                        .font(.caption)
                    Text("\(settings.sourceLanguage.shortBadge)→VI")
                        .font(.caption.weight(.bold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Color.accentColor.opacity(0.14))
                .foregroundColor(.accentColor)
                .clipShape(Capsule())
            }

            // 2. Nút Dịch Ngay / Dịch Lại
            Button {
                viewModel.translateVisibleNow()
            } label: {
                HStack(spacing: 5) {
                    if viewModel.pendingCount > 0 || translationCoordinator.activeJobsCount > 0 {
                        ProgressView()
                            .scaleEffect(0.72)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.bold))
                    }
                    Text(statusButtonTitle)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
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

                Toggle("Tự động dịch khi cuộn", isOn: $settings.autoTranslateOnScroll)

                Toggle("Chặn QC & Tự mở tab mới", isOn: Binding(
                    get: { settings.adBlockEnabled },
                    set: { newVal in
                        settings.adBlockEnabled = newVal
                        viewModel.refreshAdBlocker(enabled: newVal)
                    }
                ))
            }

            Spacer(minLength: 2)

            // 3. Chỉnh nhanh Font & Cỡ chữ (Aa)
            Button {
                showFontSheet = true
            } label: {
                Image(systemName: "textformat.size")
                    .font(.system(size: 14, weight: .bold))
                    .frame(width: 32, height: 32)
                    .background(Color(.secondarySystemBackground))
                    .foregroundColor(.primary)
                    .clipShape(Circle())
            }

            // 4. Bật / Tắt Chặn Quảng Cáo & Khóa Nhảy Trang + Chạm ẩn QC thủ công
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
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 32, height: 32)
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

            // 5. Ẩn / Hiện bản dịch đè lên truyện
            Button {
                viewModel.toggleOverlays()
            } label: {
                Image(systemName: viewModel.overlaysVisible ? "eye.fill" : "eye.slash")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 34, height: 32)
                    .background(Color(.secondarySystemBackground))
                    .foregroundColor(viewModel.overlaysVisible ? .primary : .secondary)
                    .clipShape(Circle())
            }

            // 4. Lưu toàn bộ chương về máy đọc Offline 100%
            Button {
                saveCurrentChapterOffline()
            } label: {
                Image(systemName: "arrow.down.to.line.circle.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 34, height: 32)
                    .background(Color(.secondarySystemBackground))
                    .foregroundColor(.accentColor)
                    .clipShape(Circle())
            }
            .disabled(viewModel.isSavingChapter)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(.systemBackground))
        .overlay(Divider(), alignment: .top)
    }

    private var statusButtonTitle: String {
        let jobs = max(viewModel.pendingCount, translationCoordinator.activeJobsCount)
        if jobs > 0 {
            return "Đang dịch (\(jobs))"
        }
        if viewModel.translatedCount > 0 {
            return "Đã dịch \(viewModel.translatedCount)"
        }
        return "Dịch trang"
    }

    private func statusBanner(text: String, color: Color) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .tint(.white)
                .scaleEffect(0.75)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundColor(.white)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(color.opacity(0.92))
    }

    private func saveCurrentChapterOffline() {
        guard !viewModel.isSavingChapter else { return }
        viewModel.isSavingChapter = true
        Task {
            defer { viewModel.isSavingChapter = false }
            guard let collected = await viewModel.collectChapterImagesForOffline() else {
                alertMessage = "Không tìm thấy ảnh truyện nào trên trang hiện tại. Hãy đợi trang tải xong rồi thử lại."
                return
            }
            do {
                let saved = try await libraryStore.downloadChapter(
                    title: collected.title,
                    pageURL: collected.pageURL,
                    imageURLs: collected.images
                )
                alertMessage = "Đã lưu \"\(saved.title)\" (\(saved.pages.count) trang) vào tab Kho Offline! Bạn có thể tắt mạng và mở đọc dịch Offline bất cứ lúc nào."
            } catch {
                alertMessage = error.localizedDescription
            }
        }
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

// MARK: - Bảng chỉnh nhanh Font chữ, Cỡ chữ & Trần chữ to nhất ngay khi đang đọc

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
