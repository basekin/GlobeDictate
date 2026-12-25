import AppKit

/// Everything on a pasteboard: all items with all their types, in order.
struct PasteboardSnapshot {
    private let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]

    /// nil if the pasteboard cannot be read, which is not the same as empty.
    init?(of pasteboard: NSPasteboard) {
        guard let current = pasteboard.pasteboardItems else { return nil }
        items = current.map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let restored = items.filter { !$0.isEmpty }.map { entries in
            let item = NSPasteboardItem()
            for entry in entries { item.setData(entry.data, forType: entry.type) }
            return item
        }
        if !restored.isEmpty, !pasteboard.writeObjects(restored) {
            Log.insert.error("clipboard could not be restored")
        }
    }
}
