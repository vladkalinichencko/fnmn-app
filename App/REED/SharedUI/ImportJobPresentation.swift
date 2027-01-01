import REEDCore

extension ImportJob {
    var primaryAction: (title: String, symbol: String)? {
        switch phase {
        case let .failed(issue, _, _):
            if issue.retryAction == .captions || input.retryKind == .captions {
                return ("Retry Captions", "captions.bubble")
            }
            return ("Try Again", "arrow.clockwise")
        case .stopped:
            return ("Resume", "arrow.clockwise")
        case .duplicate:
            return ("Open Existing", "arrow.up.right")
        case .preparing:
            return nil
        }
    }

    var symbol: String {
        switch phase {
        case let .preparing(importStep, _, _):
            importStep.symbol
        case .failed:
            "exclamationmark.triangle"
        case .stopped:
            "pause.circle"
        case .duplicate:
            "checkmark.circle"
        }
    }

    @MainActor
    func performPrimaryAction(imports: ImportJobs, navigation: WindowNavigation) {
        if let duplicateItemID {
            navigation.open(.item(duplicateItemID))
            imports.send(.dismiss(id))
        } else {
            imports.send(.retry(id))
        }
    }
}
