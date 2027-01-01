import AVFoundation
import SwiftUI

/// The system's camera, for one photo. Only after `isAllowed` said yes, and not in the simulator, where it shows nothing.
struct PhotoCamera: UIViewControllerRepresentable {
    /// Nil when the person closes it.
    let onPhoto: (UIImage?) -> Void

    /// Asks the first time.
    static func isAllowed() async -> Bool { await AVCaptureDevice.requestAccess(for: .video) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ camera: UIImagePickerController, context: Context) { context.coordinator.onPhoto = onPhoto }

    func makeCoordinator() -> Coordinator { Coordinator(onPhoto) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var onPhoto: (UIImage?) -> Void

        init(_ onPhoto: @escaping (UIImage?) -> Void) { self.onPhoto = onPhoto }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onPhoto(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onPhoto(nil) }
    }
}
