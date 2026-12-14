import UIKit
import UniformTypeIdentifiers

/// Native iOS document picker (more reliable than SwiftUI's fileImporter, and it can pick folders).
enum FilePicker {
    fileprivate static var holder: PickerDelegate?

    /// folder == false: pick audio files (iOS hands us private copies, which we then move into the library).
    /// folder == true:  pick one folder (security-scoped, copied recursively).
    static func present(folder: Bool, completion: @escaping ([URL]) -> Void) {
        guard let top = topViewController() else { return }
        let types: [UTType] = folder ? [.folder] : [.item]
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: !folder)
        vc.allowsMultipleSelection = !folder
        vc.shouldShowFileExtensions = true
        let delegate = PickerDelegate(completion)
        holder = delegate
        vc.delegate = delegate
        top.present(vc, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        var top = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
            ?? scene?.windows.first?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

private final class PickerDelegate: NSObject, UIDocumentPickerDelegate {
    let completion: ([URL]) -> Void
    init(_ completion: @escaping ([URL]) -> Void) { self.completion = completion }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        FilePicker.holder = nil
        completion(urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        FilePicker.holder = nil
    }
}
