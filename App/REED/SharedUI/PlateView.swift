import REEDCore
import REEDDesignSystem
import SwiftUI

enum PlateMode: Equatable {
    case reading
    case noting(Int)
}

enum PlateAction {
    case note(Int)
    case done
}

func plateReduce(_ mode: PlateMode, _ action: PlateAction) -> PlateMode {
    switch action {
    case let .note(index):
        .noting(index)
    case .done:
        .reading
    }
}

extension View {
    @ViewBuilder
    func grayed(_ readShare: Double) -> some View {
        if readShare > 0 && readShare < 1 {
            let clamped = min(max(readShare, 0), 1)
            mask {
                LinearGradient(
                    stops: [
                        Gradient.Stop(color: .black.opacity(REEDColor.readOpacity), location: 0),
                        Gradient.Stop(color: .black.opacity(REEDColor.readOpacity), location: clamped),
                        Gradient.Stop(color: .black, location: clamped),
                        Gradient.Stop(color: .black, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .transaction(value: clamped) { $0.animation = nil }
            }
        } else {
            opacity(readShare >= 1 ? REEDColor.readOpacity : 1)
        }
    }

    @ViewBuilder
    func headingEmphasis(readShare: Double, narrationOpacity: Double?) -> some View {
        if let narrationOpacity {
            opacity(narrationOpacity)
        } else {
            grayed(readShare)
        }
    }
}

@MainActor
protocol PlateHost: AnyObject {
    func plateTarget(for blockIndex: Int) -> AnnotationTarget
    func sendPlate(_ action: PlateAction)
    func sendReadThrough(_ blockIndex: Int?)
    func seekNarration(at blockIndex: Int, fraction: Double)
}

extension PlateHost {
    func sendReadThrough(_ blockIndex: Int?) {
    }

    func seekNarration(at blockIndex: Int, fraction: Double) {
    }
}

struct PlateView<Content: View>: View {
    let blockIndex: Int
    let isNoting: Bool
    let annotations: [Annotation]
    let host: any PlateHost
    var readShare: Double = 0
    var markedReadThrough = false
    var allowsReadThrough = false
    var panGestures = true
    var narrationOpacity: Double?
    var allowsNarrationTap = false
    @ViewBuilder let content: () -> Content
    @Environment(LibraryModel.self) private var library
    @State private var drag: CGFloat = 0
    @State private var size = CGSize.zero
    @State private var side: Bool?

    private var noting: Bool {
        isNoting
    }

    private var open: Bool {
        side ?? noting
    }

    private var noteWidth: CGFloat {
        size.width * 0.58
    }

    private var offset: CGFloat {
        (open ? -noteWidth : 0) + drag
    }

    private var slide: Animation {
        Animation.spring(duration: 0.35, bounce: 0.2)
    }

    private let commit: CGFloat = 96
    private let pullGap: CGFloat = 8

    var body: some View {
        ZStack(alignment: .trailing) {
            readButton

            if open || offset < 0 {
                MarginNote(
                    saved: paragraphNote,
                    active: noting && drag == 0,
                    blockIndex: blockIndex,
                    host: host
                )
                .frame(width: max(noteWidth - REEDSpacing.gap, 0), height: size.height)
                .opacity(offset < 0 ? 1 : 0)
                .allowsHitTesting(noting)
            }

            plate
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                .offset(x: offset)
                .gesture(
                    HorizontalPan(
                        starts: { panGestures && (open ? $0 > 0 : $0 < 0 || allowsReadThrough) },
                        changed: dragged,
                        ended: released
                    )
                )
        }
        .animation(slide, value: open)
        .onChange(of: noting) {
            side = nil
        }
    }

    private var readButton: some View {
        let pull = max(offset, 0)
        return REEDColor.accent
            .overlay {
                VStack(spacing: 3) {
                    Image(systemName: markedReadThrough ? "arrow.uturn.backward" : "checkmark")
                        .font(.body.weight(.semibold))
                    Text(markedReadThrough ? "Unmark" : "Read to Here")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(REEDColor.onAccent)
                .fixedSize()
                .opacity(min(pull / 60, 1))
                .scaleEffect(pull >= commit ? 1.06 : 1)
                .animation(.snappy, value: pull >= commit)
            }
            .frame(width: max(pull - pullGap, 0), height: size.height)
            .clipShape(.rect(cornerRadius: REEDRadius.plate, style: .continuous))
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(pull > 0 ? 1 : 0)
            .allowsHitTesting(false)
            .sensoryFeedback(.impact(weight: .medium), trigger: pull >= commit) { _, taken in taken }
    }

    private func dragged(_ translation: CGFloat) {
        if open {
            drag = min(max(translation, 0), noteWidth)
        } else if translation < 0 {
            drag = max(translation, -noteWidth - 20)
        } else {
            drag = translation < commit ? translation : commit + (translation - commit) * 0.35
        }
    }

    private func released(_ translation: CGFloat, _ velocity: CGFloat) {
        let thrown = translation + velocity * 0.2
        withAnimation(slide) {
            drag = 0
            if open, thrown > noteWidth / 2 {
                side = false
                host.sendPlate(.done)
            } else if !open, thrown < -noteWidth / 2 {
                side = true
                host.sendPlate(.note(blockIndex))
            } else if !open, thrown > commit, allowsReadThrough {
                host.sendReadThrough(markedReadThrough ? nil : blockIndex)
            }
        }
    }

    private var plate: some View {
        content()
            .padding(REEDMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .headingEmphasis(readShare: readShare, narrationOpacity: narrationOpacity)
            .reedSurface(.plate(cornerRadius: REEDRadius.plate))
            .overlay(alignment: .topTrailing) {
                noteMark
            }
            .contentShape(.interaction, .rect(cornerRadius: REEDRadius.plate, style: .continuous))
            .highPriorityGesture(
                TapGesture().onEnded {
                    side = false
                    host.sendPlate(.done)
                },
                isEnabled: open
            )
            .simultaneousGesture(
                SpatialTapGesture().onEnded { tapValue in
                    let height = max(size.height, 1)
                    let fraction = min(max(Double(tapValue.location.y / height), 0), 1)
                    host.seekNarration(at: blockIndex, fraction: fraction)
                },
                isEnabled: !open && allowsNarrationTap
            )
            .sensoryFeedback(.selection, trigger: markedReadThrough)
    }

    @ViewBuilder
    private var noteMark: some View {
        if !paragraphNote.isEmpty, offset == 0 {
            Capsule()
                .fill(.tint)
                .frame(width: 4, height: noteMarkHeight)
                .padding(.top, REEDMetrics.cardPadding + 2)
                .offset(x: 2)
        }
    }

    private var noteMarkHeight: CGFloat {
        let estimatedLines = max(
            paragraphNote.split(separator: "\n", omittingEmptySubsequences: false).count,
            (paragraphNote.count + 27) / 28
        )
        let estimatedHeight = CGFloat(estimatedLines) * 22
        let maxHeight = max(size.height - 2 * REEDMetrics.cardPadding - 4, 22)
        return min(max(estimatedHeight, 22), maxHeight)
    }

    private var paragraphNote: String {
        annotations.first { !$0.note.isEmpty }?.note ?? ""
    }
}

struct NoteEdit: Equatable {
    private(set) var saved: String
    private(set) var draft: String
    private(set) var isEditing = false

    init(saved: String) {
        self.saved = saved
        self.draft = saved
    }

    mutating func begin() {
        isEditing = true
    }

    mutating func type(_ text: String) {
        draft = text
    }

    mutating func arrived(_ note: String) {
        guard !isEditing || draft == saved else {
            return
        }
        saved = note
        draft = note
    }

    mutating func finish() -> String? {
        isEditing = false
        guard draft != saved else {
            return nil
        }
        saved = draft
        return saved
    }

    mutating func abandon() -> String? {
        guard isEditing else {
            return nil
        }
        return finish()
    }
}

private struct MarginNote: View {
    let saved: String
    let active: Bool
    let blockIndex: Int
    let host: any PlateHost
    @Environment(LibraryModel.self) private var library
    @State private var note = NoteEdit(saved: "")
    @State private var overflow = Overflow()
    @State private var room: CGFloat = 0
    @FocusState private var focused: Bool
    @Environment(\.readerTextScale) private var textScale
    @AppStorage(ReaderAppearance.fontKey) private var readerFont = ReaderFont.system

    var body: some View {
        Group {
            if active {
                ScrollView {
                    TextField("Note", text: draftBinding, axis: .vertical)
                        .focused($focused)
                        .onAppear {
                            focused = saved.isEmpty
                        }
                        .modifier(NoteLayout(font: readerFont.font(.callout, scale: textScale)))
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .onScrollGeometryChange(for: Overflow.self) { geometry in
                    Overflow(
                        above: geometry.contentOffset.y > 1,
                        below: geometry.contentOffset.y + geometry.containerSize.height < geometry.contentSize.height - 1
                    )
                } action: { _, new in
                    overflow = new
                }
            } else {
                Text(note.draft.isEmpty ? "Note" : note.draft)
                    .foregroundStyle(note.draft.isEmpty ? .tertiary : .primary)
                    .modifier(NoteLayout(font: readerFont.font(.callout, scale: textScale)))
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        overflow = Overflow(below: height > room + 1)
                    }
                    .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                    .clipped()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
        .mask(fade)
        .onAppear {
            note = NoteEdit(saved: saved)
            if active {
                note.begin()
            }
        }
        .onChange(of: saved) {
            note.arrived(saved)
        }
        .onChange(of: active) {
            guard active else {
                focused = false
                if let finishedNote = note.finish() {
                    persistNote(finishedNote)
                }
                return
            }
            note.begin()
        }
        .onDisappear {
            if let abandonedNote = note.abandon() {
                persistNote(abandonedNote)
            }
        }
    }

    private func persistNote(_ text: String) {
        let change = LibraryChange.note(text, host.plateTarget(for: blockIndex))
        Task {
            await library.apply(change)
        }
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: {
                note.draft
            },
            set: {
                note.type($0)
            }
        )
    }

    private var fade: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: overflow.above ? 20 : 0)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: overflow.below ? 20 : 0)
        }
    }

    private struct NoteLayout: ViewModifier {
        let font: Font

        func body(content: Content) -> some View {
            content
                .font(font)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, REEDMetrics.cardPadding)
        }
    }

    private struct Overflow: Equatable {
        var above = false
        var below = false
    }
}
