import REEDDesignSystem
import SwiftUI

struct ViewOptionsGroupSection<Grouping: Hashable & CaseIterable>: View
where Grouping.AllCases: RandomAccessCollection {
    let selection: Binding<Grouping>
    let title: (Grouping) -> String

    var body: some View {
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

struct ViewOptionsMenu<GroupSection: View, Sort: Hashable & CaseIterable>: View
where Sort.AllCases: RandomAccessCollection {
    enum Placement {
        case inline
        case toolbar
    }

    let title: String
    let placement: Placement
    let sort: Binding<Sort>
    let sortTitle: (Sort) -> String
    let groupSection: GroupSection

    init(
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

    init<Grouping: Hashable & CaseIterable>(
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

    var body: some View {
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
