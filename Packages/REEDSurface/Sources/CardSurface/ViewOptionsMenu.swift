import REEDDesignSystem
import SwiftUI

public struct ViewOptionsGroupSection<Grouping: Hashable & CaseIterable>: View
where Grouping.AllCases: RandomAccessCollection {
    public let selection: Binding<Grouping>
    public let title: (Grouping) -> String

    public init(selection: Binding<Grouping>, title: @escaping (Grouping) -> String) {
        self.selection = selection
        self.title = title
    }

    public var body: some View {
        Section("Group By") {
            Picker("Group By", selection: selection) {
                ForEach(Grouping.allCases, id: \.self) { groupingOption in
                    Text(title(groupingOption)).tag(groupingOption)
                }
            }
            .pickerStyle(.inline)
        }
    }
}

public struct ViewOptionsMenu<GroupSection: View, Sort: Hashable & CaseIterable>: View
where Sort.AllCases: RandomAccessCollection {
    public enum Placement {
        case inline
        case toolbar
    }

    public let title: String
    public let placement: Placement
    public let sort: Binding<Sort>
    public let sortTitle: (Sort) -> String
    public let groupSection: GroupSection

    public init(
        title: String = "View Options",
        placement: Placement = .inline,
        sort: Binding<Sort>,
        sortTitle: @escaping (Sort) -> String
    ) where GroupSection == EmptyView {
        self.title = title
        self.placement = placement
        self.sort = sort
        self.sortTitle = sortTitle
        self.groupSection = EmptyView()
    }

    public init<Grouping: Hashable & CaseIterable>(
        title: String = "View Options",
        placement: Placement = .inline,
        grouping: Binding<Grouping>,
        groupingTitle: @escaping (Grouping) -> String,
        sort: Binding<Sort>,
        sortTitle: @escaping (Sort) -> String
    ) where GroupSection == ViewOptionsGroupSection<Grouping>, Grouping.AllCases: RandomAccessCollection {
        self.title = title
        self.placement = placement
        self.sort = sort
        self.sortTitle = sortTitle
        self.groupSection = ViewOptionsGroupSection(selection: grouping, title: groupingTitle)
    }

    public var body: some View {
        let menu = Menu {
            groupSection
            Section("Sort By") {
                Picker("Sort By", selection: sort) {
                    ForEach(Sort.allCases, id: \.self) { sortOption in
                        Text(sortTitle(sortOption)).tag(sortOption)
                    }
                }
                .pickerStyle(.inline)
            }
        } label: {
            switch placement {
            case .inline:
                Image(systemName: "eye")
                    .font(REEDIconButtonSize.control.iconFont)
                    .foregroundStyle(.primary)
                    .frame(
                        width: REEDIconButtonSize.control.points,
                        height: REEDIconButtonSize.control.points
                    )
            case .toolbar:
                Label(title, systemImage: "eye")
                    .foregroundStyle(.primary)
            }
        }
        .accessibilityLabel(title)

        switch placement {
        case .inline:
            menu
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
        case .toolbar:
            menu
        }
    }
}
