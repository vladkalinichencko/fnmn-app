import REEDCore
import SwiftUI

struct DigestSettingsSections: View {
    @Binding var settings: DigestSettings

    var body: some View {
        Group {
            Section("Build Times") {
                hourPicker("Morning", index: 0, fallback: 8)
                hourPicker("Evening", index: 1, fallback: 20)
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

    private func hourPicker(_ title: String, index: Int, fallback: Int) -> some View {
        Picker(title, selection: hourBinding(index, fallback: fallback)) {
            ForEach(0..<24, id: \.self) { hour in
                Text("\(hour):00").tag(hour)
            }
        }
        .pickerStyle(.menu)
    }

    private func hourBinding(_ index: Int, fallback: Int) -> Binding<Int> {
        Binding(
            get: {
                settings.hours.count > index ? settings.hours[index] : fallback
            },
            set: { selectedHour in
                var updatedHours = settings.hours
                while updatedHours.count <= index {
                    updatedHours.append(fallback)
                }
                updatedHours[index] = selectedHour
                settings.hours = updatedHours.sorted()
            }
        )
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
