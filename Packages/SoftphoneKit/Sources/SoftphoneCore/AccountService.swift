import Foundation

/// Enrollment, sign-out and the server check that notices a revoked device.
public enum EnrollError: Error, LocalizedError {
    case couldNotStoreSecrets
    public var errorDescription: String? { "This device could not store the account securely. Nothing was added; try again." }
}

@MainActor
public final class AccountService {
    public let store: AccountStore
    public let secrets: SecretStore
    let api: APIClient
    let platform: Platform
    let deviceName: String?

    /// Called after an account is added, removed or changed, so the SIP engine can follow.
    public var onAccountsChanged: (() -> Void)?
    /// Called when the server no longer accepts an account's token (revoked by an admin).
    public var onRevoked: ((SoftphoneAccount) -> Void)?

    public init(store: AccountStore, secrets: SecretStore, api: APIClient = APIClient(), platform: Platform, deviceName: String?) {
        self.store = store
        self.secrets = secrets
        self.api = api
        self.platform = platform
        self.deviceName = deviceName
    }

    /// Redeems a one-time code. Enrolling an extension that is already on this device replaces it.
    @discardableResult
    public func enroll(_ code: EnrollmentCode) async throws -> SoftphoneAccount {
        let result = try await api.enroll(code, platform: platform, deviceName: deviceName)
        let account = SoftphoneAccount(
            id: result.device_uuid, server: code.server, domain: result.sip.domain, extension: result.account.extension,
            displayName: result.account.display_name ?? result.account.extension,
            sipUsername: result.sip.username, transport: result.sip.transport,
            gatewayHost: result.gateway.host, gatewayPort: result.gateway.port)
        do {
            try secrets.save(AccountSecrets(sipPassword: result.sip.password, accountToken: result.account_token), for: account.id)
        } catch {
            // Without its secrets the account is useless here: release the new device on the server.
            secrets.delete(accountID: account.id)
            try? await api.signOut(server: code.server, token: result.account_token)
            throw EnrollError.couldNotStoreSecrets
        }

        let replaced = store.accounts.filter { $0.aor == account.aor && $0.id != account.id }
        store.add(account)
        if store.lastUsedAccountID == nil { store.lastUsedAccountID = account.id }
        for old in replaced { await signOut(old) }
        onAccountsChanged?()
        return account
    }

    /// Signs out on the server, then removes the account here. Returns false if the server could not be
    /// reached: the account is removed here anyway, and the admin can revoke it from the server.
    @discardableResult
    public func signOut(_ account: SoftphoneAccount) async -> Bool {
        var reached = true
        if let token = secrets.secrets(for: account.id)?.accountToken {
            do { try await api.signOut(server: account.server, token: token) } catch { reached = false }
        }
        removeLocally(account)
        return reached
    }

    /// Asks the server about every account; removes those it no longer accepts. Network errors change nothing.
    public func checkAccounts() async {
        for account in store.accounts {
            guard let token = secrets.secrets(for: account.id)?.accountToken else { continue }
            do {
                let info = try await api.account(server: account.server, token: token)
                if info.display_name != account.displayName, var current = store.account(id: account.id) {
                    current.displayName = info.display_name
                    store.update(current)
                }
            } catch APIClient.APIError.unauthorized {
                guard store.account(id: account.id) != nil else { continue }
                removeLocally(account)
                onRevoked?(account)
            } catch {
                continue
            }
        }
    }

    public func rename(_ account: SoftphoneAccount, to label: String) {
        guard var current = store.account(id: account.id) else { return }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        current.label = trimmed.isEmpty ? SoftphoneAccount.defaultLabel(extension: current.extension, domain: current.domain) : String(trimmed.prefix(40))
        store.update(current)
        onAccountsChanged?()
    }

    private func removeLocally(_ account: SoftphoneAccount) {
        store.remove(id: account.id)
        secrets.delete(accountID: account.id)
        onAccountsChanged?()
    }
}
