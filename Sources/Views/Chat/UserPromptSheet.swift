import SwiftUI

struct UserPromptSheet: View {
    let prompt: PendingUserPrompt
    let theme: AppThemePalette
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var inputText: String = ""
    @FocusState private var isFocused: Bool

    private var trimmedInput: String {
        inputText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.background.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        // 问题区：直接排版在背景上，不加卡片底色和边框，避免与下方可点击选项混淆
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: prompt.isSecret ? "key.fill" : "sparkles")
                                    .font(.system(size: 12, weight: .semibold))
                                Text(prompt.isSecret ? "需要安全输入" : "AI 提问")
                                    .font(.system(size: 12, weight: .semibold))

                                Spacer(minLength: 8)

                                if let deadline = prompt.deadline {
                                    TimelineView(.periodic(from: .now, by: 1.0)) { context in
                                        let remaining = max(0, Int(ceil(deadline.timeIntervalSince(context.date))))
                                        Text("\(remaining)s 后由 AI 决定")
                                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundColor(remaining <= 5 ? .orange : theme.secondaryText)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(
                                                (remaining <= 5 ? Color.orange : theme.mutedText).opacity(0.14)
                                            )
                                            .clipShape(Capsule())
                                    }
                                }
                            }
                            .foregroundColor(theme.accent)

                            Text(prompt.question)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(theme.primaryText)
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)

                            if prompt.isSecret {
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: "lock.shield")
                                        .font(.system(size: 12))
                                        .padding(.top, 1)
                                    Text("内容将在聊天记录中脱敏隐藏，但会发送给当前对话所使用的 AI 模型。")
                                        .font(.system(size: 11.5))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .foregroundColor(theme.secondaryText)
                                .padding(.top, 2)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 2)
                        .padding(.top, 2)

                        Divider()
                            .overlay(theme.border.opacity(0.6))

                        if !prompt.options.isEmpty && !prompt.isSecret {
                            VStack(alignment: .leading, spacing: 9) {
                                Text("请选择一项")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(theme.secondaryText)
                                    .padding(.horizontal, 2)

                                ForEach(Array(prompt.options.enumerated()), id: \.offset) { index, option in
                                    Button {
                                        onSubmit(option)
                                    } label: {
                                        HStack(spacing: 10) {
                                            Text("\(index + 1)")
                                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                                .foregroundColor(theme.accent)
                                                .frame(width: 24, height: 24)
                                                .background(theme.accent.opacity(0.12))
                                                .clipShape(Circle())

                                            Text(option)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundColor(theme.primaryText)
                                                .multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)

                                            Spacer(minLength: 4)

                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(theme.accent.opacity(0.85))
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 12)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(theme.cardBackground)
                                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                                .stroke(theme.accent.opacity(0.35), lineWidth: 1)
                                        )
                                        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if prompt.allowCustomInput || prompt.options.isEmpty {
                            VStack(alignment: .leading, spacing: 9) {
                                if !prompt.options.isEmpty && !prompt.isSecret {
                                    Text("或自行输入答复")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(theme.secondaryText)
                                        .padding(.horizontal, 2)
                                        .padding(.top, 2)
                                }

                                if prompt.isSecret {
                                    SecureField(prompt.placeholder, text: $inputText)
                                        .focused($isFocused)
                                        .font(.system(size: 14))
                                        .foregroundColor(theme.primaryText)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled(true)
                                        .padding(12)
                                        .background(theme.elevatedBackground)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(isFocused ? theme.accent : theme.border.opacity(0.6), lineWidth: 1)
                                        )
                                } else {
                                    TextField(prompt.placeholder, text: $inputText, axis: .vertical)
                                        .lineLimit(1...5)
                                        .focused($isFocused)
                                        .font(.system(size: 14))
                                        .foregroundColor(theme.primaryText)
                                        .padding(12)
                                        .background(theme.elevatedBackground)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(isFocused ? theme.accent : theme.border.opacity(0.6), lineWidth: 1)
                                        )
                                }

                                Button {
                                    guard !trimmedInput.isEmpty else { return }
                                    onSubmit(trimmedInput)
                                } label: {
                                    Text("提交并继续")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.white)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                        .background(trimmedInput.isEmpty ? theme.mutedText : theme.accent)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(trimmedInput.isEmpty)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle(prompt.isSecret ? "安全输入" : "等待你的选择")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onCancel() }
                }
            }
        }
        .presentationDetents([.fraction(0.75), .large])
        .interactiveDismissDisabled(true)
        .onAppear {
            if prompt.options.isEmpty || prompt.isSecret {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    isFocused = true
                }
            }
        }
    }
}
