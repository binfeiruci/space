import Foundation
import GhosttyKit

/// Ghostty lends these pointers only for the duration of its callback.
struct TerminalClipboardContents {
    struct Content {
        let mime: String
        let data: Data
    }

    let contents: [Content]
    let available: [String]

    init(_ value: ghostty_clipboard_confirm_s) {
        contents = (0 ..< value.contents_len).compactMap { index in
            guard let content = value.contents?[index],
                  let mime = content.mime, let data = content.data else { return nil }
            return Content(
                mime: String(cString: mime), data: Data(bytes: data, count: content.len)
            )
        }
        available = (0 ..< value.available_len).compactMap { index in
            value.available?[index].map { String(cString: $0) }
        }
    }

    func withCompletion(_ body: (inout ghostty_clipboard_complete_s) -> Void) {
        let mimeBuffers = contents.map { Data(($0.mime + "\0").utf8) as NSData }
        let dataBuffers = contents.map { $0.data as NSData }
        let availableBuffers = available.map { Data(($0 + "\0").utf8) as NSData }
        let rawContents = contents.indices.map { index in
            ghostty_clipboard_content_s(
                mime: mimeBuffers[index].bytes.assumingMemoryBound(to: CChar.self),
                data: dataBuffers[index].bytes.assumingMemoryBound(to: CChar.self),
                len: contents[index].data.count
            )
        }
        let rawAvailable: [UnsafePointer<CChar>?] = availableBuffers.map {
            $0.bytes.assumingMemoryBound(to: CChar.self)
        }
        withExtendedLifetime((mimeBuffers, dataBuffers, availableBuffers)) {
            rawContents.withUnsafeBufferPointer { contents in
                rawAvailable.withUnsafeBufferPointer { available in
                    var completion = ghostty_clipboard_complete_s(
                        contents: contents.baseAddress, contents_len: contents.count,
                        available: available.baseAddress, available_len: available.count,
                        confirmed: true, remember: false
                    )
                    body(&completion)
                }
            }
        }
    }
}
