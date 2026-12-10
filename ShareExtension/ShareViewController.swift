import UIKit
import SwiftUI

/// The share sheet's "nowfrog" entry: hosts the SwiftUI sheet. The items go into the shared inbox; nowfrog takes
/// them into its sections the next time it opens (an extension cannot open its app).
final class ShareViewController: UIViewController {
    private var model: ShareSheetModel?

    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareSheetModel()
        model.finish = { [weak self] sent in self?.close(sent: sent) }
        self.model = model
        let host = UIHostingController(rootView: ShareSheetView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        model.load(items)
    }

    private func close(sent: Bool) {
        if sent {
            extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        } else {
            extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: nil))
        }
    }
}
