import SwiftUI

struct MCPServersView: View {
    @EnvironmentObject var storage: DataStorage
    @State private var showingAddSheet: Bool = false
    @State private var serverToEdit: MCPServer? = nil
    @State private var selectedServerForDetail: MCPServer? = nil
    @State private var deletingServer: MCPServer? = nil
    @State private var isReordering: Bool = false
    @State private var isRefreshingAll: Bool = false
    @State private var refreshingServerId: String? = nil

    private static let syncRelativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter
    }()

    private var theme: AppThemePalette {
        storage.settings.currentTheme
    }

    private var enabledServerCount: Int {
        storage.servers.filter { $0.isEnabled }.count
    }

    private var totalToolCount: Int {
        storage.servers.reduce(0) { $0 + $1.tools.count }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.background
                    .ignoresSafeArea()

                List {
                    Section {
                        if isReordering {
                            reorderHintBanner
                                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        } else {
                            overviewDashboardCard
                                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    }
                    .listSectionSeparator(.hidden)

                    if storage.servers.isEmpty {
                        Section {
                            emptyServersCard
                                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 28, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                        .listSectionSeparator(.hidden)
                    } else {
                        Section {
                            ForEach(storage.servers) { server in
                                Group {
                                    if isReordering {
                                        compactServerReorderRow(for: server)
                                    } else {
                                        serverCard(for: server)
                                    }
                                }
                                .listRowInsets(EdgeInsets(top: isReordering ? 5 : 7, leading: 16, bottom: isReordering ? 5 : 7, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .deleteDisabled(true)
                            }
                            .onMove(perform: moveServers)
                        }
                        .listSectionSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(theme.background)
                .environment(\.editMode, .constant(isReordering ? .active : .inactive))
            }
            .navigationTitle("MCP 工具中心")
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationDestination(isPresented: Binding(
                get: { selectedServerForDetail != nil },
                set: { if !$0 { selectedServerForDetail = nil } }
            )) {
                if let server = selectedServerForDetail {
                    MCPToolDetailView(server: server)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if storage.servers.count > 1 && !isReordering {
                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isReordering = true
                            }
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up.arrow.down")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("排序")
                                    .font(.system(size: 14, weight: .medium))
                            }
                            .foregroundColor(theme.accent)
                        }
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    if isReordering {
                        Button("完成") {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isReordering = false
                            }
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(theme.accent)
                    } else {
                        Button(action: {
                            serverToEdit = nil
                            showingAddSheet = true
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 13, weight: .bold))
                                Text("添加服务")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(theme.accent)
                            .clipShape(Capsule())
                        }
                    }
                }
            }
            .onChange(of: storage.servers.count) { count in
                if count <= 1 && isReordering {
                    isReordering = false
                }
            }
            .sheet(isPresented: $showingAddSheet) {
                AddMCPServerView(server: nil)
            }
            .sheet(item: $serverToEdit) { s in
                AddMCPServerView(server: s)
            }
            .alert("确认删除服务？", isPresented: Binding(
                get: { deletingServer != nil },
                set: { if !$0 { deletingServer = nil } }
            )) {
                Button("取消", role: .cancel) {
                    deletingServer = nil
                }
                Button("删除", role: .destructive) {
                    guard let target = deletingServer else { return }
                    deletingServer = nil
                    storage.deleteServer(id: target.id)
                }
            } message: {
                Text("将删除「\(deletingServer?.name ?? "")」及其已同步的 \(deletingServer?.tools.count ?? 0) 个工具配置。")
            }
        }
    }

    private var reorderHintBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(theme.accent)
            Text("按住右侧把手上下拖动调整顺序，松手后自动保存")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(theme.secondaryText)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }

    private func compactServerReorderRow(for server: MCPServer) -> some View {
        let enabledTools = server.tools.filter { $0.isEnabled }.count

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(server.isEnabled ? theme.accent.opacity(0.14) : theme.elevatedBackground)
                    .frame(width: 36, height: 36)
                Image(systemName: "cube.box.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(server.isEnabled ? theme.accent : theme.mutedText)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(server.name)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(theme.primaryText)
                        .lineLimit(1)

                    Text(server.isEnabled ? "已启用" : "已停用")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(server.isEnabled ? theme.accent : theme.mutedText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(server.isEnabled ? theme.accent.opacity(0.12) : theme.elevatedBackground)
                        .clipShape(Capsule())
                        .fixedSize()
                }

                Text(serverCapabilitySummary(for: server, enabledTools: enabledTools))
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }

    private var overviewDashboardCard: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                metricBox(title: "已配置服务", value: "\(storage.servers.count)", icon: "server.rack")
                metricBox(title: "启用中服务", value: "\(enabledServerCount)", icon: "bolt.horizontal.circle.fill")
                metricBox(title: "已发现工具", value: "\(totalToolCount)", icon: "wrench.and.screwdriver.fill")
            }

            if !storage.servers.isEmpty {
                Button(action: refreshAllServers) {
                    HStack(spacing: 6) {
                        if isRefreshingAll {
                            ProgressView()
                                .scaleEffect(0.8)
                                .tint(theme.accent)
                            Text("正在同步所有 MCP 服务工具...")
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("一键同步全部服务工具")
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(theme.accent.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isRefreshingAll)
            }
        }
        .padding(16)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }

    private func metricBox(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.accent)
                Spacer()
            }
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(theme.primaryText)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(theme.secondaryText)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.elevatedBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var emptyServersCard: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(theme.elevatedBackground)
                    .frame(width: 64, height: 64)
                Image(systemName: "cpu")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundColor(theme.mutedText)
            }
            Text("尚未配置 MCP 服务")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(theme.primaryText)
            Text("支持接入基于 HTTP / JSON-RPC 或 SSE 协议的远程 MCP 工具服务，赋予 AI 实时检索与执行能力。")
                .font(.system(size: 13))
                .foregroundColor(theme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)

            Button(action: {
                serverToEdit = nil
                showingAddSheet = true
            }) {
                Text("立即添加第一个服务")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(theme.accent)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }

    private func serverCard(for server: MCPServer) -> some View {
        let enabledTools = server.tools.filter { $0.isEnabled }.count

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(server.isEnabled ? theme.accent.opacity(0.14) : theme.elevatedBackground)
                        .frame(width: 42, height: 42)
                    Image(systemName: "Cube.box.fill".lowercased())
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(server.isEnabled ? theme.accent : theme.mutedText)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(server.name)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(theme.primaryText)
                            .lineLimit(1)

                        Text(server.isEnabled ? "已启用" : "已停用")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(server.isEnabled ? theme.accent : theme.mutedText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(server.isEnabled ? theme.accent.opacity(0.12) : theme.elevatedBackground)
                            .clipShape(Capsule())
                            .fixedSize()
                    }

                    Text(server.url)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { server.isEnabled },
                    set: { newVal in
                        var updated = server
                        updated.isEnabled = newVal
                        storage.addOrUpdateServer(updated)
                        if newVal {
                            Task { @MainActor in
                                _ = await MCPToolSyncManager.shared.syncServer(id: updated.id, force: false)
                            }
                        }
                    }
                ))
                .labelsHidden()
                .tint(theme.accent)
            }

            Divider()
                .overlay(theme.border)

            Button {
                selectedServerForDetail = server
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(theme.accent)

                    Text(serverCapabilitySummary(for: server, enabledTools: enabledTools))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(theme.accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(theme.accent.opacity(0.75))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity)
                .background(theme.accent.opacity(0.11))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                if let lastChecked = server.lastChecked {
                    HStack(spacing: 4) {
                        Image(systemName: "clock")
                            .font(.system(size: 11))
                        Text(formattedSyncTime(lastChecked))
                            .font(.system(size: 11.5))
                    }
                    .foregroundColor(theme.mutedText)
                    .lineLimit(1)
                } else {
                    Text("尚未同步")
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.mutedText)
                }

                Spacer(minLength: 8)

                Button(action: { refreshSingleServer(server) }) {
                    Group {
                        if refreshingServerId == server.id {
                            ProgressView()
                                .scaleEffect(0.75)
                                .tint(theme.accent)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(theme.secondaryText)
                        }
                    }
                    .frame(width: 32, height: 32)
                    .background(theme.elevatedBackground)
                    .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("同步服务")

                Button(action: { serverToEdit = server }) {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(theme.secondaryText)
                        .frame(width: 32, height: 32)
                        .background(theme.elevatedBackground)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("编辑服务")

                Button(action: {
                    withTransaction(Transaction(animation: nil)) {
                        deletingServer = server
                    }
                }) {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.red.opacity(0.85))
                        .frame(width: 32, height: 32)
                        .background(Color.red.opacity(0.1))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除服务")
            }
        }
        .padding(16)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }

    private func serverCapabilitySummary(for server: MCPServer, enabledTools: Int) -> String {
        guard !server.resources.isEmpty || !server.prompts.isEmpty else {
            return "管理 \(enabledTools)/\(server.tools.count) 个工具"
        }
        var parts = ["工具 \(enabledTools)/\(server.tools.count)"]
        if !server.resources.isEmpty {
            parts.append("资源 \(server.resources.count)")
        }
        if !server.prompts.isEmpty {
            parts.append("模板 \(server.prompts.count)")
        }
        return parts.joined(separator: " · ")
    }

    private func formattedSyncTime(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 60 {
            return "刚刚同步"
        }
        return "同步于 \(Self.syncRelativeFormatter.localizedString(for: date, relativeTo: Date()))"
    }

    private func refreshSingleServer(_ server: MCPServer) {
        refreshingServerId = server.id
        Task {
            _ = await MCPToolSyncManager.shared.syncServer(id: server.id, force: true)
            await MainActor.run {
                refreshingServerId = nil
            }
        }
    }

    private func moveServers(from source: IndexSet, to destination: Int) {
        storage.moveServers(fromOffsets: source, toOffset: destination)
    }

    private func refreshAllServers() {
        isRefreshingAll = true
        Task {
            await MCPToolSyncManager.shared.syncStaleServersIfNeeded(force: true)
            await MainActor.run {
                isRefreshingAll = false
            }
        }
    }
}
