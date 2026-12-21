import AppKit
import SwiftUI
import Vision

struct OCRBlock: Identifiable, Equatable {
  let id: Int
  let text: String
  let rect: CGRect
}

struct OCRResult: Equatable {
  let blocks: [OCRBlock]

  var isEmpty: Bool { blocks.isEmpty }

  var characterCount: Int {
    blocks.reduce(0) { $0 + $1.text.count }
  }

  func formattedText(joinLines: Bool = false, selectedIDs: Set<Int> = []) -> String {
    let active = selectedIDs.isEmpty ? blocks : blocks.filter { selectedIDs.contains($0.id) }
    guard !active.isEmpty else { return "" }
    let rows = Self.groupIntoRows(active)
    let lineStrings = rows.map { row in
      Self.joinRowBlocks(row)
    }
    if !joinLines {
      return lineStrings.joined(separator: "\n")
    }
    let heights = rows.compactMap { row -> CGFloat? in
      let h = row.map(\.rect.height).reduce(0, +) / CGFloat(max(1, row.count))
      return h > 0 ? h : nil
    }.sorted()
    let medianH = heights.isEmpty ? 16 : heights[heights.count / 2]
    var out = ""
    for i in rows.indices {
      let piece = lineStrings[i]
      guard !piece.isEmpty else { continue }
      if out.isEmpty {
        out = piece
        continue
      }
      let prevMaxY = rows[i - 1].map(\.rect.maxY).max() ?? 0
      let currMinY = rows[i].map(\.rect.minY).min() ?? prevMaxY
      let gap = currMinY - prevMaxY
      if gap > medianH * 1.65 {
        out += "\n\n" + piece
      } else if out.hasSuffix("-") && !Self.isCJK(piece.first) {
        out.removeLast()
        out += piece
      } else if Self.isCJK(out.last) && Self.isCJK(piece.first) {
        out += piece
      } else {
        out += " " + piece
      }
    }
    return out
  }

  static func groupIntoRows(_ items: [OCRBlock]) -> [[OCRBlock]] {
    let sortedByY = items.sorted {
      if abs($0.rect.midY - $1.rect.midY) > 1 { return $0.rect.midY < $1.rect.midY }
      return $0.rect.minX < $1.rect.minX
    }
    var rows = [[OCRBlock]]()
    for block in sortedByY {
      if let rowIndex = rows.indices.last {
        let row = rows[rowIndex]
        let refMidY = row.map(\.rect.midY).reduce(0, +) / CGFloat(row.count)
        let refMinH = min(
          block.rect.height,
          row.map(\.rect.height).reduce(0, +) / CGFloat(row.count))
        let rowMinY = row.map(\.rect.minY).min() ?? block.rect.minY
        let rowMaxY = row.map(\.rect.maxY).max() ?? block.rect.maxY
        let overlap = max(0, min(rowMaxY, block.rect.maxY) - max(rowMinY, block.rect.minY))
        if abs(block.rect.midY - refMidY) <= max(4, refMinH * 0.5)
          || overlap >= max(2, refMinH * 0.4)
        {
          rows[rowIndex].append(block)
          continue
        }
      }
      rows.append([block])
    }
    return rows.map { $0.sorted { $0.rect.minX < $1.rect.minX } }
  }

  private static func joinRowBlocks(_ row: [OCRBlock]) -> String {
    var result = ""
    for (idx, block) in row.enumerated() {
      if idx == 0 {
        result = block.text
        continue
      }
      let prev = row[idx - 1]
      let horizontalGap = block.rect.minX - prev.rect.maxX
      let charWidth = max(6, prev.rect.height * 0.65)
      if Self.isCJK(result.last) && Self.isCJK(block.text.first) && horizontalGap < charWidth * 0.8 {
        result += block.text
      } else {
        result += " " + block.text
      }
    }
    return result
  }

  private static func isCJK(_ ch: Character?) -> Bool {
    guard let scalar = ch?.unicodeScalars.first else { return false }
    switch scalar.value {
    case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3000...0x303F, 0xFF00...0xFFEF:
      return true
    default:
      return false
    }
  }
}

enum TextRecognizer {
  private static var didWarmUp = false
  private static let maxInputDimension = 2200

  @MainActor static func warmUp() {
    guard !didWarmUp else { return }
    didWarmUp = true
    Task.detached(priority: .utility) {
      guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
        let ctx = CGContext(
          data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
          space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
        let img = ctx.makeImage()
      else { return }
      let req = makeRequest()
      try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
    }
  }

  private static func makeRequest() -> VNRecognizeTextRequest {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    request.automaticallyDetectsLanguage = false
    request.recognitionLanguages = ["zh-Hans", "en-US"]
    return request
  }

  private static func downscaledIfNeeded(_ image: CGImage) -> CGImage {
    let maxSide = max(image.width, image.height)
    guard maxSide > maxInputDimension else { return image }
    let ratio = Double(maxInputDimension) / Double(maxSide)
    let w = max(1, Int((Double(image.width) * ratio).rounded()))
    let h = max(1, Int((Double(image.height) * ratio).rounded()))
    guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
      let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return image }
    ctx.interpolationQuality = .medium
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage() ?? image
  }

  static func recognize(in image: CGImage, pointSize: CGSize) async throws -> OCRResult {
    try await Task.detached(priority: .userInitiated) {
      let input = downscaledIfNeeded(image)
      let request = makeRequest()
      let handler = VNImageRequestHandler(cgImage: input, options: [:])
      try handler.perform([request])

      let observations = request.results ?? []
      var raw = [OCRBlock]()
      for (idx, obs) in observations.enumerated() {
        guard let candidate = obs.topCandidates(1).first else { continue }
        let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { continue }
        let box = obs.boundingBox
        let rect = CGRect(
          x: box.minX * pointSize.width,
          y: (1 - box.maxY) * pointSize.height,
          width: box.width * pointSize.width,
          height: box.height * pointSize.height)
        raw.append(OCRBlock(id: idx, text: text, rect: rect))
      }
      let ordered = OCRResult.groupIntoRows(raw).flatMap { $0 }.enumerated().map { idx, b in
        OCRBlock(id: idx, text: b.text, rect: b.rect)
      }
      return OCRResult(blocks: ordered)
    }.value
  }
}

struct OCRPopoverView: View {
  enum ViewMode: String, CaseIterable { case blocks, edit }

  @ObservedObject var c: Controls
  @State private var viewMode: ViewMode = .blocks
  @State private var joinLines = false
  @State private var editableText = ""
  @State private var copiedBlockID: Int?
  @State private var copiedAll = false

  private var result: OCRResult { c.ocrResult ?? OCRResult(blocks: []) }

  private var summaryText: String {
    if !c.ocrSelectedIDs.isEmpty {
      return tr("已选 \(c.ocrSelectedIDs.count) 处", "\(c.ocrSelectedIDs.count) selected")
    }
    return tr("\(result.blocks.count) 处 · \(result.characterCount) 字", "\(result.blocks.count) blocks · \(result.characterCount) chars")
  }

  private func syncEditableText() {
    editableText = result.formattedText(joinLines: joinLines, selectedIDs: c.ocrSelectedIDs)
  }

  private func flashCopiedAll() {
    copiedAll = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedAll = false }
  }

  private func flashCopiedBlock(_ id: Int) {
    copiedBlockID = id
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
      if copiedBlockID == id { copiedBlockID = nil }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Label(tr("文字识别", "Extract Text"), systemImage: "text.viewfinder")
          .font(.system(size: 13, weight: .semibold))
        if !c.ocrLoading && !result.isEmpty {
          Text(summaryText)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 4)
        if !c.ocrLoading && !result.isEmpty {
          Picker("", selection: $viewMode) {
            Text(tr("点选", "Blocks")).tag(ViewMode.blocks)
            Text(tr("编辑", "Edit")).tag(ViewMode.edit)
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .frame(width: 104)
          .controlSize(.small)
        }
      }

      if c.ocrLoading {
        VStack(spacing: 10) {
          ProgressView().controlSize(.small)
          Text(tr("正在本机识别文字…", "Recognizing text on device…"))
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if result.isEmpty {
        VStack(spacing: 8) {
          Image(systemName: "text.magnifyingglass")
            .font(.system(size: 24))
            .foregroundStyle(.secondary)
          Text(tr("未在选区内识别到文字", "No text found in selection"))
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        HStack(spacing: 10) {
          Toggle(tr("合并换行", "Join lines"), isOn: $joinLines)
            .toggleStyle(.switch)
            .controlSize(.mini)
            .font(.caption)
          Spacer(minLength: 0)
          if !c.ocrSelectedIDs.isEmpty {
            Button(tr("清除已选", "Clear selection")) {
              c.ocrSelectedIDs.removeAll()
              c.redraw?()
            }
            .buttonStyle(.link)
            .font(.caption)
          } else {
            Text(tr("点击单行或图中文字即可复制", "Click a line or text on image to copy"))
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }

        if viewMode == .blocks {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
              ForEach(result.blocks) { block in
                let isSelected = c.ocrSelectedIDs.contains(block.id)
                let isHovered = c.ocrHoveredID == block.id
                let isCopied = copiedBlockID == block.id
                HStack(alignment: .top, spacing: 7) {
                  Button {
                    if isSelected {
                      c.ocrSelectedIDs.remove(block.id)
                    } else {
                      c.ocrSelectedIDs.insert(block.id)
                    }
                    c.redraw?()
                  } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                      .font(.system(size: 13))
                      .foregroundStyle(isSelected ? Color.green : Color.secondary.opacity(0.6))
                  }
                  .buttonStyle(.plain)
                  .padding(.top, 2)
                  .help(tr("勾选以多选合并复制", "Select to copy multiple blocks"))

                  Text(block.text)
                    .font(.system(size: 12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.disabled)
                    .fixedSize(horizontal: false, vertical: true)

                  Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isCopied ? Color.green : Color.secondary)
                    .opacity(isHovered || isCopied ? 1 : 0.35)
                    .padding(.top, 2)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                  RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                      isSelected
                        ? Color.green.opacity(0.11)
                        : (isHovered ? iris.opacity(0.12) : Color.primary.opacity(0.035)))
                )
                .contentShape(Rectangle())
                .onTapGesture {
                  c.copyOCRText?(block.text)
                  flashCopiedBlock(block.id)
                }
                .onHover { hovering in
                  if hovering {
                    c.ocrHoveredID = block.id
                    c.redraw?()
                  } else if c.ocrHoveredID == block.id {
                    c.ocrHoveredID = nil
                    c.redraw?()
                  }
                }
              }
            }
            .padding(.vertical, 2)
          }
        } else {
          TextEditor(text: $editableText)
            .font(.system(size: 12.5))
            .scrollContentBackground(.hidden)
            .padding(6)
            .background(
              RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
            )
            .overlay(
              RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
            )
        }
      }

      HStack(spacing: 8) {
        Label(
          tr("本机识别 · 已跳过打码区", "On-device · Redactions excluded"),
          systemImage: "lock.shield"
        )
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        Spacer(minLength: 4)
        Button {
          let payload =
            viewMode == .edit
            ? editableText
            : result.formattedText(joinLines: joinLines, selectedIDs: c.ocrSelectedIDs)
          guard !payload.isEmpty else { return }
          c.copyOCRText?(payload)
          flashCopiedAll()
        } label: {
          Label(
            copiedAll
              ? tr("已复制", "Copied")
              : (c.ocrSelectedIDs.isEmpty
                ? tr("复制全部", "Copy All")
                : tr("复制所选", "Copy Selected")),
            systemImage: copiedAll ? "checkmark" : "doc.on.doc")
        }
        .mainAction(copiedAll ? .green : iris)
        .controlSize(.small)
        .disabled(c.ocrLoading || result.isEmpty)
      }
    }
    .padding(14)
    .frame(width: 356, height: 376)
    .onAppear { syncEditableText() }
    .onChange(of: c.ocrResult) { _, _ in syncEditableText() }
    .onChange(of: c.ocrSelectedIDs) { _, _ in syncEditableText() }
    .onChange(of: joinLines) { _, _ in syncEditableText() }
    .onChange(of: viewMode) { _, newValue in
      if newValue == .edit { syncEditableText() }
    }
    .onDisappear {
      if c.ocrHoveredID != nil {
        c.ocrHoveredID = nil
        c.redraw?()
      }
    }
  }
}
