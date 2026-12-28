import SwiftUI

/// Several files being held: a strip of them, in merging order when they can become
/// one PDF, above the formats.
struct HeldFilesView: View {
    @Environment(ConvertService.self) private var convert
    @State private var height: CGFloat = .infinity

    private static let titleHeight: CGFloat = 16
    private static let spacing: CGFloat = 6
    /// Under the panel's body, to its edge.
    private static let margin: CGFloat = 20

    var body: some View {
        let merging = convert.mergesInOrder
        VStack(alignment: .leading, spacing: Self.spacing) {
            HStack(spacing: 6) {
                Text(merging ? "Merge order" : convert.traits.description)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                Text(detail(merging: merging))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(1)
            }
            .frame(height: Self.titleHeight)
            .padding(.trailing, convert.last == nil ? 30 : 140)
            FileStrip(files: convert.files, ordered: merging,
                      floor: height + Self.margin - Self.titleHeight - Self.spacing)
                // To the panel's edges, so files slide out of sight there.
                .padding(.horizontal, -FileStrip.inset)
            FormatRow()
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }

    private func detail(merging: Bool) -> String {
        let size = convert.filesSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        let parts = merging ? [convert.traits.description, size, "drag to reorder"] : [size]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}

/// Where files sit in the strip, and where one being dragged would land.
struct StripGeometry: Equatable {
    var count: Int
    var tile: CGFloat = 88
    var gap: CGFloat = 10
    var inset: CGFloat = 22

    var pitch: CGFloat { tile + gap }
    var width: CGFloat { inset * 2 + CGFloat(count) * pitch - (count > 0 ? gap : 0) }

    /// The left edge of the place at `index`.
    func x(of index: Int) -> CGFloat { inset + CGFloat(index) * pitch }

    /// The place nearest a file whose left edge is at `x`.
    func index(at x: CGFloat) -> Int {
        guard count > 0, x.isFinite else { return 0 }
        return Int(min(max(((x - inset) / pitch).rounded(), 0), CGFloat(count - 1)))
    }

    /// The places on screen, and one more either side: a drop of hundreds of files
    /// shouldn't make hundreds of thumbnails.
    func visible(offset: CGFloat, viewport: CGFloat) -> ClosedRange<Int> {
        let first = min(max(Int((offset - inset) / pitch) - 1, 0), max(count - 1, 0))
        let last = min(max(Int((offset + viewport - inset) / pitch) + 1, first), max(count - 1, 0))
        return first...last
    }

    /// How far to scroll per frame while a file is held at `x` in the strip: faster
    /// nearer the edge, and not at all away from both.
    static func scrollStep(at x: CGFloat, viewport: CGFloat, edge: CGFloat = 56, fastest: CGFloat = 9) -> CGFloat {
        if x < edge { return -fastest * min((edge - x) / edge, 1) }
        if x > viewport - edge { return fastest * min((x - viewport + edge) / edge, 1) }
        return 0
    }
}

/// The files side by side, scrolling sideways when they don't fit. When the order
/// matters they're numbered and can be dragged to another place; near an edge the strip
/// scrolls along. Placed by offset rather than in a stack, so the one being dragged
/// follows the pointer while the others slide out of its way. A file can be dragged out of
/// the panel too: from anywhere, or when dragging reorders, by its lower edge.
private struct FileStrip: View {
    let files: [URL]
    let ordered: Bool
    /// The panel's lower edge, from the top of the strip.
    let floor: CGFloat

    static let inset: CGFloat = 22
    /// A tile, with room above for the one being lifted.
    static let height: CGFloat = 108

    private struct Drag: Equatable {
        let file: URL
        /// From the tile's left edge to where it was picked up.
        let grip: CGFloat
        /// Its place before.
        let from: Int
        /// The pointer, across the visible strip.
        var pointer: CGFloat
    }

    @Environment(ConvertService.self) private var convert
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition()
    @State private var offset: CGFloat = 0
    @State private var viewport: CGFloat = 640
    @State private var drag: Drag?
    @State private var handle = DragOutHandle()
    /// Scrolled to where it was left, so its place is worth keeping again.
    @State private var restored = false
    /// Goes back to false however the drag ends, so a cancelled one can't hold the
    /// panel open.
    @GestureState private var dragging = false

    private var geometry: StripGeometry { StripGeometry(count: files.count, inset: Self.inset) }

    var body: some View {
        let geometry = geometry
        let visible = geometry.visible(offset: offset, viewport: viewport)
        let slide = reduceMotion ? Animation.easeInOut(duration: 0.15) : Theme.swap
        ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                Color.clear.frame(width: geometry.width, height: Self.height)
                ForEach(shown(visible), id: \.file) { index, file in
                    let isDragged = drag?.file == file
                    let x = isDragged ? draggedX : geometry.x(of: index)
                    FileTile(url: file, index: index, count: files.count, ordered: ordered, lifted: isDragged,
                             width: geometry.tile)
                        .offset(x: x, y: 4)
                        .animation(isDragged ? nil : slide, value: x)
                        .zIndex(isDragged ? 1 : 0)
                        // Off once it's being dragged out: macOS has the mouse then, and
                        // its release would never get here.
                        .gesture(reorder(file), isEnabled: ordered && !convert.isDraggingOut)
                        .transition(.opacity)
                }
            }
            .animation(slide, value: files.count)
        }
        .scrollIndicators(.never)
        .scrollPosition($position)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onScrollGeometryChange(for: CGPoint.self) {
            CGPoint(x: $0.contentOffset.x, y: $0.containerSize.width)
        } action: { _, now in
            offset = now.x
            viewport = now.y
            if restored { convert.stripOffset = now.x }
            settle()
        }
        .coordinateSpace(.named(Self.space))
        .frame(height: Self.height)
        .background {
            if ordered {
                DragOutArea(convert: convert, handle: handle) {
                    guard let file = handle.file else { return [] }
                    return await convert.heldToDrag(file)
                }
            }
        }
        .mask { EdgeFade(leading: offset > 1, trailing: offset + viewport < geometry.width - 1) }
        .onAppear {
            // More files joined: show where they went. Otherwise where it was left, when
            // the usual cards or a closed panel were in between.
            if convert.takeJoined() {
                position.scrollTo(edge: .trailing)
            } else if convert.stripOffset > 0 {
                position.scrollTo(x: min(convert.stripOffset, max(geometry.width - viewport, 0)))
            }
            restored = true
        }
        .onChange(of: dragging) { _, dragging in
            convert.isReordering = dragging
            if !dragging {
                drag = nil
                handle.stay()
            }
        }
        .onDisappear { convert.isReordering = false }
        .task(id: dragging) {
            while dragging, !Task.isCancelled {
                scrollNearEdge()
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ordered ? "Files in merge order" : "Files")
    }

    private static let space = "strip"

    /// The files on screen with their places, and the one being dragged wherever it is.
    private func shown(_ visible: ClosedRange<Int>) -> [(index: Int, file: URL)] {
        guard !files.isEmpty else { return [] }
        var shown = visible.clamped(to: 0...(files.count - 1)).map { (index: $0, file: files[$0]) }
        if let file = drag?.file, !shown.contains(where: { $0.file == file }), let index = files.firstIndex(of: file) {
            shown.append((index, file))
        }
        return shown
    }

    /// The dragged file's left edge, kept within the strip.
    private var draggedX: CGFloat {
        guard let drag else { return 0 }
        let x = drag.pointer + offset - drag.grip
        return min(max(x, geometry.x(of: 0) - 8), geometry.x(of: files.count - 1) + 8)
    }

    private func reorder(_ file: URL) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .updating($dragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                guard !convert.isDraggingOut else { return }
                if drag?.file != file {
                    guard let index = files.firstIndex(of: file) else { return }
                    drag = Drag(file: file, grip: value.startLocation.x + offset - geometry.x(of: index),
                                from: index, pointer: value.location.x)
                }
                if value.location.y > floor, let from = drag?.from {
                    handle.leave(with: file) {
                        // Not looking for another place.
                        drag = nil
                        convert.move(file, to: from)
                    }
                } else {
                    handle.stay()
                }
                drag?.pointer = value.location.x
                settle()
            }
            .onEnded { _ in drag = nil }
    }

    /// Gives the dragged file the place it's over.
    private func settle() {
        guard let drag else { return }
        convert.move(drag.file, to: geometry.index(at: draggedX))
    }

    private func scrollNearEdge() {
        guard let drag else { return }
        let step = StripGeometry.scrollStep(at: drag.pointer, viewport: viewport)
        let target = min(max(offset + step, 0), max(geometry.width - viewport, 0))
        if abs(target - offset) > 0.1 { position.scrollTo(x: target) }
    }
}

/// Fades the strip out at an edge with more beyond it.
private struct EdgeFade: View {
    let leading: Bool
    let trailing: Bool

    var body: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(leading ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: 30)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(trailing ? 0 : 1)], startPoint: .leading, endPoint: .trailing)
                .frame(width: 30)
        }
        .animation(.easeOut(duration: 0.15), value: leading)
        .animation(.easeOut(duration: 0.15), value: trailing)
    }
}

/// One held file: its thumbnail and name, its place in the order, and a button to take
/// it out while the pointer is over it.
private struct FileTile: View {
    let url: URL
    let index: Int
    let count: Int
    let ordered: Bool
    let lifted: Bool
    let width: CGFloat

    @Environment(ConvertService.self) private var convert
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 4) {
            FileThumbnail(url: url, size: 70)
                .frame(width: width, height: 82)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(lifted || hovering ? Theme.fillStrong : Theme.fill))
                .overlay(alignment: .bottomLeading) {
                    if ordered {
                        Text("\(index + 1)")
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .foregroundStyle(Color.black)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Capsule().fill(Theme.primary))
                            .padding(4)
                    }
                }
            Text(url.lastPathComponent)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: width, height: 14)
        }
        .contentShape(Rectangle())
        .overlay {
            if !ordered, convert.canDragHeldOut {
                DragOutArea(convert: convert) { await convert.heldToDrag(url) }
            }
        }
        .overlay(alignment: .topTrailing) {
            if hovering, !lifted { removeButton }
        }
        .scaleEffect(lifted && !reduceMotion ? 1.05 : 1)
        .shadow(color: .black.opacity(lifted ? 0.6 : 0), radius: 6, y: 2)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.15), value: lifted)
        // Files from different folders can share a name.
        .help("\(url.lastPathComponent)\nin \(folder)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ordered ? "\(index + 1) of \(count), \(url.lastPathComponent)" : url.lastPathComponent)
        .accessibilityHint("In \(folder)")
        .accessibilityActions {
            if ordered, index > 0 {
                Button("Move earlier") { convert.move(url, to: index - 1) }
            }
            if ordered, index < count - 1 {
                Button("Move later") { convert.move(url, to: index + 1) }
            }
            Button("Take out") { convert.remove(url) }
        }
    }

    private var folder: String {
        (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    private var removeButton: some View {
        Button { convert.remove(url) } label: {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(Color.black)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Theme.primary))
                // Easier to hit than it looks.
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .help("Take out (the file itself stays where it is)")
        .transition(.opacity)
    }
}
