import Foundation
import LaerCore

extension AppModel {
    /// A file was opened in the reader.
    func noteRecent(_ resource: Resource) {
        account?.study.opened(resource)
        account?.files.noteRecent(resource)
    }
}
