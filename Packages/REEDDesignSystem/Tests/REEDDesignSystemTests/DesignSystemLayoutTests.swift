import REEDDesignSystem
import SwiftUI
import Testing

struct DesignSystemLayoutTests {
    @Test
    func everyStoryCategoryHasAtLeastOneStory() {
        let coveredCategories = Set(REEDStoryCatalog.allStories.map(\.category))
        for category in REEDStoryCategory.allCases {
            #expect(coveredCategories.contains(category))
        }
    }

    @Test
    func storyIDsAreUnique() {
        let ids = REEDStoryCatalog.allStories.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test
    func concentricRadiusClampsAtZero() {
        #expect(REEDRadius.concentric(38, inset: 8) == 30)
        #expect(REEDRadius.concentric(8, inset: 16) == 0)
    }

    @Test
    func readingWidthHonorsMinimumAndContainerBounds() {
        #expect(REEDMetrics.readingWidth(in: 390) == 390)
        #expect(REEDMetrics.readingWidth(in: 700) == 560)
        #expect(REEDMetrics.readingWidth(in: 1200) == 720)
    }

    @Test
    func cardColumnsComputesCountAndBalancesShortestColumn() {
        #expect(REEDCardColumns<SampleItem, EmptyView>.columns(forWidth: 0, idealWidth: 170, spacing: 14) == 1)
        #expect(REEDCardColumns<SampleItem, EmptyView>.columns(forWidth: 360, idealWidth: 170, spacing: 14) == 2)

        let items = [
            SampleItem(id: "a", height: 3),
            SampleItem(id: "b", height: 1),
            SampleItem(id: "c", height: 1),
        ]
        let columns = REEDCardColumns<SampleItem, EmptyView>.split(items, into: 2, columnWidth: 170) { item, _ in
            item.height
        }
        #expect(columns[0].map(\.id) == ["a"])
        #expect(columns[1].map(\.id) == ["b", "c"])
    }
}

private struct SampleItem: Identifiable {
    let id: String
    let height: Double
}
