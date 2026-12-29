import SwiftUI

/// Left out of Home until links come with the school (docs/backlog.md).
struct NewSchoolLinksButton: View {
    @Environment(AppModel.self) private var model
    @State private var isOpen = false
    @State private var edits = SchoolLinkEdits()

    var body: some View {
        let hasLinks = model.account?.school.links.isEmpty == false
        NewHomeButton(selected: isOpen, action: { isOpen.toggle() }) {
            Label(hasLinks ? "School links" : "Add links", systemImage: hasLinks ? Symbol.schoolLinks : Symbol.link)
                .font(Type.t13)
                .padding(.horizontal, Space.s8)
                .frame(height: Size.control)
        }
        .accessibilityIdentifier("home.schoolLinks")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            NewSchoolLinksPopover(savedExamAddress: model.account?.school.examPlanAddress ?? "", edits: $edits) { isOpen = false }
                .task { await model.account?.school.loadExamPlan(using: model) }
        }
        .onChange(of: model.authGeneration) {
            isOpen = false
            edits = SchoolLinkEdits()
        }
    }
}

struct NewSchoolLinksPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @FocusState private var nameFocused: Bool
    @FocusState private var focusedControl: String?
    @State private var hoveredLink: UUID?
    @State private var title = ""
    @State private var address = ""
    @State private var examAddress: String
    @State private var editing: StudyLink?
    @State private var choosingIcon: UUID?
    @State private var ordering: UUID?
    @State private var dropTarget: UUID?
    @State private var refreshSpins = 0
    @Binding private var edits: SchoolLinkEdits

    let close: () -> Void

    init(savedExamAddress: String, edits: Binding<SchoolLinkEdits>, close: @escaping () -> Void) {
        _examAddress = State(initialValue: savedExamAddress)
        _edits = edits
        self.close = close
    }

    private var links: [StudyLink] { model.account?.school.links ?? [] }
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var validatedExamAddress: String? { SchoolLinkEdits.validatedAddress(examAddress) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s12) {
            Text("School links")
                .font(Type.subheading)
                .accessibilityAddTraits(.isHeader)
            linkList
            linkForm
            Rectangle().fill(tokens.hairline).frame(height: 0.5)
            examPlan
        }
        .padding(Space.s16)
        .frame(width: 462)
        .foregroundStyle(tokens.text)
        .tint(tokens.text)
    }

    private var linkList: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if links.isEmpty {
                NewUIEmptyState(icon: Symbol.link, title: "No school links") {}
                    .padding(.vertical, Space.s8)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(links) { link in
                            linkRow(link)
                                .transition(.opacity)
                        }
                    }
                }
                .frame(height: min(CGFloat(links.count) * Self.linkRowHeight, 170))
                .scrollBounceBehavior(.basedOnSize)
            }
            if let link = links.first(where: { $0.id == choosingIcon }) {
                iconPicker(for: link)
                    .transition(panelTransition)
            }
            if let index = links.firstIndex(where: { $0.id == ordering }) {
                orderControls(for: index)
                    .transition(panelTransition)
            }
            if let removed = edits.removed {
                HStack {
                    Text("Link removed")
                        .font(Type.caption)
                        .foregroundStyle(tokens.muted)
                    Spacer()
                    textButton("Undo removal") {
                        changeLinks { edits.undoRemoval(in: &$0) }
                    }
                    .accessibilityLabel("Undo removal of \(removed.link.title)")
                }
                .transition(panelTransition)
            }
        }
    }

    private var panelTransition: AnyTransition { .opacity.combined(with: .offset(y: -4)) }

    private static let linkRowHeight: CGFloat = 40

    private func linkRow(_ link: StudyLink) -> some View {
        HStack(spacing: Space.s4) {
            iconButton(Symbol.reorder, label: "Reorder \(link.title)", selected: ordering == link.id) {
                animateChange {
                    choosingIcon = nil
                    ordering = ordering == link.id ? nil : link.id
                }
            }
            .draggable(link.id.uuidString)
            iconButton(link.icon, label: "Choose an icon for \(link.title)", selected: choosingIcon == link.id,
                       ink: tokens.schoolLinkInk) {
                animateChange {
                    ordering = nil
                    choosingIcon = choosingIcon == link.id ? nil : link.id
                }
            }
            .background(tokens.tint, in: RoundedRectangle(cornerRadius: NewUITokens.controlRadius))
            NewHomeButton(action: { model.open(link) }) {
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(link.title)
                        .font(Type.control)
                        .lineLimit(1)
                    Text(link.url?.host() ?? link.address)
                        .font(Type.caption)
                        .foregroundStyle(tokens.muted)
                        .lineLimit(1)
                }
                .padding(.horizontal, Space.s6)
                .frame(maxWidth: .infinity, minHeight: Self.linkRowHeight - Space.s4, alignment: .leading)
            }
            .accessibilityLabel("Open \(link.title) in browser")
            .disabled(link.url == nil)
            // Shown on hover and keyboard focus; hidden it keeps its place and stays reachable for VoiceOver and Tab.
            let removeID = "remove-\(link.id.uuidString)"
            NewHomeButton(keyboardFocused: focusedControl == removeID, itemFocus: ($focusedControl, removeID), action: {
                changeLinks {
                    if editing?.id == link.id { resetForm() }
                    if choosingIcon == link.id { choosingIcon = nil }
                    if ordering == link.id { ordering = nil }
                    edits.remove(link.id, from: &$0)
                }
            }) {
                Image(systemName: Symbol.close)
                    .font(Type.t13)
                    .foregroundStyle(tokens.muted)
                    .frame(width: Size.control, height: Size.control)
            }
            .help("Remove \(link.title)")
            .accessibilityLabel("Remove \(link.title)")
            .opacity(hoveredLink == link.id || focusedControl == removeID ? 1 : 0)
        }
        .highlightOnHover { inside in
            if inside { hoveredLink = link.id } else if hoveredLink == link.id { hoveredLink = nil }
        }
        .frame(height: Self.linkRowHeight)
        // Buttons keep their hover fill past the glyph, so the handle lines up with the title and the fields.
        .padding(.leading, -Space.s6)
        .background(dropTarget == link.id ? tokens.hover : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
        .overlay(alignment: .top) {
            if dropTarget == link.id {
                Capsule().fill(tokens.text).frame(height: 2).allowsHitTesting(false)
            }
        }
        .contextMenu {
            Button("Edit link") { edit(link) }
        }
        .dropDestination(for: String.self) { items, _ in
            guard items.count == 1, let id = items.first.flatMap(UUID.init(uuidString:)),
                  id != link.id, links.contains(where: { $0.id == id }) else { return false }
            moveLink(id, to: link.id, pointer: true)
            return true
        } isTargeted: { targeted in
            if targeted { dropTarget = link.id }
            else if dropTarget == link.id { dropTarget = nil }
        }
    }

    private func iconPicker(for link: StudyLink) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s4), count: 6), spacing: Space.s4) {
            ForEach(Symbol.linkChoices, id: \.self) { symbol in
                NewHomeButton(selected: link.icon == symbol, action: {
                    changeLinks { links in
                        guard let index = links.firstIndex(where: { $0.id == link.id }) else { return }
                        links[index].symbol = symbol
                        if editing?.id == link.id { editing?.symbol = symbol }
                        choosingIcon = nil
                    }
                }) {
                    Image(systemName: symbol)
                        .font(Type.t13)
                        .foregroundStyle(tokens.schoolLinkInk)
                        .frame(maxWidth: .infinity, minHeight: Size.control)
                }
                .accessibilityLabel(Symbol.linkChoiceName(symbol))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Icon for \(link.title)")
    }

    private func orderControls(for index: Int) -> some View {
        let links = links
        return HStack(spacing: Space.s4) {
            textButton("Move up", enabled: index > 0) {
                if index > 0 { moveLink(links[index].id, to: links[index - 1].id) }
            }
            textButton("Move down", enabled: index < links.count - 1) {
                if index + 1 < links.count { moveLink(links[index].id, to: links[index + 1].id) }
            }
        }
    }

    private var linkForm: some View {
        let valid = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && SchoolLinkEdits.validatedAddress(address).map { !$0.isEmpty } == true
        return HStack(spacing: Space.s6) {
            field("Name", text: $title, submit: saveLink)
                .focused($nameFocused)
                .frame(width: 116)
            field("Address", text: $address, submit: saveLink)
            textButton(editing == nil ? "Add" : "Save", enabled: valid, action: saveLink)
            if editing != nil {
                iconButton(Symbol.close, label: "Cancel editing", action: resetForm)
            }
        }
    }

    private var examPlan: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            Text("Exam plan")
                .font(Type.caption.weight(.semibold))
                .foregroundStyle(tokens.muted)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: Space.s6) {
                field("PDF address", text: $examAddress, symbol: Symbol.link, submit: saveExam)
                let canSave = validatedExamAddress != nil && validatedExamAddress != (model.account?.school.examPlanAddress ?? "")
                textButton("Save", enabled: canSave, action: saveExam)
                    .accessibilityLabel("Save exam plan PDF address")
            }
            if model.account?.school.examPlanAddress != nil {
                examFile
            }
        }
    }

    private var examFile: some View {
        let plan = model.account?.school.examPlan ?? ExamPlanState()
        return VStack(alignment: .leading, spacing: Space.s4) {
            HStack(spacing: Space.s4) {
                NewHomeButton(action: {
                    model.openExamPlan()
                    close()
                }) {
                    HStack(spacing: Space.s8) {
                        Image(systemName: Symbol.pdf)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(tokens.courseKindColor(.pdf))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text(plan.fileURL == nil ? "PDF not saved yet" : "Open saved PDF")
                                .font(Type.control)
                            if let date = plan.fetchedAt {
                                Text("Saved \(date.formatted(date: .abbreviated, time: .shortened))")
                                    .font(Type.caption)
                                    .foregroundStyle(tokens.muted)
                            }
                        }
                    }
                    .padding(.horizontal, Space.s6)
                    .frame(maxWidth: .infinity, minHeight: Self.linkRowHeight - Space.s4, alignment: .leading)
                }
                .accessibilityLabel(plan.fileURL == nil ? "Exam plan PDF not saved yet" : "Open saved exam plan PDF")
                .disabled(plan.fileURL == nil)
                .padding(.leading, -Space.s6)
                NewHomeIcon(symbol: Symbol.refresh, title: "Refresh exam plan", rotateValue: refreshSpins) {
                    if NewHomeInput.isPointer { refreshSpins += 1 }
                    Task { await model.account?.school.loadExamPlan(using: model, force: true) }
                }
                .disabled(plan.phase == .loading)
            }
            if case .failed(let message) = plan.phase {
                Text(message).font(Type.caption).foregroundStyle(tokens.muted)
            } else if plan.phase == .loading {
                Text("Refreshing…").font(Type.caption).foregroundStyle(tokens.muted)
            }
        }
    }

    private func field(
        _ title: LocalizedStringKey, text: Binding<String>, symbol: String? = nil, submit: @escaping () -> Void
    ) -> some View {
        HStack(spacing: Space.s6) {
            if let symbol {
                Image(systemName: symbol)
                    .foregroundStyle(tokens.schoolLinkInk)
                    .accessibilityHidden(true)
            }
            TextField(title, text: text, prompt: Text(title).foregroundStyle(tokens.muted))
                .textFieldStyle(.plain)
                .focusEffectDisabled()
                .onSubmit(submit)
        }
        .font(Type.t13)
        .padding(.horizontal, Space.s8)
        .frame(height: Size.control)
        .background(tokens.tint, in: RoundedRectangle(cornerRadius: NewUITokens.controlRadius))
    }

    private func iconButton(
        _ symbol: String, label: String, selected: Bool = false, ink: Color? = nil, action: @escaping () -> Void
    ) -> some View {
        NewHomeButton(selected: selected, action: action) {
            Image(systemName: symbol)
                .font(Type.t13)
                .foregroundStyle(ink ?? tokens.muted)
                .frame(width: Size.control, height: Size.control)
        }
        .help(label)
        .accessibilityLabel(label)
    }

    private func textButton(
        _ title: LocalizedStringKey, enabled: Bool = true, action: @escaping () -> Void
    ) -> some View {
        NewHomeButton(action: action) {
            Text(title)
                .font(Type.control)
                .padding(.horizontal, Space.s8)
                .frame(height: Size.control)
                .opacity(enabled ? 1 : 0.45)
        }
        .disabled(!enabled)
    }

    private func animateChange(pointer: Bool = NewHomeInput.isPointer, _ change: () -> Void) {
        let animation = NewHomeInput.pointerAnimation(Motion.base, pointer: pointer, reduceMotion: reduceMotion)
        NewHomeInput.animate(animation, change)
    }

    private func changeLinks(pointer: Bool = NewHomeInput.isPointer, _ change: (inout [StudyLink]) -> Void) {
        animateChange(pointer: pointer) {
            var changed = links
            change(&changed)
            model.account?.school.links = changed
        }
    }

    private func moveLink(_ id: UUID, to target: UUID, pointer: Bool = NewHomeInput.isPointer) {
        changeLinks(pointer: pointer) { SchoolLinkEdits.move(id, to: target, in: &$0) }
    }

    private func edit(_ link: StudyLink) {
        editing = link
        title = link.title
        address = link.address
        nameFocused = true
    }

    private func saveLink() {
        guard let link = SchoolLinkEdits.link(
            id: editing?.id ?? UUID(), title: title, address: address, symbol: editing?.symbol
        ) else { return }
        changeLinks { links in
            if let index = links.firstIndex(where: { $0.id == link.id }) {
                links[index] = link
            } else if editing == nil {
                links.append(link)
            }
        }
        resetForm()
    }

    private func resetForm() {
        editing = nil
        title = ""
        address = ""
    }

    private func saveExam() {
        guard let validatedExamAddress, validatedExamAddress != (model.account?.school.examPlanAddress ?? "") else { return }
        model.account?.school.setExamPlan(address: validatedExamAddress, using: model)
        examAddress = validatedExamAddress
    }
}
