import PDFKit
import SwiftUI

struct PreviewPanelView: View {
  @EnvironmentObject private var appState: AppState
  @State private var hoveredRelatedID: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      header

      Group {
        if let item = appState.selectedResult {
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              Text(item.fileName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(appState.colors.title)
                .accessibilityAddTraits(.isHeader)

              Text(item.path)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
                .accessibilityLabel("File path")
                .accessibilityValue(item.path)

              previewBody(for: item)

              if !appState.relatedResults.isEmpty {
                relatedSection
              }
            }
          }
        } else {
          EmptyStateView(
            systemImage: "doc.text.magnifyingglass",
            title: "No selection",
            message: "Select a result to preview"
          )
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .padding(14)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var header: some View {
    HStack {
      Text("Preview")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.secondary)
      Spacer()
      if appState.selectedResult != nil {
        HStack(spacing: 2) {
          ToolbarIconButton(
            systemImage: "eye",
            help: "Quick Look · Space"
          ) { appState.toggleQuickLookForSelectedResult() }
          .accessibilityLabel("Quick Look")
          .accessibilityHint("Previews the selected file. Keyboard shortcut: Space")

          ToolbarIconButton(
            systemImage: "arrow.up.forward.square",
            help: "Open file in default app"
          ) { appState.openSelectedResult() }
          .accessibilityLabel("Open in default app")
          ToolbarIconButton(
            systemImage: "folder",
            help: "Reveal in Finder"
          ) { appState.revealSelectedResult() }
          .accessibilityLabel("Reveal in Finder")
          ToolbarIconButton(
            systemImage: "doc.on.doc",
            help: "Copy file path to clipboard"
          ) { appState.copySelectedPath() }
          .accessibilityLabel("Copy file path")
          ToolbarIconButton(
            systemImage: "text.quote",
            help: "Copy match snippet to clipboard"
          ) { appState.copySelectedSnippet() }
          .accessibilityLabel("Copy match snippet")
        }
      }
    }
  }

  private var relatedSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("RELATED")
        .font(.system(size: 9, weight: .bold))
        .foregroundStyle(.tertiary)
        .kerning(0.8)

      ForEach(appState.relatedResults) { item in
        Button {
          Task { await appState.selectResult(item) }
        } label: {
          HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
              Text(item.fileName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(appState.colors.title)
                .lineLimit(1)
              Text(item.displaySnippet)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            Text("\(item.relevancePercent)%")
              .font(.system(size: 10))
              .foregroundStyle(.tertiary)
              .monospacedDigit()
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
          .background(
            hoveredRelatedID == item.id
              ? Color.primary.opacity(0.08)
              : Color.primary.opacity(0.04),
            in: RoundedRectangle(cornerRadius: GlassMetrics.rowRadius)
          )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.fileName), \(item.relevancePercent) percent match")
        .accessibilityHint("Selects this related result for preview")
        .onHover { hovering in
          hoveredRelatedID = hovering ? item.id : (hoveredRelatedID == item.id ? nil : hoveredRelatedID)
        }
      }
    }
    .padding(.top, 4)
  }

  @ViewBuilder
  private func previewBody(for item: SearchResultItem) -> some View {
    let ext = (item.path as NSString).pathExtension.lowercased()
    let isPDF = ext == "pdf" && FileManager.default.fileExists(atPath: item.path)
    let isImage = ["png", "jpg", "jpeg", "webp", "heic", "tiff", "tif", "gif", "bmp"].contains(ext)
      && FileManager.default.fileExists(atPath: item.path)
    let text = previewText
    let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

    if isPDF {
      MatchedPDFView(path: item.path, query: appState.searchQuery, fallbackSnippet: item.matchSnippet, page: item.page)
        .frame(height: 300)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
          RoundedRectangle(cornerRadius: 10)
            .stroke(.primary.opacity(0.08), lineWidth: 1)
        }
    }

    if isImage {
      AsyncImage(url: URL(fileURLWithPath: item.path)) { phase in
        if case .success(let image) = phase {
          image
            .resizable()
            .scaledToFit()
            .frame(maxHeight: 220)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
              RoundedRectangle(cornerRadius: 10)
                .stroke(.primary.opacity(0.08), lineWidth: 1)
            }
            .accessibilityLabel("Preview of \(item.fileName)")
        }
      }

      if !hasText {
        Text("No text extracted")
          .font(.system(size: 11))
          .foregroundStyle(.tertiary)
          .padding(.top, 2)
      }
    }

    if hasText {
      if !isPDF, let matchLine = matchingLineNumber(in: text, query: appState.searchQuery) {
        HStack(spacing: 6) {
          Label("Match at line \(matchLine.line)", systemImage: "arrow.turn.down.right")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(appState.colors.accent)
          Spacer()
        }
        .padding(.vertical, 2)

        HighlightedText(
          text: matchLine.windowedText,
          query: appState.searchQuery,
          font: .system(size: 12, design: .monospaced),
          highlightColor: appState.colors.accent
        )
        .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        HighlightedText(
          text: text,
          query: appState.searchQuery,
          font: .system(size: 12, design: .monospaced),
          highlightColor: appState.colors.accent
        )
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    } else if !isImage && !isPDF {
      EmptyStateView(
        systemImage: "doc.plaintext",
        title: "No text preview",
        message: "This file has no extractable text to show here. Open it or use Quick Look instead.",
        actionTitle: "Open",
        action: { appState.openSelectedResult() },
        secondaryActionTitle: "Quick Look",
        secondaryAction: { appState.toggleQuickLookForSelectedResult() }
      )
      .padding(.vertical, 8)
    }
  }

  private var previewText: String {
    let content = appState.previewContent.isEmpty
      ? (appState.selectedResult?.content ?? "")
      : appState.previewContent
    return String(content.prefix(8000))
  }

  private func matchingLineNumber(in text: String, query: String) -> (line: Int, windowedText: String)? {
    let cleaned = query.replacingOccurrences(of: "\"", with: " ")
    let terms = cleaned
      .split(whereSeparator: \.isWhitespace)
      .map(String.init)
      .filter { token in
        let lower = token.lowercased()
        return !lower.hasPrefix("kind:") && !lower.hasPrefix("in:") && !lower.hasPrefix("after:") && token.count >= 2
      }
    guard !terms.isEmpty else { return nil }

    let lines = text.components(separatedBy: .newlines)
    guard let matchIdx = lines.firstIndex(where: { line in
      let lower = line.lowercased()
      return terms.contains(where: { lower.contains($0.lowercased()) })
    }) else {
      return nil
    }

    let start = max(0, matchIdx - 3)
    let window = lines[start..<lines.count].joined(separator: "\n")
    return (matchIdx + 1, window)
  }
}

private struct MatchedPDFView: NSViewRepresentable {
  let path: String
  let query: String
  let fallbackSnippet: String?
  /// 1-based page of the matching chunk, when the index recorded one.
  var page: Int? = nil

  func makeNSView(context: Context) -> PDFView {
    let view = PDFView()
    view.autoScales = true
    view.displayMode = .singlePageContinuous
    view.displayDirection = .vertical
    return view
  }

  func updateNSView(_ pdfView: PDFView, context: Context) {
    let url = URL(fileURLWithPath: path)
    if pdfView.document?.documentURL != url {
      pdfView.document = PDFDocument(url: url)
    }
    guard let doc = pdfView.document else { return }

    let terms = query
      .replacingOccurrences(of: "\"", with: " ")
      .split(whereSeparator: \.isWhitespace)
      .map(String.init)
      .filter { token in
        let lower = token.lowercased()
        return !lower.hasPrefix("kind:") && !lower.hasPrefix("in:") && !lower.hasPrefix("after:") && token.count >= 2
      }

    // Prefer a hit on the indexed page; otherwise land on that page; otherwise
    // fall back to the first hit anywhere in the document.
    let targetPage = page.flatMap { $0 >= 1 && $0 <= doc.pageCount ? doc.page(at: $0 - 1) : nil }

    for term in terms {
      let hits = doc.findString(term, withOptions: .caseInsensitive)
      let onPage = targetPage.flatMap { target in hits.first { $0.pages.contains(target) } }
      if let selection = onPage ?? (targetPage == nil ? hits.first : nil) {
        pdfView.setCurrentSelection(selection, animate: true)
        pdfView.go(to: selection)
        return
      }
    }

    if let targetPage {
      pdfView.go(to: targetPage)
      return
    }

    // No page recorded: use the first hit anywhere.
    for term in terms {
      if let selection = doc.findString(term, withOptions: .caseInsensitive).first {
        pdfView.setCurrentSelection(selection, animate: true)
        pdfView.go(to: selection)
        return
      }
    }

    if let snippet = fallbackSnippet?.trimmingCharacters(in: .whitespacesAndNewlines),
       snippet.count >= 6
    {
      let probe = String(snippet.prefix(24))
      if let selection = doc.findString(probe, withOptions: .caseInsensitive).first {
        pdfView.setCurrentSelection(selection, animate: true)
        pdfView.go(to: selection)
      }
    }
  }
}
