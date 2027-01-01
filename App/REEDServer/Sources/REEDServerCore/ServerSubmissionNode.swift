import CorePrimitives
import Foundation
import struct REEDCore.UserFacingIssue

public enum ServerSubmissionNode: FeatureReducer {
    public struct State: Equatable, Sendable {
        public var websiteDraft: String
        public var collectionDraft: String
        public var websiteSubmitPhase: WebsiteSubmitPhase
        public var fileImportPhase: FileImportPhase

        public init(
            websiteDraft: String = "",
            collectionDraft: String = "",
            websiteSubmitPhase: WebsiteSubmitPhase = .idle,
            fileImportPhase: FileImportPhase = .idle
        ) {
            self.websiteDraft = websiteDraft
            self.collectionDraft = collectionDraft
            self.websiteSubmitPhase = websiteSubmitPhase
            self.fileImportPhase = fileImportPhase
        }
    }

    public enum Action: Equatable, Sendable {
        case websiteDraftChanged(String)
        case collectionDraftChanged(String)
        case submitWebsiteRequested(requestID: UUID)
        case submitWebsiteSucceeded(requestID: UUID, job: ServerJob)
        case submitWebsiteFailed(requestID: UUID, error: UserFacingIssue)
        case importFileRequested(requestID: UUID, fileURL: URL)
        case importFileSucceeded(requestID: UUID, job: ServerJob)
        case importFileFailed(requestID: UUID, fileURL: URL, error: UserFacingIssue)
    }

    public static func reduce(_ state: inout State, action: Action) {
        _ = reduceWithOutput(&state, action: action)
    }

    public static func reduceWithOutput(_ state: inout State, action: Action) -> ServerJob? {
        switch action {
        case let .websiteDraftChanged(draft):
            state.websiteDraft = draft
            if case .failed = state.websiteSubmitPhase {
                state.websiteSubmitPhase = .idle
            }
            return nil

        case let .collectionDraftChanged(collection):
            state.collectionDraft = collection
            return nil

        case let .submitWebsiteRequested(requestID):
            switch WebsiteURLValidator.validate(state.websiteDraft) {
            case let .success(validURL):
                state.websiteSubmitPhase = .submitting(
                    requestID: requestID,
                    url: validURL.absoluteString
                )
            case let .failure(validationError):
                state.websiteSubmitPhase = .failed(
                    validationError,
                    url: state.websiteDraft,
                    collection: state.collectionDraft
                )
            }
            return nil

        case let .submitWebsiteSucceeded(requestID, job):
            guard case let .submitting(activeID, _) = state.websiteSubmitPhase, activeID == requestID else {
                return nil
            }
            state.websiteSubmitPhase = .idle
            state.websiteDraft = ""
            return job

        case let .submitWebsiteFailed(requestID, error):
            guard case let .submitting(activeID, url) = state.websiteSubmitPhase, activeID == requestID else {
                return nil
            }
            state.websiteSubmitPhase = .failed(
                error,
                url: url,
                collection: state.collectionDraft
            )
            return nil

        case let .importFileRequested(requestID, fileURL):
            state.fileImportPhase = .importing(
                requestID: requestID,
                fileName: fileURL.lastPathComponent
            )
            return nil

        case let .importFileSucceeded(requestID, job):
            guard case let .importing(activeID, _) = state.fileImportPhase, activeID == requestID else {
                return nil
            }
            state.fileImportPhase = .idle
            return job

        case let .importFileFailed(requestID, fileURL, error):
            guard case let .importing(activeID, _) = state.fileImportPhase, activeID == requestID else {
                return nil
            }
            state.fileImportPhase = .failed(error, fileURL: fileURL)
            return nil
        }
    }
}
