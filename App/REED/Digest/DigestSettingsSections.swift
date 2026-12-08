import REEDCore
import SwiftUI

struct DigestSettingsSections: View {
    enum BuildHourSlot {
        case morning
        case evening
    }

    @Binding var settings: DigestSettings

    var body: some View {
        let pair = Self.buildHourPair(from: settings.hours)
        Group {
            Section("Build Times") {
                hourPicker(
                    "Morning",
                    slot: .morning,
                    range: 0..<pair.evening
                )
                hourPicker(
                    "Evening",
                    slot: .evening,
                    range: (pair.morning + 1)..<24
                )
            }
            ForEach(DigestPackage.Network.allCases, id: \.self) { network in
                Section(network.name) {
                    if network != .telegram {
                        Toggle("Include recommendations", isOn: recommendationsBinding(network))
                    }
                    NavigationLink {
                        TopicListScreen(title: "Topics", topics: networkTopicsBinding(network))
                    } label: {
                        LabeledContent("Topics", value: topicSummary(networkTopicsBinding(network).wrappedValue))
                    }
                }
            }
        }
    }

    private func hourPicker(_ title: String, slot: BuildHourSlot, range: Range<Int>) -> some View {
        Picker(title, selection: hourBinding(slot)) {
            ForEach(range, id: \.self) { hour in
                Text("\(hour):00").tag(hour)
            }
        }
        .pickerStyle(.menu)
    }

    private func hourBinding(_ slot: BuildHourSlot) -> Binding<Int> {
        Binding(
            get: {
                let pair = Self.buildHourPair(from: settings.hours)
                switch slot {
                case .morning:
                    return pair.morning
                case .evening:
                    return pair.evening
                }
            },
            set: { selectedHour in
                settings.hours = Self.updatingBuildHour(slot, to: selectedHour, in: settings.hours)
            }
        )
    }

    static func buildHourPair(from hours: [Int]) -> (morning: Int, evening: Int) {
        let normalized = DigestSettings.normalizedHours(hours)
        if normalized.count >= 2 {
            return (normalized[0], normalized[1])
        }
        if let singleHour = normalized.first {
            if singleHour < 16 {
                return (singleHour, 20)
            }
            return (8, singleHour)
        }
        return (8, 20)
    }

    static func updatingBuildHour(_ slot: BuildHourSlot, to selectedHour: Int, in hours: [Int]) -> [Int] {
        let normalized = DigestSettings.normalizedHours(hours)
        let currentPair = buildHourPair(from: normalized)
        let extraHours = normalized.count > 2 ? Array(normalized.dropFirst(2)) : []

        let updatedPair: [Int]
        switch slot {
        case .morning:
            let clampedMorning = min(max(selectedHour, 0), currentPair.evening - 1)
            updatedPair = [clampedMorning, currentPair.evening]
        case .evening:
            let clampedEvening = min(max(selectedHour, currentPair.morning + 1), 23)
            updatedPair = [currentPair.morning, clampedEvening]
        }
        return DigestSettings.normalizedHours(updatedPair + extraHours)
    }

    private func networkTopicsBinding(_ network: DigestPackage.Network) -> Binding<[String]> {
        Binding(
            get: {
                settings.networks[network.rawValue]?.topics ?? []
            },
            set: { updatedTopics in
                var networkSettings = settings.networks[network.rawValue] ?? DigestSettings.Network()
                networkSettings.topics = updatedTopics
                settings.networks[network.rawValue] = networkSettings == DigestSettings.Network() ? nil : networkSettings
            }
        )
    }

    private func topicSummary(_ topics: [String]) -> String {
        topics.isEmpty ? "All posts" : topics.joined(separator: ", ")
    }

    private func recommendationsBinding(_ network: DigestPackage.Network) -> Binding<Bool> {
        Binding(
            get: {
                settings.networks[network.rawValue]?.recommendations ?? false
            },
            set: { includeRecommendations in
                var networkSettings = settings.networks[network.rawValue] ?? DigestSettings.Network()
                networkSettings.recommendations = includeRecommendations
                settings.networks[network.rawValue] = networkSettings == DigestSettings.Network() ? nil : networkSettings
            }
        )
    }
}

private struct TopicListScreen: View {
    let title: String
    var detail: String?
    @Binding var topics: [String]
    @State private var draftTopic = ""

    var body: some View {
        List {
            if let detail {
                Section {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                TextField("Add a topic", text: $draftTopic)
                    .onSubmit(commit)
            }
            Section("Topics") {
                ForEach(topics, id: \.self) { topic in
                    Text(topic)
                }
                .onDelete { deletedOffsets in
                    topics.remove(atOffsets: deletedOffsets)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func commit() {
        let trimmedTopic = draftTopic.trimmingCharacters(in: .whitespacesAndNewlines)
        draftTopic = ""
        guard !trimmedTopic.isEmpty, !topics.contains(trimmedTopic) else {
            return
        }
        topics.append(trimmedTopic)
    }
}
