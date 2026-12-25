import Carbon

/// Finds physical keys in the active keyboard layout. Main thread only.
enum KeyLayout {
    /// The key that types `character` without modifiers, or nil if the layout has none.
    static func keyCode(for character: Character) -> UInt32? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            return (UInt32(0)...127).first { typed(by: $0, in: layout) == String(character) }
        }
    }

    private static func typed(by keyCode: UInt32, in layout: UnsafePointer<UCKeyboardLayout>) -> String? {
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(
            layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys,
            characters.count, &length, &characters
        )
        return status == noErr ? String(utf16CodeUnits: characters, count: length) : nil
    }
}
