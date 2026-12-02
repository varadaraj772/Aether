import SwiftUI

struct HighlightedText: View {
  let text: String
  let query: String
  var font: Font = .system(size: 12, design: .monospaced)
  var highlightColor: Color = .accentColor

  var body: some View {
    Text(attributedString)
      .font(font)
      .textSelection(.enabled)
  }

  private var attributedString: AttributedString {
    var result = AttributedString(text)
    let cleaned = query.replacingOccurrences(of: "\"", with: " ")
    let terms = cleaned
      .split(whereSeparator: \.isWhitespace)
      .map { String($0) }
      .filter { token in
        let lower = token.lowercased()
        if lower.hasPrefix("kind:") || lower.hasPrefix("in:") || lower.hasPrefix("after:") {
          return false
        }
        return token.count >= 2
      }

    for term in terms {
      var searchStart = text.startIndex
      while searchStart < text.endIndex,
            let range = text.range(of: term, options: .caseInsensitive, range: searchStart..<text.endIndex),
            let attrRange = Range(range, in: result)
      {
        result[attrRange].backgroundColor = highlightColor.opacity(0.28)
        result[attrRange].foregroundColor = .primary
        searchStart = range.upperBound
      }
    }

    return result
  }
}
