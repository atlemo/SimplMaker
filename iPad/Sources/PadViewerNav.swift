// The viewer's bottom bar (a phone, the folded iPhone Duo): Bodies, Sketches and Parameters, each opening in a sheet.
// Bodies and sketches are shown and hidden there; the parameters are only read. Nothing in it edits the part's shape.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import SwiftUI

enum PadViewerSection: String, CaseIterable, Identifiable {
    case bodies = "Bodies", sketches = "Sketches", parameters = "Parameters"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .bodies: "cylinder"
        case .sketches: "square.dashed"
        case .parameters: "function"
        }
    }

    /// How much of the screen the sheet takes: the part stays in view above it.
    static let sheetFraction = 0.45
}

struct PadViewerNav: View {
    @Binding var section: PadViewerSection?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(PadViewerSection.allCases) { item in
                Button { section = item } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.symbol).font(.system(size: 18, weight: .medium)).frame(height: 22)
                        Text(item.rawValue).font(.caption2.weight(.medium))
                    }
                    .frame(width: 92, height: 48)
                    .contentShape(Rectangle())
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background { Color.clear.panelMaterial(in: Capsule()) }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)  // a bar of fixed height, as the system's tab bar is
    }
}

struct PadViewerSheet: View {
    let model: DocumentModel
    @Binding var section: PadViewerSection?
    @State private var detent: PresentationDetent = .fraction(PadViewerSection.sheetFraction)

    private var shown: PadViewerSection { section ?? .bodies }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("List", selection: Binding(get: { shown }, set: { section = $0 })) {
                    ForEach(PadViewerSection.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Button { section = nil } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 36, height: 36).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 8)
            switch shown {
            case .bodies: bodies
            case .sketches: sketches
            case .parameters: parameters
            }
        }
        .presentationDetents([.fraction(PadViewerSection.sheetFraction), .large], selection: $detent)
        .presentationDragIndicator(.visible)
        // The part can still be turned and zoomed above the low sheet, to see what was shown or hidden.
        .presentationBackgroundInteraction(.enabled(upThrough: .fraction(PadViewerSection.sheetFraction)))
    }

    // MARK: bodies and sketches

    private static let rowInsets = EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16)

    /// A folder (with how deep it is) or a body.
    private enum BodyLine: Identifiable {
        case folder(BrowserFolder, depth: Int)
        case body(FeatureID, depth: Int)
        var id: String {
            switch self {
            case .folder(let f, _): "folder:" + f.id
            case .body(let id, _): id
            }
        }
    }

    /// The bodies as the Browser orders them: the user's folders with what is in them, then the loose ones.
    private func bodyLines(in folder: String?, depth: Int) -> [BodyLine] {
        let document = model.document
        let folders = document.subfolders(of: folder).flatMap { [.folder($0, depth: depth)] + bodyLines(in: $0.id, depth: depth + 1) }
        return folders + document.ordered(model.bodies.map(\.id)).filter { document.folder(of: $0) == folder }.map { .body($0, depth: depth) }
    }

    @ViewBuilder private var bodies: some View {
        if model.bodies.isEmpty {
            empty("No bodies", symbol: "cylinder")
        } else {
            List {
                if model.bodies.count > 1 { folderRow("All bodies", model.bodies.map(\.id), depth: 0) }
                ForEach(bodyLines(in: nil, depth: 0)) { line in
                    switch line {
                    case .folder(let folder, let depth):
                        folderRow(folder.name, model.items(inFolder: folder.id), depth: depth)
                    case .body(let id, let depth):
                        if let b = model.bodies.first(where: { $0.id == id }) {
                            itemRow(b.name, id, depth: depth) { Image(systemName: "cylinder") }
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder private var sketches: some View {
        let ids = model.document.ordered(model.sketches.map(\.id))
        if ids.isEmpty {
            empty("No sketches", symbol: "square.dashed")
        } else {
            List {
                if ids.count > 1 { folderRow("All sketches", ids, depth: 0) }
                ForEach(ids, id: \.self) { id in
                    if let f = model.sketches.first(where: { $0.id == id }) {
                        itemRow(f.name, id, depth: 0) { Image(systemName: "square.dashed") }
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private func itemRow(_ name: String, _ id: FeatureID, depth: Int, @ViewBuilder icon: @escaping () -> some View) -> some View {
        let toggle = { model.setHidden([id], !model.isHidden(id)) }
        // The whole row is the eye: a finger needs no aim.
        return BrowserRow(name: name, hidden: model.isHidden(id), toggle: toggle, renaming: .constant(false), rename: { _ in }, icon: icon)
            .padding(.leading, CGFloat(depth) * 20)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .listRowInsets(Self.rowInsets)
    }

    private func folderRow(_ title: String, _ ids: [FeatureID], depth: Int) -> some View {
        FolderRow(title: title, ids: ids, model: model)
            .fontWeight(.semibold)
            .padding(.leading, CGFloat(depth) * 20)
            .contentShape(Rectangle())
            .onTapGesture { if !ids.isEmpty { model.setHidden(ids, !ids.allSatisfy(model.isHidden)) } }
            .listRowInsets(Self.rowInsets)
    }

    // MARK: parameters

    private enum ParameterLine: Identifiable {
        case folder(BrowserFolder, depth: Int)
        case parameter(Parameter, depth: Int)
        var id: String {
            switch self {
            case .folder(let f, _): "folder:" + f.id
            case .parameter(let p, _): p.name
            }
        }
    }

    private func parameterLines(in folder: String?, depth: Int) -> [ParameterLine] {
        let document = model.document
        let folders = document.parameterSubfolders(of: folder).flatMap { [.folder($0, depth: depth)] + parameterLines(in: $0.id, depth: depth + 1) }
        return folders + document.parameters.filter { document.parameterFolder(of: $0.name) == folder }.map { .parameter($0, depth: depth) }
    }

    @ViewBuilder private var parameters: some View {
        if model.document.parameters.isEmpty {
            empty("No parameters", symbol: "function")
        } else {
            let values = model.parameterValues
            List(parameterLines(in: nil, depth: 0)) { line in
                switch line {
                case .folder(let folder, let depth):
                    Label(folder.name, systemImage: "folder").fontWeight(.semibold).padding(.leading, CGFloat(depth) * 20)
                case .parameter(let p, let depth):
                    parameterRow(p, values).padding(.leading, CGFloat(depth) * 20)
                }
            }
            .listStyle(.plain)
        }
    }

    private func parameterRow(_ p: Parameter, _ values: ParameterValues) -> some View {
        let value = values.values[p.name].map { p.unit.format($0.value) }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(p.name).font(.body.monospaced())
                Spacer(minLength: 12)
                Text(value ?? p.expression).monospacedDigit()
            }
            // A formula says where the value comes from; a plain number would only repeat it.
            if let value, p.expression != value, Double(p.expression) == nil {
                Text(p.expression).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            if let error = values.errors[p.name] { Text(error).font(.caption).foregroundStyle(.red) }
            if !p.comment.isEmpty { Text(p.comment).font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }

    private func empty(_ title: String, symbol: String) -> some View {
        ContentUnavailableView(title, systemImage: symbol).frame(maxHeight: .infinity)
    }
}
