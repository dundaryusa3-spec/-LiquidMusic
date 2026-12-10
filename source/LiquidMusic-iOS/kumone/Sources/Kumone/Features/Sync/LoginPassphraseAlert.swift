import SwiftUI

enum LoginPassphraseMode {
    /// A new passphrase for the folder; replaces any earlier one.
    case create
    /// The folder's existing passphrase, entered once per device.
    case unlock
}

private struct LoginPassphraseAlert: ViewModifier {
    @Binding var mode: LoginPassphraseMode?
    let onSubmit: (LoginPassphraseMode, String, String) -> Void
    @State private var passphrase = ""
    @State private var confirmation = ""

    func body(content: Content) -> some View {
        content.alert(
            mode == .create ? "设置同步密码" : "输入同步密码",
            isPresented: Binding(get: { mode != nil }, set: { if !$0 { mode = nil } }),
            presenting: mode
        ) { mode in
            SecureField("同步密码", text: $passphrase)
            if mode == .create { SecureField("再次输入", text: $confirmation) }
            Button("Cancel", role: .cancel) { clear() }
            Button(mode == .create ? "保存" : "解锁") {
                let entered = (passphrase, confirmation)
                clear()
                onSubmit(mode, entered.0, entered.1)
            }
        } message: { mode in
            switch mode {
            case .create: Text("Sign-in details are encrypted with this password. Other devices need the same password to sign in.")
            case .unlock: Text("Enter the sync password you set on another device.")
            }
        }
    }

    private func clear() {
        passphrase = ""
        confirmation = ""
    }
}

extension View {
    func loginPassphraseAlert(
        mode: Binding<LoginPassphraseMode?>, onSubmit: @escaping (LoginPassphraseMode, String, String) -> Void
    ) -> some View {
        modifier(LoginPassphraseAlert(mode: mode, onSubmit: onSubmit))
    }
}
