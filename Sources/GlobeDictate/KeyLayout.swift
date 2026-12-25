import Carbon
import GlobeDictateCore

/// Finds physical keys in the active keyboard layout. Main thread only.
enum KeyLayout {
    /// The key of the shortcut in the active layout.
    static func keyCode(of shortcut: Shortcut) -> UInt32 {
        shortcut.character.flatMap { $0.count == 1 ? keyCode(for: Character($0)) : nil } ?? shortcut.code
    }

    /// The shortcut that was just pressed. Its character is left out if another key types it as well
    /// and would be found instead, as on the keypad, or if there is nothing to see.
    static func shortcut(code: UInt32, modifiers: Shortcut.Modifiers) -> Shortcut {
        var character = withLayout { typed(by: code, in: $0) } ?? nil
        if let typed = character, typed.count != 1 || typed.unicodeScalars.contains(where: {
            $0.properties.isWhitespace || [.control, .privateUse, .format].contains($0.properties.generalCategory)
        }) || keyCode(for: Character(typed)) != code {
            character = nil
        }
        return Shortcut(character: character, code: code, modifiers: modifiers)
    }

    /// The key that types `character` without modifiers, or nil if the layout has none.
    static func keyCode(for character: Character) -> UInt32? {
        withLayout { layout in
            (UInt32(0)...127).first { typed(by: $0, in: layout) == String(character) }
        } ?? nil
    }

    private static func withLayout<T>(_ body: (UnsafePointer<UCKeyboardLayout>) -> T) -> T? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            return body(layout)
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
