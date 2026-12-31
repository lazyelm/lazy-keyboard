import SwiftUI

/// Browse, compare and download the on-device speech models.
struct ModelPickerView: View {
    enum Sort: String, CaseIterable, Identifiable {
        case best = "Best"
        case size = "Smallest"
        case speed = "Fastest"

        var id: String { rawValue }
    }

    @AppStorage(Prefs.localModel) private var selected = ModelCatalog.defaultID
    @State private var sort: Sort = .best
    @State private var prepared = LocalEngine.prepared
    @State private var busy: String?
    @State private var failure: (id: String, text: String)?

    private var models: [LocalModel] {
        ModelCatalog.all.sorted { a, b in
            switch sort {
            case .best:
                let (x, y) = (a.accuracy ?? 0, b.accuracy ?? 0)
                if x != y { return x > y }
                if a.speed != b.speed { return a.speed > b.speed }
                return a.sizeMB < b.sizeMB
            case .size:
                if a.sizeMB != b.sizeMB { return a.sizeMB < b.sizeMB }
                return (a.accuracy ?? 0) > (b.accuracy ?? 0)
            case .speed:
                if a.speed != b.speed { return a.speed > b.speed }
                return (a.accuracy ?? 0) > (b.accuracy ?? 0)
            }
        }
    }

    var body: some View {
        List {
            Section {
                Picker("Sort", selection: $sort) {
                    ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Everything here runs on this iPhone; audio never leaves it. Models download once from Hugging Face. Accuracy and speed dots are rough guides, not benchmarks.")
            }
            ForEach(models) { model in
                Section { row(model) }
            }
        }
        .navigationTitle("Local models")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func row(_ model: LocalModel) -> some View {
        let isSelected = model.id == selected
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.name).font(.headline)
                if model.recommended {
                    Text("Recommended")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                }
            }
            Text("\(model.sizeText) · \(model.languages) · \(model.family.rawValue)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 18) {
                rating("Accuracy", model.accuracy)
                rating("Speed", model.speed)
            }
            Label(model.goodFor, systemImage: "hand.thumbsup")
                .font(.footnote)
            Label(model.badFor, systemImage: "hand.thumbsdown")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if !model.isSupportedHere {
                Text("Needs iOS 18 or later").font(.footnote).foregroundStyle(.orange)
            } else {
                HStack {
                    if busy == model.id {
                        ProgressView()
                        Text("Downloading and preparing… keep the app open").font(.footnote).foregroundStyle(.secondary)
                    } else if isSelected, prepared.contains(model.id) {
                        Label("In use", systemImage: "checkmark").font(.footnote).foregroundStyle(.green)
                    } else {
                        Button(prepared.contains(model.id) ? "Use this model" : "Download and use") {
                            choose(model)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(busy != nil)
                    }
                }
                .padding(.top, 2)
            }
            if let failure, failure.id == model.id {
                Text(failure.text).font(.footnote).foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
    }

    private func rating(_ title: String, _ value: Int?) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            if let value {
                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { i in
                        Circle()
                            .fill(i <= value ? Color.accentColor : Color.secondary.opacity(0.25))
                            .frame(width: 7, height: 7)
                    }
                }
                .accessibilityLabel("\(value) out of 5")
            } else {
                Text("unrated").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func choose(_ model: LocalModel) {
        busy = model.id
        failure = nil
        Task {
            do {
                try await LocalEngine.prepare(model.id)
                selected = model.id
                prepared = LocalEngine.prepared
            } catch {
                failure = (model.id, "Could not prepare: \(error.localizedDescription)")
            }
            busy = nil
        }
    }
}
