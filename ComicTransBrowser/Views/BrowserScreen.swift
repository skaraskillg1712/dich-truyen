import SwiftUI

struct BrowserScreen: View {
    @ObservedObject var tabManager: BrowserTabManager
    var onJumpToOfflineLibrary: (() -> Void)? = nil

    var body: some View {
        ActiveTabBrowserContentView(
            tabManager: tabManager,
            viewModel: tabManager.activeViewModel,
            onJumpToOfflineLibrary: onJumpToOfflineLibrary
        )
    }
}

private struct ActiveTabBrowserContentView: View {
    @ObservedObject var tabManager: BrowserTabManager
    @ObservedObject var viewModel: BrowserViewModel
    var onJumpToOfflineLibrary: (() -> Void)? = nil

    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var translationCoordinator: TranslationCoordinator
    @EnvironmentObject private var libraryStore: OfflineLibraryStore

    @State private var showBookmarksSheet = false
    @State private var showTabsSheet = false
    @State private var showFontSheet = false
    @FocusState private var isAddressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            topAddressBar

            if tabManager.tabs.count > 1 {
                quickTabStrip
            }

            if viewModel.isLoading {
                ProgressView(value: max(0.05, viewModel.estimatedProgress))
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
            }

            liveNotificationBars

            MultiTabWebViewContainer(
                activeWebView: viewModel.ensureWebViewCreated(),
                activeTabID: tabManager.activeTabID,
                isBrowserVisible: tabManager.isBrowserTabOnScreen
            )
            .edgesIgnoringSafeArea(.horizontal)

            bottomComicControlDock
        }
        .onAppear {
            tabManager.attachDependencies(
                coordinator: translationCoordinator,
                settings: settings,
                library: libraryStore
            )
        }
        .onChange(of: tabManager.activeTabID) { _ in
            tabManager.attachDependencies(
                coordinator: translationCoordinator,
                settings: settings,
                library: libraryStore
            )
        }
        .sheet(isPresented: $showTabsSheet) {
            TabSwitcherSheetView(tabManager: tabManager)
        }
        .sheet(isPresented: $showBookmarksSheet) {
            BookmarksSheetView(
                currentTitle: viewModel.pageTitle,
                currentURL: viewModel.currentURLString,
                onSelectURL: { selectedURL in
                    showBookmarksSheet = false
                    viewModel.loadInput(selectedURL)
                },
                onOpenInNewTab: { selectedURL in
                    showBookmarksSheet = false
                    tabManager.openNewTab(urlString: selectedURL, switchToNew: true)
                }
            )
        }
        .sheet(isPresented: $showFontSheet) {
            FontQuickSettingsSheet(tabManager: tabManager)
                .presentationDetents([.height(295)])
        }
        .onChange(of: settings.autoTranslateOnScroll) { _ in
            tabManager.syncAllJSConfigs()
        }
        .onChange(of: settings.translateWebTextEnabled) { _ in
            tabManager.syncAllJSConfigs()
        }
        .onChange(of: settings.fontScale) { _ in
            tabManager.syncAllJSConfigs()
        }
        .onChange(of: settings.maxFontPx) { _ in
            tabManager.syncAllJSConfigs()
        }
        .onChange(of: settings.fontStyleRaw) { _ in
            tabManager.syncAllJSConfigs()
        }
    }

    // MARK: - Dải chuyển Tab nhanh nằm ngang (Tự hiện khi mở từ 2 Tab trở lên)

    private var quickTabStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(tabManager.tabs) { tab in
                        let isActive = (tab.id == tabManager.activeTabID)
                        HStack(spacing: 5) {
                            Button {
                                isAddressFocused = false
                                tabManager.selectTab(tab.id)
                            } label: {
                                Text(displayLabel(for: tab))
                                    .font(.system(size: 11.5, weight: isActive ? .bold : .medium))
                                    .lineLimit(1)
                                    .frame(maxWidth: 138, alignment: .leading)
                            }

                            Button {
                                tabManager.closeTab(tab.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .frame(width: 17, height: 17)
                                    .background(
                                        isActive
                                            ? Color.white.opacity(0.24)
                                            : Color.primary.opacity(0.08)
                                    )
                                    .clipShape(Circle())
                            }
                        }
                        .padding(.leading, 10)
                        .padding(.trailing, 6)
                        .padding(.vertical, 5)
                        .background(isActive ? Color.accentColor : Color(.secondarySystemBackground))
                        .foregroundColor(isActive ? .white : .primary)
                        .clipShape(Capsule())
                        .id(tab.id)
                    }

                    Button {
                        isAddressFocused = false
                        tabManager.openNewTab(urlString: nil, switchToNew: true)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .bold))
                            .frame(width: 26, height: 26)
                            .background(Color(.secondarySystemBackground))
                            .foregroundColor(.accentColor)
                            .clipShape(Circle())
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 5)
            }
            .background(Color(.systemBackground))
            .onChange(of: tabManager.activeTabID) { newID in
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }

    private func displayLabel(for tab: PersistedBrowserTab) -> String {
        let cleanTitle = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty && cleanTitle != "Tab mới" && cleanTitle != "Đang tải..." {
            return cleanTitle
        }
        let host = tab.shortHost.trimmingCharacters(in: .whitespacesAndNewlines)
        return host.isEmpty ? "Tab mới" : host
    }

    // MARK: - Dải thông báo tiến độ Tự cuộn / Đang lưu / Đã lưu thành công

    @ViewBuilder
    private var liveNotificationBars: some View {
        if viewModel.isAutoPilotRunning, let autoText = viewModel.autoPilotStatusText {
            VStack(spacing: 5) {
                HStack(spacing: 6) {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.75)
                    Text(autoText)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }

                HStack(spacing: 6) {
                    if let jumpOffline = onJumpToOfflineLibrary {
                        Button {
                            jumpOffline()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "book.closed.fill")
                                    .font(.system(size: 10, weight: .bold))
                                Text("Để chạy ngầm & Qua đọc Offline")
                                    .font(.caption2.weight(.bold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.white)
                            .foregroundColor(.indigo)
                            .clipShape(Capsule())
                        }
                    }

                    Spacer(minLength: 2)

                    Button {
                        viewModel.pauseAutoPilot()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "pause.fill")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("Tạm dừng")
                                .font(.caption2.weight(.bold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.orange)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                    }

                    Button {
                        viewModel.cancelAutoPilot()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("Hủy")
                                .font(.caption2.weight(.bold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.red.opacity(0.9))
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.indigo.opacity(0.95))
        } else if viewModel.isAutoPilotPaused {
            HStack(spacing: 6) {
                Image(systemName: "pause.circle.fill")
                    .foregroundColor(.white)
                    .font(.subheadline)

                Text(pausedBannerText)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    viewModel.resumeAutoPilot()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("Tiếp (\(viewModel.pausedCheckpointPercent)%)")
                            .font(.caption2.weight(.bold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white)
                    .foregroundColor(.indigo)
                    .clipShape(Capsule())
                }

                Button {
                    viewModel.cancelAutoPilot()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("Hủy")
                            .font(.caption2.weight(.bold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.red.opacity(0.9))
                    .foregroundColor(.white)
                    .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.orange.opacity(0.95))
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

    // MARK: - Thanh địa chỉ Web + Nút Thêm Tab (+) + Nút Danh sách Đa Tab [N] + Dấu trang

    private var topAddressBar: some View {
        HStack(spacing: 6) {
            Button {
                viewModel.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15.5, weight: .semibold))
                    .frame(width: 24, height: 34)
            }
            .disabled(!viewModel.canGoBack)

            Button {
                viewModel.goForward()
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 15.5, weight: .semibold))
                    .frame(width: 22, height: 34)
            }
            .disabled(!viewModel.canGoForward)

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundColor(.secondary)

                TextField("Nhập link truyện hoặc từ khóa...", text: $viewModel.addressText)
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
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Nút + Mở nhanh Tab mới (ấn giữ để Nhân đôi Tab đang đọc)
            Button {
                isAddressFocused = false
                tabManager.openNewTab(urlString: nil, switchToNew: true)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 28, height: 34)
            }
            .contextMenu {
                Button {
                    tabManager.openNewTab(urlString: nil, switchToNew: true)
                } label: {
                    Label("Mở Tab mới (Trang chủ)", systemImage: "plus.square.fill")
                }

                Button {
                    tabManager.duplicateTab(tabManager.activeTabID)
                } label: {
                    Label("Nhân đôi Tab đang đọc", systemImage: "doc.on.doc.fill")
                }
            }

            // Nút [N] Quản lý toàn bộ các Tab đang mở (kiểu Safari)
            Button {
                isAddressFocused = false
                showTabsSheet = true
            } label: {
                Text("\(tabManager.tabs.count)")
                    .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                    .frame(width: 22, height: 22)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            .stroke(
                                tabManager.tabs.count > 1 ? Color.accentColor : Color.primary.opacity(0.75),
                                lineWidth: 1.8
                            )
                    )
                    .foregroundColor(tabManager.tabs.count > 1 ? .accentColor : .primary)
                    .frame(width: 28, height: 34)
            }

            // Dấu trang Web truyện
            Button {
                isAddressFocused = false
                showBookmarksSheet = true
            } label: {
                Image(systemName: "book.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 26, height: 34)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(.systemBackground))
    }

    // MARK: - Cụm điều khiển 2 tầng dưới đáy: Công tắc Bật/Tắt Tự dịch, Tự lưu, Tự cày & Lưu

    private var bottomComicControlDock: some View {
        VStack(spacing: 6) {
            // HÀNG 1: Tự dịch, Tự lưu, Nút chọn Chế độ 1 / Chế độ 2 & Nút Bắt đầu Cày & Lưu
            HStack(spacing: 5) {
                Button {
                    settings.autoTranslateOnScroll.toggle()
                    tabManager.syncAllJSConfigs()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: settings.autoTranslateOnScroll ? "bolt.fill" : "bolt.slash")
                            .font(.system(size: 10.5, weight: .bold))
                        Text(settings.autoTranslateOnScroll ? "Tự dịch: BẬT" : "Tự dịch: TẮT")
                            .font(.system(size: 11, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(settings.autoTranslateOnScroll ? Color.blue : Color(.secondarySystemBackground))
                    .foregroundColor(settings.autoTranslateOnScroll ? .white : .secondary)
                    .clipShape(Capsule())
                }

                Button {
                    settings.autoSaveTranslatedChapter.toggle()
                    viewModel.showToast(
                        settings.autoSaveTranslatedChapter
                            ? "💾 Đã BẬT Tự lưu: Dịch xong 100% ảnh trên trang sẽ tự động lưu vào Kho Offline!"
                            : "Đã TẮT Tự động lưu chương."
                    )
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: settings.autoSaveTranslatedChapter ? "externaldrive.fill.badge.checkmark" : "externaldrive")
                            .font(.system(size: 10.5, weight: .bold))
                        Text(settings.autoSaveTranslatedChapter ? "Tự lưu: BẬT" : "Tự lưu: TẮT")
                            .font(.system(size: 11, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(settings.autoSaveTranslatedChapter ? Color.green : Color(.secondarySystemBackground))
                    .foregroundColor(settings.autoSaveTranslatedChapter ? .white : .secondary)
                    .clipShape(Capsule())
                }

                if viewModel.isAutoPilotRunning {
                    // Đang chạy: Hiện rõ 2 nút Tạm dừng & Hủy
                    Button {
                        viewModel.pauseAutoPilot()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "pause.fill")
                                .font(.system(size: 10.5, weight: .bold))
                            Text("Tạm dừng")
                                .font(.system(size: 11, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .background(Color.orange)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                    }

                    Button {
                        viewModel.cancelAutoPilot()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .bold))
                            Text("Hủy")
                                .font(.system(size: 11, weight: .bold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.red)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                    }
                } else if viewModel.isAutoPilotPaused {
                    // Đang tạm dừng: Hiện rõ nút Tiếp tục đúng mốc % & nút Hủy
                    Button {
                        viewModel.resumeAutoPilot()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 10.5, weight: .bold))
                            Text("Tiếp (\(viewModel.pausedCheckpointPercent)%)")
                                .font(.system(size: 11, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .background(Color.indigo)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                    }

                    Button {
                        viewModel.cancelAutoPilot()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .bold))
                            Text("Hủy")
                                .font(.system(size: 11, weight: .bold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.red)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                    }
                } else {
                    // Chưa chạy: Nút Chọn Chế Độ 1 / Chế Độ 2 + Nút Bắt đầu Cày & Lưu
                    Menu {
                        Picker("Chọn chế độ web truyện", selection: Binding(
                            get: { settings.autoPilotMode },
                            set: { newMode in
                                settings.autoPilotMode = newMode
                                viewModel.showToast("✅ \(newMode.title): \(newMode.subtitle)")
                            }
                        )) {
                            ForEach(AutoPilotCrawlMode.allCases) { mode in
                                Label(mode.title, systemImage: mode.iconName)
                                    .tag(mode)
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: settings.autoPilotMode.iconName)
                                .font(.system(size: 10.5, weight: .bold))
                            Text(settings.autoPilotMode.shortBadge)
                                .font(.system(size: 11, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            settings.autoPilotMode == .scrollSinglePage
                                ? Color.indigo.opacity(0.15)
                                : Color.orange.opacity(0.18)
                        )
                        .foregroundColor(
                            settings.autoPilotMode == .scrollSinglePage
                                ? .indigo
                                : .orange
                        )
                        .clipShape(Capsule())
                    }

                    Button {
                        viewModel.startAutoPilot()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 10.5, weight: .bold))
                            Text("Cày & Lưu")
                                .font(.system(size: 11, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .background(Color.indigo)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                    }
                }
            }

            // HÀNG 2: Ngôn ngữ, Dịch Ảnh, Dịch Chữ Web (🌐 Web), Dịch lại, Font chữ Aa, Khiên chặn QC, Ẩn/Hiện chữ & Lưu ngay
            HStack(spacing: 5) {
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
                    HStack(spacing: 2) {
                        Text("\(settings.sourceLanguage.shortBadge)→VI")
                            .font(.system(size: 11, weight: .bold))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.14))
                    .foregroundColor(.accentColor)
                    .clipShape(Capsule())
                }

                Button {
                    viewModel.translateVisibleNow()
                } label: {
                    HStack(spacing: 3) {
                        if viewModel.pendingCount > 0 || translationCoordinator.activeJobsCount > 0 {
                            ProgressView()
                                .scaleEffect(0.65)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.caption2.weight(.bold))
                        }
                        Text(statusButtonTitle)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
                }
                .contextMenu {
                    Button {
                        viewModel.retranslateEntirePage()
                    } label: {
                        Label("Quét & Dịch lại toàn bộ ảnh truyện", systemImage: "arrow.triangle.2.circlepath")
                    }
                }

                // Nút Bật / Tắt Dịch toàn bộ chữ HTML trên Web (menu, tên truyện, mô tả, nút bấm) sang Tiếng Việt
                Button {
                    settings.translateWebTextEnabled.toggle()
                    tabManager.syncAllJSConfigs()
                    viewModel.showToast(
                        settings.translateWebTextEnabled
                            ? "🌐 Đã BẬT Dịch Chữ Web: Menu, tiêu đề, mô tả & nút bấm trên web sẽ tự dịch sang Tiếng Việt!"
                            : "Đã TẮT Dịch Chữ Web (trả giao diện web về chữ gốc)."
                    )
                } label: {
                    HStack(spacing: 3) {
                        if settings.translateWebTextEnabled && viewModel.isTranslatingWebText {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.62)
                        } else {
                            Image(systemName: "globe")
                                .font(.system(size: 11, weight: .bold))
                        }
                        Text(settings.translateWebTextEnabled ? "Web:VI" : "Web")
                            .font(.system(size: 11, weight: .bold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(settings.translateWebTextEnabled ? Color.teal : Color(.secondarySystemBackground))
                    .foregroundColor(settings.translateWebTextEnabled ? .white : .secondary)
                    .clipShape(Capsule())
                }
                .contextMenu {
                    Button {
                        settings.translateWebTextEnabled = true
                        viewModel.triggerWebTextTranslateNow()
                    } label: {
                        Label("Quét & Dịch lại chữ giao diện Web ngay", systemImage: "globe")
                    }

                    Button {
                        settings.translateWebTextEnabled.toggle()
                        tabManager.syncAllJSConfigs()
                    } label: {
                        Label(
                            settings.translateWebTextEnabled ? "Tắt Dịch chữ Web (xem chữ gốc)" : "Bật Dịch chữ Web sang Tiếng Việt",
                            systemImage: settings.translateWebTextEnabled ? "eye.slash" : "checkmark.circle"
                        )
                    }
                }

                Spacer(minLength: 0)

                Button {
                    viewModel.retranslateEntirePage()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 29, height: 29)
                        .background(Color(.secondarySystemBackground))
                        .foregroundColor(.primary)
                        .clipShape(Circle())
                }

                Button {
                    showFontSheet = true
                } label: {
                    Image(systemName: "textformat.size")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 29, height: 29)
                        .background(Color(.secondarySystemBackground))
                        .foregroundColor(.primary)
                        .clipShape(Circle())
                }

                Menu {
                    Toggle("Khóa nhảy trang & Chặn quảng cáo", isOn: Binding(
                        get: { settings.adBlockEnabled },
                        set: { newVal in
                            settings.adBlockEnabled = newVal
                            tabManager.refreshAllAdBlockers(enabled: newVal)
                            tabManager.syncAllJSConfigs()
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
                        .font(.system(size: 13.5, weight: .semibold))
                        .frame(width: 29, height: 29)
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

                Button {
                    viewModel.toggleOverlays()
                } label: {
                    Image(systemName: viewModel.overlaysVisible ? "eye.fill" : "eye.slash")
                        .font(.system(size: 13.5, weight: .semibold))
                        .frame(width: 29, height: 29)
                        .background(Color(.secondarySystemBackground))
                        .foregroundColor(viewModel.overlaysVisible ? .primary : .secondary)
                        .clipShape(Circle())
                }

                Menu {
                    Button {
                        Task { await viewModel.saveCurrentChapterToOfflineLibrary(isAutoTriggered: false) }
                    } label: {
                        Label("Lưu ngay trang hiện tại vào Kho Offline", systemImage: "square.and.arrow.down.fill")
                    }

                    Button {
                        settings.autoPilotMode = .scrollSinglePage
                        viewModel.startAutoPilot()
                    } label: {
                        Label("Chạy Chế độ 1: Kéo dọc dịch hết 100% trang này rồi Lưu", systemImage: "arrow.down.square.fill")
                    }

                    Button {
                        settings.autoPilotMode = .turnPages
                        viewModel.startAutoPilot()
                    } label: {
                        Label("Chạy Chế độ 2: Dịch xong → Lưu → Tự bấm sang trang mới", systemImage: "arrow.forward.square.fill")
                    }

                    Divider()

                    Picker("Giới hạn gom tối đa (Chế độ 2)", selection: $settings.autoPilotMaxPages) {
                        Text("Tối đa 50 ảnh/lần").tag(50)
                        Text("Tối đa 150 ảnh/lần").tag(150)
                        Text("Tối đa 300 ảnh/lần").tag(300)
                        Text("Tối đa 500 ảnh/lần").tag(500)
                    }
                } label: {
                    Image(systemName: "arrow.down.to.line.circle.fill")
                        .font(.system(size: 15.5, weight: .semibold))
                        .frame(width: 29, height: 29)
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

    private var pausedBannerText: String {
        if settings.autoPilotMode == .turnPages && viewModel.sessionTotalSavedPages > 0 {
            return "Tạm dừng ở \(viewModel.pausedCheckpointPercent)% • Đã lưu \(viewModel.sessionTotalSavedPages) trang"
        }
        return "Tạm dừng ở mốc \(viewModel.pausedCheckpointPercent)% (đã dịch \(viewModel.pausedDoneCount) ảnh)"
    }

    private var statusButtonTitle: String {
        let jobs = max(viewModel.pendingCount, translationCoordinator.activeJobsCount)
        if jobs > 0 {
            return "Dịch (\(jobs))"
        }
        if viewModel.translatedBubblesCount > 0 {
            return "Đã dịch \(viewModel.translatedCount)"
        }
        if viewModel.translatedCount > 0 {
            return "Quét khung"
        }
        return "Dịch"
    }
}

// MARK: - Màn hình Quản lý Đa Tab (Tự lưu bền vững URL & Vị trí cuộn cho tới khi bấm Đóng)

struct TabSwitcherSheetView: View {
    @ObservedObject var tabManager: BrowserTabManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        tabManager.openNewTab(urlString: nil, switchToNew: true)
                        dismiss()
                    } label: {
                        Label("Mở thêm Tab mới", systemImage: "plus.square.fill")
                            .font(.body.weight(.semibold))
                    }

                    Button {
                        tabManager.duplicateTab(tabManager.activeTabID)
                        dismiss()
                    } label: {
                        Label("Nhân đôi Tab đang đọc", systemImage: "doc.on.doc.fill")
                    }
                }

                Section {
                    ForEach(Array(tabManager.tabs.enumerated()), id: \.element.id) { idx, tab in
                        let isActive = (tab.id == tabManager.activeTabID)
                        HStack(spacing: 10) {
                            Button {
                                tabManager.selectTab(tab.id)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Text("\(idx + 1)")
                                        .font(.caption.weight(.heavy))
                                        .frame(width: 24, height: 24)
                                        .background(isActive ? Color.accentColor : Color(.secondarySystemBackground))
                                        .foregroundColor(isActive ? .white : .secondary)
                                        .clipShape(Circle())

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(tab.title.isEmpty ? "Tab mới" : tab.title)
                                                .font(.subheadline.weight(isActive ? .bold : .medium))
                                                .foregroundColor(.primary)
                                                .lineLimit(1)

                                            if isActive {
                                                Text("Đang xem")
                                                    .font(.system(size: 10, weight: .bold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.accentColor.opacity(0.16))
                                                    .foregroundColor(.accentColor)
                                                    .clipShape(Capsule())
                                            }
                                        }

                                        Text(subtitleText(for: tab))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer(minLength: 4)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)

                            Button {
                                tabManager.closeTab(tab.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 20))
                                    .foregroundColor(.secondary)
                                    .padding(.leading, 4)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 2)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                tabManager.closeTab(tab.id)
                            } label: {
                                Label("Đóng Tab", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text("Các Tab đang mở (\(tabManager.tabs.count))")
                } footer: {
                    Text("Mọi Tab đều được tự động lưu xuống bộ nhớ máy (cả link lẫn vị trí đoạn đang đọc). Dù bạn thoát App, hết RAM hay cài bản cập nhật IPA mới cũng không bao giờ bị mất trang trừ khi bạn bấm ✕ đóng Tab.")
                }

                if tabManager.tabs.count > 1 {
                    Section {
                        Button(role: .destructive) {
                            tabManager.closeAllOtherTabs(keeping: tabManager.activeTabID)
                        } label: {
                            Label("Đóng tất cả các Tab khác (chỉ giữ Tab đang xem)", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle("Quản lý Tab (\(tabManager.tabs.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        tabManager.openNewTab(urlString: nil, switchToNew: true)
                        dismiss()
                    } label: {
                        Image(systemName: "plus")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") { dismiss() }
                }
            }
        }
    }

    private func subtitleText(for tab: PersistedBrowserTab) -> String {
        let host = tab.shortHost.isEmpty ? tab.urlString : tab.shortHost
        if tab.scrollY > 40 {
            return "\(host) • Đã lưu vị trí cuộn"
        }
        return host
    }
}

// MARK: - Bảng quản lý Dấu trang Web Truyện (Hỗ trợ mở ở Tab hiện tại hoặc Tab mới)

struct BookmarksSheetView: View {
    @EnvironmentObject private var libraryStore: OfflineLibraryStore
    @Environment(\.dismiss) private var dismiss

    let currentTitle: String
    let currentURL: String
    let onSelectURL: (String) -> Void
    let onOpenInNewTab: (String) -> Void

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

                Section {
                    ForEach(libraryStore.bookmarks) { item in
                        HStack(spacing: 10) {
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
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)

                            Button {
                                onOpenInNewTab(item.urlString)
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "plus.square.on.square")
                                        .font(.caption.weight(.bold))
                                    Text("Tab mới")
                                        .font(.caption2.weight(.bold))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.accentColor.opacity(0.14))
                                .foregroundColor(.accentColor)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .onDelete(perform: libraryStore.deleteBookmarks)
                } header: {
                    Text("Danh sách Web Truyện đã lưu")
                } footer: {
                    Text("Chạm vào tên web để mở ngay tại Tab hiện tại, hoặc bấm '+ Tab mới' để mở song song sang Tab khác.")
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
    @ObservedObject var tabManager: BrowserTabManager
    @EnvironmentObject private var settings: AppSettingsStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Picker("Font chữ Tiếng Việt", selection: Binding(
                    get: { settings.fontStyle },
                    set: {
                        settings.fontStyle = $0
                        tabManager.syncAllJSConfigs()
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
