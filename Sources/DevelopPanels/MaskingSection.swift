import EditEngine
import SwiftUI

struct MaskingSection: View {
    @Binding var masks: [MaskLayer]
    @Binding var selectedMaskID: UUID?
    @Binding var hoveredMaskID: UUID?
    @Binding var showMaskOverlay: Bool
    let isGeneratingMask: Bool
    let onCreateMask: (MaskKind) -> Void
    let onMasksMutated: (String) -> Void
    let onEditingChanged: (Bool) -> Void

    @State private var editingMaskID: UUID?
    @State private var renameBuffer: String = ""

    private var activeMaskBinding: Binding<MaskLayer>? {
        guard let targetID = selectedMaskID ?? masks.first?.id,
              masks.contains(where: { $0.id == targetID }) else {
            return nil
        }
        return Binding<MaskLayer>(
            get: {
                masks.first(where: { $0.id == targetID }) ?? MaskLayer(
                    id: targetID,
                    name: "Mask",
                    kind: .subject,
                    maskCacheKey: ""
                )
            },
            set: { updated in
                guard let idx = masks.firstIndex(where: { $0.id == targetID }) else { return }
                masks[idx] = updated
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            createAndOverlayHeader

            if masks.isEmpty {
                emptyState
            } else {
                maskList
            }

            if let maskBinding = activeMaskBinding {
                Divider().background(DevelopTheme.divider)
                selectedMaskControls(mask: maskBinding)
            }
        }
        .padding(10)
    }

    private var createAndOverlayHeader: some View {
        HStack(spacing: 8) {
            Menu {
                Button {
                    onCreateMask(.subject)
                } label: {
                    Label("Select Subject", systemImage: MaskKind.subject.systemImageName)
                }

                Button {
                    onCreateMask(.background)
                } label: {
                    Label("Select Background", systemImage: MaskKind.background.systemImageName)
                }

                Button {
                    onCreateMask(.people)
                } label: {
                    Label("Select People", systemImage: MaskKind.people.systemImageName)
                }

                Divider()

                Button {
                    onCreateMask(.sky)
                } label: {
                    Label("Select Sky", systemImage: MaskKind.sky.systemImageName)
                }
            } label: {
                HStack(spacing: 5) {
                    if isGeneratingMask {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Text(isGeneratingMask ? "Generating…" : "Create Mask")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .padding(.horizontal, 8)
                .background(DevelopTheme.accent)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .menuStyle(.borderlessButton)
            .disabled(isGeneratingMask)

            Button {
                showMaskOverlay.toggle()
            } label: {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(showMaskOverlay ? .white : DevelopTheme.labelSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(showMaskOverlay ? Color(red: 0.78, green: 0.16, blue: 0.18) : DevelopTheme.wellBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(showMaskOverlay ? Color.red.opacity(0.8) : DevelopTheme.border, lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .disabled(masks.isEmpty)
            .help("Show / Hide Red Mask Overlay (O) – also shown on hover")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "circle.dotted.circle")
                .font(.system(size: 22))
                .foregroundStyle(DevelopTheme.labelMuted)
            Text("No Masks Created")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(DevelopTheme.labelSecondary)
            Text("Use + Create Mask to isolate Subject, Background, People, or Sky for local edits.")
                .font(.system(size: 10))
                .foregroundStyle(DevelopTheme.labelMuted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .background(DevelopTheme.wellBackground.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    private var maskList: some View {
        VStack(spacing: 4) {
            ForEach(masks) { mask in
                maskRow(mask)
            }
        }
    }

    private func maskRow(_ mask: MaskLayer) -> some View {
        let isSelected = (selectedMaskID ?? masks.first?.id) == mask.id
        let isHovered = hoveredMaskID == mask.id

        return HStack(spacing: 6) {
            Button {
                guard let idx = masks.firstIndex(where: { $0.id == mask.id }) else { return }
                masks[idx].isEnabled.toggle()
                onMasksMutated(masks[idx].isEnabled ? "Show Mask: \(mask.name)" : "Hide Mask: \(mask.name)")
            } label: {
                Image(systemName: mask.isEnabled ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 12))
                    .foregroundStyle(mask.isEnabled ? DevelopTheme.accent : DevelopTheme.labelMuted)
            }
            .buttonStyle(.plain)
            .help(mask.isEnabled ? "Hide Mask" : "Show Mask")

            Image(systemName: mask.kind.systemImageName)
                .font(.system(size: 11))
                .foregroundStyle(isSelected ? .white : DevelopTheme.labelSecondary)
                .frame(width: 14)

            if editingMaskID == mask.id {
                TextField("Mask Name", text: $renameBuffer)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(DevelopTheme.fieldBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .onSubmit {
                        commitRename(for: mask.id)
                    }
                    .onExitCommand {
                        editingMaskID = nil
                    }
            } else {
                Text(mask.name)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(mask.isEnabled ? (isSelected ? .white : DevelopTheme.labelPrimary) : DevelopTheme.labelMuted)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onTapGesture(count: 2) {
                        editingMaskID = mask.id
                        renameBuffer = mask.name
                    }
                    .onTapGesture(count: 1) {
                        selectedMaskID = mask.id
                    }
            }

            Button {
                guard let idx = masks.firstIndex(where: { $0.id == mask.id }) else { return }
                masks[idx].isInverted.toggle()
                selectedMaskID = mask.id
                onMasksMutated("Invert Mask: \(mask.name)")
            } label: {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 11))
                    .foregroundStyle(mask.isInverted ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                    .padding(3)
                    .background(mask.isInverted ? DevelopTheme.accent.opacity(0.18) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            }
            .buttonStyle(.plain)
            .help("Invert Mask")

            Button {
                editingMaskID = mask.id
                renameBuffer = mask.name
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.labelMuted)
            }
            .buttonStyle(.plain)
            .help("Rename Mask")

            Button {
                deleteMask(id: mask.id, name: mask.name)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DevelopTheme.labelMuted)
            }
            .buttonStyle(.plain)
            .help("Delete Mask")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(isSelected ? Color.white.opacity(0.13) : (isHovered ? Color.white.opacity(0.06) : DevelopTheme.wellBackground.opacity(0.75)))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(isSelected ? DevelopTheme.accent.opacity(0.75) : DevelopTheme.border.opacity(0.6), lineWidth: 0.75)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedMaskID = mask.id
        }
        .onHover { hovering in
            if hovering {
                hoveredMaskID = mask.id
            } else if hoveredMaskID == mask.id {
                hoveredMaskID = nil
            }
        }
    }

    @ViewBuilder
    private func selectedMaskControls(mask: Binding<MaskLayer>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Mask: \(mask.wrappedValue.name)")
                    .font(DevelopTheme.subheaderFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .lineLimit(1)
                Spacer()
                Button("Reset") {
                    onEditingChanged(true)
                    mask.wrappedValue.adjustments = .default
                    onEditingChanged(false)
                }
                .buttonStyle(.plain)
                .font(DevelopTheme.smallActionFont)
                .foregroundStyle(mask.wrappedValue.adjustments.isDefault ? DevelopTheme.labelMuted : DevelopTheme.accent)
                .disabled(mask.wrappedValue.adjustments.isDefault)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 3))
            }

            ParameterSlider(
                title: "Feather",
                value: mask.feather,
                range: 0...100,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(
                title: "Opacity",
                value: mask.opacity,
                range: 0...100,
                defaultValue: 100,
                step: 1,
                decimals: 0,
                unitSuffix: "%",
                onEditingChanged: onEditingChanged
            )

            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1)
                .padding(.vertical, 2)

            Text("Local Adjustments")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelSecondary)

            ParameterSlider(
                title: "Temp",
                value: mask.adjustments.temperature,
                range: -100...100,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                trackGradient: LinearGradient(
                    colors: [
                        Color(red: 0.25, green: 0.55, blue: 1.0),
                        Color(red: 0.75, green: 0.76, blue: 0.75),
                        Color(red: 1.0, green: 0.72, blue: 0.22)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(
                title: "Tint",
                value: mask.adjustments.tint,
                range: -100...100,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                trackGradient: LinearGradient(
                    colors: [
                        Color(red: 0.20, green: 0.76, blue: 0.42),
                        Color(red: 0.74, green: 0.76, blue: 0.74),
                        Color(red: 0.84, green: 0.28, blue: 0.78)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(
                title: "Exposure",
                value: mask.adjustments.exposure,
                range: -4...4,
                defaultValue: 0,
                step: 0.01,
                decimals: 2,
                showPlusSign: true,
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(title: "Contrast", value: mask.adjustments.contrast, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Highlights", value: mask.adjustments.highlights, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Shadows", value: mask.adjustments.shadows, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Whites", value: mask.adjustments.whites, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Blacks", value: mask.adjustments.blacks, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Saturation", value: mask.adjustments.saturation, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Clarity", value: mask.adjustments.clarity, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
        }
    }

    private func commitRename(for id: UUID) {
        editingMaskID = nil
        let trimmed = renameBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = masks.firstIndex(where: { $0.id == id }),
              masks[idx].name != trimmed else {
            return
        }
        masks[idx].name = trimmed
        onMasksMutated("Rename Mask: \(trimmed)")
    }

    private func deleteMask(id: UUID, name: String) {
        guard let idx = masks.firstIndex(where: { $0.id == id }) else { return }
        if hoveredMaskID == id { hoveredMaskID = nil }
        if editingMaskID == id { editingMaskID = nil }
        masks.remove(at: idx)
        if selectedMaskID == id {
            selectedMaskID = masks.isEmpty ? nil : masks[min(idx, masks.count - 1)].id
        }
        onMasksMutated("Delete Mask: \(name)")
    }
}
