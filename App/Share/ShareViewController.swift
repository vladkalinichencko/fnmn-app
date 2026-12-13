import REEDCore
import UIKit
import UniformTypeIdentifiers

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private static let epubType = UTType("org.idpf.epub-container")
        ?? UTType(filenameExtension: "epub")
        ?? .data

    private var didHandOff = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didHandOff else {
            return
        }
        didHandOff = true
        Task {
            await handOff()
        }
    }

    private func handOff() async {
        guard let inbox = CaptureInbox(), await dropFirstItem(into: inbox) else {
            showFailure()
            return
        }
        openApp()
        extensionContext?.completeRequest(returningItems: nil)
    }

    private func openApp() {
        guard let url = URL(string: "reed://inbox") else {
            return
        }
        #if targetEnvironment(macCatalyst)
        extensionContext?.open(url, completionHandler: nil)
        #else
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return
            }
            responder = current.next
        }
        #endif
    }

    private func dropFirstItem(into inbox: CaptureInbox) async -> Bool {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            return false
        }
        let providers = items.flatMap { $0.attachments ?? [] }

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                if await dropFile(of: provider, as: .pdf, into: inbox) {
                    return true
                }
            } else if provider.hasItemConformingToTypeIdentifier(Self.epubType.identifier) {
                if await dropFile(of: provider, as: Self.epubType, into: inbox) {
                    return true
                }
            }
        }

        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self), let url = await url(from: provider) {
                if url.isFileURL {
                    if (try? inbox.drop(file: url)) != nil {
                        return true
                    }
                } else if ["http", "https"].contains(url.scheme?.lowercased()) {
                    if (try? inbox.drop(link: url)) != nil {
                        return true
                    }
                }
            }
        }

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                if await dropFile(of: provider, as: .image, into: inbox) {
                    return true
                }
                if await dropImageObject(of: provider, into: inbox) {
                    return true
                }
            }
        }

        return false
    }

    private func dropFile(of provider: NSItemProvider, as type: UTType, into inbox: CaptureInbox) async -> Bool {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                let dropped = url.flatMap { try? inbox.drop(file: $0) } != nil
                continuation.resume(returning: dropped)
            }
        }
    }

    private func dropImageObject(of provider: NSItemProvider, into inbox: CaptureInbox) async -> Bool {
        guard provider.canLoadObject(ofClass: UIImage.self),
              let image = await image(from: provider) else {
            return false
        }
        let imageData: Data?
        let fileExtension: String
        if let pngData = image.pngData() {
            imageData = pngData
            fileExtension = "png"
        } else {
            imageData = image.jpegData(compressionQuality: 0.92)
            fileExtension = "jpg"
        }
        guard let imageData else {
            return false
        }
        let temporaryURL = FileManager.default.temporaryDirectory
            .appending(path: "shared-\(UUID().uuidString)")
            .appendingPathExtension(fileExtension)
        do {
            try imageData.write(to: temporaryURL, options: .atomic)
            defer {
                try? FileManager.default.removeItem(at: temporaryURL)
            }
            try inbox.drop(file: temporaryURL)
            return true
        } catch {
            return false
        }
    }

    private func url(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { object, _ in
                continuation.resume(returning: object)
            }
        }
    }

    private func image(from provider: NSItemProvider) async -> UIImage? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: UIImage.self) { object, _ in
                continuation.resume(returning: object as? UIImage)
            }
        }
    }

    private func showFailure() {
        let label = UILabel()
        label.text = "REED could not read this."
        label.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .systemBackground
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        Task {
            try? await Task.sleep(for: .seconds(2))
            extensionContext?.cancelRequest(withError: CocoaError(.fileReadUnknown))
        }
    }
}
