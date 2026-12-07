import Foundation

enum OrderedGroups {
    struct Group<Element> {
        let key: String
        let name: String
        let items: [Element]
    }

    static func of<Element>(
        _ items: [Element],
        startingWith keys: [String] = [],
        by group: (Element) -> (key: String, name: String)?
    ) -> [Group<Element>] {
        var orderedKeys = keys
        var seenKeys = Set(keys)
        var displayNamesByKey: [String: String] = [:]
        var itemsByKey: [String: [Element]] = [:]

        for item in items {
            guard let (key, name) = group(item) else {
                continue
            }
            if seenKeys.insert(key).inserted {
                orderedKeys.append(key)
            }
            displayNamesByKey[key] = name
            itemsByKey[key, default: []].append(item)
        }

        return orderedKeys.compactMap { key in
            guard let groupItems = itemsByKey[key] else {
                return nil
            }
            return Group(key: key, name: displayNamesByKey[key] ?? key, items: groupItems)
        }
    }
}
