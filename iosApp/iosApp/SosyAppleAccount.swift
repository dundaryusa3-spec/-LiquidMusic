import AuthenticationServices
import LayaKit
import Security
import SwiftUI
import UIKit

final class SosyAppleAccountBridge: NSObject, SosyAppleAccountNative {
    override init() {
        super.init()
        SosyAppleAccountSheet.verifyCredential { status in
            SosyAppleAccount.shared.updateSignedIn(value: status)
        }
    }

    func open() {
        DispatchQueue.main.async {
            guard let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .filter({ $0.activationState == .foregroundActive })
                .compactMap({ $0.windows.first(where: \.isKeyWindow) }).first,
                var controller = window.rootViewController else { return }
            while let presented = controller.presentedViewController { controller = presented }
            let sheet = UIHostingController(rootView: SosyAppleAccountSheet())
            controller.present(sheet, animated: true)
        }
    }
}

private struct SosyAppleAccountSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var signedIn = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if signedIn {
                        Text("Signed in with Apple")
                        Button("Sign out", role: .destructive) {
                            SecItemDelete(Self.query as CFDictionary)
                            update(false)
                        }
                    } else {
                        SignInWithAppleButton(.signIn) { _ in
                            error = nil
                        } onCompletion: { result in
                            switch result {
                            case .success(let authorization):
                                guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else { return }
                                SecItemDelete(Self.query as CFDictionary)
                                var item = Self.query
                                item[kSecValueData as String] = Data(credential.user.utf8)
                                item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                                if SecItemAdd(item as CFDictionary, nil) == errSecSuccess {
                                    update(true)
                                } else {
                                    error = "Sosy could not save the Apple account on this device."
                                }
                            case .failure(let failure):
                                if (failure as? ASAuthorizationError)?.code != .canceled {
                                    error = "Apple sign-in could not finish. Check that your signed Sosy app supports Sign in with Apple."
                                }
                            }
                        }
                        .signInWithAppleButtonStyle(.black)
                        .frame(height: 45)
                    }
                    if let error { Text(error).foregroundStyle(.secondary) }
                } footer: {
                    Text("This Apple account is for your Sosy profile on this device. Music providers keep their own accounts.")
                }
            }
            .navigationTitle("Sosy Account")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { Self.verifyCredential { update($0) } }
        }
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.sosy.music.apple-account",
         kSecAttrAccount as String: "apple-user"]
    }

    fileprivate static func verifyCredential(_ completion: @escaping (Bool) -> Void) {
        var request = Self.query
        request[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data, let id = String(data: data, encoding: .utf8) else {
            completion(false)
            return
        }
        ASAuthorizationAppleIDProvider().getCredentialState(forUserID: id) { state, _ in
            DispatchQueue.main.async {
                if state == .revoked || state == .notFound { SecItemDelete(Self.query as CFDictionary) }
                completion(state == .authorized)
            }
        }
    }

    private func update(_ value: Bool) {
        signedIn = value
        SosyAppleAccount.shared.updateSignedIn(value: value)
    }
}
