import SwiftUI

public struct PasswordPromptSheet: View {
    public let title: String
    public let subtitle: String
    public let isRetry: Bool
    public let showSessionReuseOption: Bool
    public let onSubmit: @MainActor (String, Bool) async throws -> Void
    public let onSkip: (() -> Void)?
    public let onCancel: () -> Void

    @State private var password: String = ""
    @State private var revealPassword: Bool = false
    @State private var rememberForSession: Bool
    @State private var shakeTravel: CGFloat = 0
    @State private var lockBounce = 0
    @State private var submission: Task<Void, Never>?
    @State private var isCancelling = false
    @State private var rejectedPassword = false
    @State private var verificationError: String?
    @FocusState private var isFocused: Bool

    private var showsRetry: Bool { isRetry || rejectedPassword }

    public init(
        title: String,
        subtitle: String,
        isRetry: Bool = false,
        showSessionReuseOption: Bool = false,
        rememberForSessionByDefault: Bool = true,
        onSubmit: @escaping @MainActor (String, Bool) async throws -> Void,
        onSkip: (() -> Void)? = nil,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.isRetry = isRetry
        self.showSessionReuseOption = showSessionReuseOption
        self._rememberForSession = State(initialValue: rememberForSessionByDefault)
        self.onSubmit = onSubmit
        self.onSkip = onSkip
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill((showsRetry ? Color.red : Color.accentColor).gradient.opacity(0.16))
                        .frame(width: 42, height: 42)
                    Image(systemName: "lock.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle((showsRetry ? Color.red : Color.accentColor).gradient)
                        .symbolEffect(.bounce, value: lockBounce)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let message = verificationError ?? (showsRetry && submission == nil
                ? L10n.s("密码验证未通过，请检查大小写后重试。") : nil) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.22), lineWidth: 0.5)
                )
            }

            HStack(spacing: 8) {
                Group {
                    if revealPassword {
                        TextField(L10n.s("请输入密码"), text: $password)
                    } else {
                        SecureField(L10n.s("请输入密码"), text: $password)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit {
                    submitIfValid()
                }
                .modifier(PZShakeEffect(travel: shakeTravel))

                Button {
                    revealPassword.toggle()
                    isFocused = true
                } label: {
                    Image(systemName: revealPassword ? "eye.slash" : "eye")
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 24, height: 22)
                        .pzHoverHighlight()
                }
                .buttonStyle(.pzPressable)
                .accessibilityLabel(revealPassword ? L10n.s("隐藏密码") : L10n.s("显示密码"))
                .help(revealPassword ? L10n.s("隐藏密码") : L10n.s("显示密码"))
            }
            .disabled(submission != nil)

            if showSessionReuseOption {
                Toggle(L10n.s("本次批量任务会话内复用此密码（不持久化保存）"), isOn: $rememberForSession)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                Text(L10n.s("ParcelZip 不保存密码本，密码仅在当前打开会话的内存中临时使用。"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }

            HStack {
                if submission != nil {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.s("正在验证密码…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                if let onSkip {
                    Button(L10n.s("跳过此包")) {
                        onSkip()
                    }
                    .buttonStyle(.bordered)
                    .disabled(submission != nil)
                }
                Spacer()
                Button(onSkip != nil ? L10n.s("取消全部") : L10n.s("取消"), role: .cancel) {
                    cancel()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isCancelling)

                Button(L10n.s("确定")) {
                    submitIfValid()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(password.isEmpty || submission != nil || isCancelling)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            isFocused = true
            lockBounce += 1
            if isRetry { shakePasswordField() }
        }
        .onExitCommand(perform: cancel)
        .interactiveDismissDisabled(submission != nil)
        .onDisappear { submission?.cancel() }
    }

    private func cancel() {
        guard !isCancelling else { return }
        isCancelling = true
        if let submission {
            submission.cancel()
            Task { @MainActor in
                await submission.value
                onCancel()
            }
        } else {
            onCancel()
        }
    }

    private func submitIfValid() {
        guard !password.isEmpty, submission == nil, !isCancelling else { return }
        let entered = password
        let reuse = rememberForSession
        password = ""
        revealPassword = false
        rejectedPassword = false
        verificationError = nil
        submission = Task { @MainActor in
            do {
                try await onSubmit(entered, reuse)
                submission = nil
            } catch ArchiveEngineError.passwordRequired, ArchiveEngineError.wrongPassword {
                submission = nil
                guard !Task.isCancelled else { return }
                rejectedPassword = true
                Task { @MainActor in isFocused = true }
                shakePasswordField()
            } catch is CancellationError {
                submission = nil
                return
            } catch {
                submission = nil
                guard !Task.isCancelled else { return }
                verificationError = error.localizedDescription
                Task { @MainActor in isFocused = true }
            }
        }
    }

    private func shakePasswordField() {
        guard !PZMotion.reduceMotion else { return }
        shakeTravel = 0
        withAnimation(.linear(duration: 0.42).delay(0.18)) {
            shakeTravel = 1
        }
    }
}
