import Foundation

extension ServerCoordinator {
    public func refreshLaunchAtLogin() {
        launchAtLoginTask.replace { [weak self] in
            guard let self else {
                return
            }
            let status = await self.port.launchAtLoginStatus()
            if Task.isCancelled {
                return
            }
            self.apply(.launchAtLoginUpdated(status))
        }
    }

    public func setLaunchAtLogin(enabled: Bool) {
        launchAtLoginTask.replace { [weak self] in
            guard let self else {
                return
            }
            do {
                let updated = try await self.port.setLaunchAtLogin(enabled: enabled)
                self.apply(.launchAtLoginUpdated(updated))
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not update launch at login."
                )
                self.apply(.launchAtLoginFailed(error: diagnostic))
            }
        }
    }

    public func copyCompanionDiagnostic() {
        Task { [weak self] in
            guard let self else {
                return
            }
            var secrets: [String] = []
            if let pairingLink = self.pairingLink {
                secrets.append(pairingLink)
            }
            if let storedToken = try? await self.port.readToken() {
                secrets.append(storedToken)
            }
            let report = ServerSelectors.diagnosticReport(
                for: self.state,
                redactedSecrets: secrets
            )
            await self.port.copyToPasteboard(report)
        }
    }

    public func copyDiagnostic(_ report: String) {
        Task { [weak self] in
            guard let self else {
                return
            }
            await self.port.copyToPasteboard(report)
        }
    }

    public func openCloudFolder() {
        Task { [weak self] in
            guard let self else {
                return
            }
            do {
                try await self.port.openCloudFolder()
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not open REED iCloud folder."
                )
                self.apply(.noticeFailed(error: diagnostic, retryAction: .openCloudFolder))
            }
        }
    }

    public func openServerLogs() {
        Task { [weak self] in
            guard let self else {
                return
            }
            do {
                try await self.port.openServerLogs()
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not open server logs."
                )
                self.apply(.noticeFailed(error: diagnostic, retryAction: .openServerLogs))
            }
        }
    }

    public func retryUtilityAction(_ retryAction: UtilityRetryAction) {
        switch retryAction {
        case .copyAddress:
            copyServerAddress()
        case .copyToken:
            copyToken()
        case .openCloudFolder:
            openCloudFolder()
        case .openServerLogs:
            openServerLogs()
        }
    }

    public func dismissNotice() {
        noticeDismissTask.cancel()
        apply(.noticeDismissed(id: nil))
    }

    public func quitAndStopServer(completion: @escaping @MainActor () -> Void) {
        stopAllTasks()
        Task { [weak self] in
            if let self {
                try? await self.port.stopServer()
            }
            completion()
        }
    }

    public func installNarration() {
        guard !isInstallingNarration else {
            return
        }
        isInstallingNarration = true
        Task { [weak self] in
            guard let self else {
                return
            }
            defer {
                self.isInstallingNarration = false
            }
            do {
                try await self.port.installNarration()
                self.showInfoNotice("Audio narration installed")
                self.refresh()
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not install audio narration."
                )
                self.apply(.noticeFailed(error: diagnostic, retryAction: .openServerLogs))
            }
        }
    }
}
