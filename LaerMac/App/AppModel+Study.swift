import AppKit
import Foundation
import LaerCore
import SwiftUI

extension AppModel {
    @discardableResult
    func openSearchDocument(_ hit: SearchHit) -> Task<Void, Never>? {
        guard let document = hit.document else { return nil }
        let files = account?.files
        let focusSession = reader.keyFocusForOpen
        let choice = reader.beginChoice()
        return Task {
            guard let files, let asset = await files.store.asset(for: document.resourceKey),
                  asset.relativePath == document.version else { return }
            await files.keepSavedAsset(asset.id)
            guard !files.isClosed, files.saved[asset.id]?.relativePath == asset.relativePath,
                  let url = files.store.fileURLIfPresent(for: asset), reader.choice == choice else { return }
            let item = ViewerItem(id: asset.id, title: hit.title, fileURL: url, startPage: document.page,
                                  searchMatch: document.recognizedText == true ? nil : hit.matchedText,
                                  courseId: hit.courseId ?? hit.resource?.courseId, pageRequest: UUID())
            reader.showOpened(item, focusSession: focusSession)
            if let resource = hit.resource { noteRecent(resource) }
        }
    }
}
