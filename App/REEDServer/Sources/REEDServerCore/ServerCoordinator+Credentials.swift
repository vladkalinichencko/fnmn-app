import Foundation
import struct REEDCore.UserFacingIssue

extension ServerCoordinator {
    public func copyServerAddress() {
        guard let address = ServerSelectors.preferredAddress(for: state) else {
            let diagnostic = UserFacingIssue(
                code: "address_unavailable",
                summary: "Server address is not available yet.",
                detail: "No server snapshot has been loaded yet."
            )
            apply(.noticeFailed(error: diagnostic, retryAction: .copyAddress))
            return
        }
        Task { [weak self] in
            guard let self else {
                return
            }
            await self.port.copyToPasteboard(address)
        }
    }

    public func copyToken() {
        Task { [weak self] in
            guard let self else {
                return
            }
            do {
                let token = try await self.port.ensureToken()
                await self.port.copyToPasteboard(token)
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not read server token from Keychain."
                )
                self.apply(.noticeFailed(error: diagnostic, retryAction: .copyToken))
            }
        }
    }

    public func revealToken() {
        let requestID = makeID()
        apply(.revealTokenRequested(requestID: requestID))
        guard case let .loadingReveal(activeID) = state.credentialPhase, activeID == requestID else {
            return
        }
        revealTokenTask.replace { [weak self] in
            guard let self else {
                return
            }
            do {
                let token = try await self.port.ensureToken()
                if Task.isCancelled {
                    return
                }
                self.apply(.revealTokenSucceeded(requestID: requestID, token: token))
            } catch is CancellationError {
                return
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not read server token from Keychain."
                )
                self.apply(.revealTokenFailed(requestID: requestID, error: diagnostic))
            }
        }
    }

    public func hideToken() {
        revealTokenTask.cancel()
        apply(.tokenHidden)
    }

    public func toggleTokenVisibility() {
        if state.credentialPhase.isRevealed {
            hideToken()
        } else {
            revealToken()
        }
    }

    public func requestTokenRotation() {
        revealTokenTask.cancel()
        apply(.tokenRotationRequested)
    }

    public func cancelTokenRotation() {
        apply(.tokenRotationCancelled)
    }

    public func confirmTokenRotation() {
        let requestID = makeID()
        let wasServerRunning: Bool
        switch state.serverPhase {
        case .running:
            wasServerRunning = true
        case let .refreshing(_, previous):
            wasServerRunning = previous?.isLocalHealthy == true
        case .idle, .offline, .changing, .failed:
            wasServerRunning = false
        }
        apply(.tokenRotationConfirmed(requestID: requestID))
        guard case let .rotating(activeID, _) = state.credentialPhase, activeID == requestID else {
            return
        }
        rotateTokenTask.replace { [weak self] in
            guard let self else {
                return
            }
            do {
                _ = try await self.port.rotateToken()
                self.pairingLink = nil
                self.apply(.tokenRotationSucceeded(requestID: requestID))
                self.showInfoNotice("Access token rotated. Re-pair connected devices.")
                if wasServerRunning {
                    self.runLifecycle(.restarting)
                } else {
                    self.refresh()
                }
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not rotate server token."
                )
                self.apply(.tokenRotationFailed(requestID: requestID, error: diagnostic))
            }
        }
    }

    public func loadPairingLink() {
        Task { [weak self] in
            guard let self else {
                return
            }
            guard let address = ServerSelectors.preferredAddress(for: self.state),
                  let token = try? await self.port.ensureToken() else {
                self.pairingLink = nil
                return
            }
            var components = URLComponents()
            components.scheme = "reed"
            components.host = "pair"
            components.queryItems = [
                URLQueryItem(name: "server", value: address),
                URLQueryItem(name: "token", value: token)
            ]
            self.pairingLink = components.url?.absoluteString
        }
    }

    public func copyPairingLink() {
        Task { [weak self] in
            guard let self else {
                return
            }
            if let link = self.pairingLink {
                await self.port.copyToPasteboard(link)
            }
        }
    }
}
