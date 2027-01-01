import UIKit

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let orchestrator = ShareDropOrchestrator()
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
        let inputItems = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        orchestrator.start(
            inputItems: inputItems,
            onSuccess: { [weak self] in
                self?.openApp()
                self?.extensionContext?.completeRequest(returningItems: nil)
            },
            onFailure: { [weak self] in
                self?.showFailureLabel()
            },
            onCancelAfterFailure: { [weak self] in
                self?.extensionContext?.cancelRequest(withError: CocoaError(.fileReadUnknown))
            }
        )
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

    private func showFailureLabel() {
        let label = UILabel()
        label.text = "REED could not read this."
        label.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .systemBackground
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }
}
