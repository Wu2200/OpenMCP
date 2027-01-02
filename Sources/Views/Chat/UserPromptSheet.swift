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
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: prompt.isSecret ? "key.fill" : "questionmark.bubble.fill")
                                .font(.system(size: 18))
                                .foregroundColor(theme.accent)
                                .padding(.top, 2)

                            Text(prompt.question)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(theme.primaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(theme.border, lineWidth: 1)
                        )

                        if prompt.isSecret {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.shield")
                                    .font(.system(size: 12))
                                Text("内容将在聊天记录中脱敏隐藏，但会发送给当前对话所使用的 AI 模型。")
                                    .font(.system(size: 11.5))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .foregroundColor(theme.secondaryText)
                            .padding(.horizontal, 4)
                        }

                        if !prompt.options.isEmpty && !prompt.isSecret {
                            VStack(spacing: 8) {
                                ForEach(prompt.options, id: \.self) { option in
                                    Button {
                                        onSubmit(option)
                                    } label: {
                                        HStack {
                                            Text(option)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundColor(theme.primaryText)
                                                .multilineTextAlignment(.leading)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(theme.accent)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 12)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(theme.cardBackground)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(theme.accent.opacity(0.35), lineWidth: 1)
                                        )
                                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if prompt.allowCustomInput || prompt.options.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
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
                                        .padding(.vertical, 11)
                                        .background(trimmedInput.isEmpty ? theme.mutedText : theme.accent)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(trimmedInput.isEmpty)
                            }
                        }
                    }
                    .padding(16)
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
        .presentationDetents([.medium, .large])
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
