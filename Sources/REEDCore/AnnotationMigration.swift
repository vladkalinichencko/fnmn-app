import Foundation

struct LegacyAnnotation: Decodable {
    var id: UUID
    var materialID: String
    var piece: Int
    var quote: String
    var note: String
    var mark: TextMark?
    var updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, materialID, piece, quote, note, mark, updatedAt
        case caption
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        materialID = try container.decode(String.self, forKey: .materialID)
        piece = try container.decode(Int.self, forKey: .piece)
        quote = try container.decode(String.self, forKey: .quote)
        note = try container.decodeIfPresent(String.self, forKey: .note)
            ?? container.decodeIfPresent(String.self, forKey: .caption) ?? ""
        if container.contains(.mark) {
            mark = try container.decodeIfPresent(TextMark.self, forKey: .mark)
        } else {
            mark = quote.isEmpty ? nil : .highlight
        }
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
    }
}

struct StoredAnnotations: Decodable {
    let records: [Annotation]

    init(from decoder: Decoder) throws {
        if let current = try? [Annotation](from: decoder) {
            records = current
        } else {
            records = Self.merging(try [LegacyAnnotation](from: decoder))
        }
    }

    static func merging(_ legacy: [LegacyAnnotation]) -> [Annotation] {
        var groupKeys: [String] = []
        var groupedRecords: [String: [LegacyAnnotation]] = [:]

        for record in legacy {
            let groupKey = "\(record.materialID)#\(record.piece)"
            if groupedRecords[groupKey] == nil {
                groupKeys.append(groupKey)
            }
            groupedRecords[groupKey, default: []].append(record)
        }

        return groupKeys.compactMap { groupKey in
            let paragraphRecords = groupedRecords[groupKey] ?? []
            let uniqueMarks = paragraphRecords.compactMap { record -> QuoteMark? in
                guard let mark = record.mark, !record.quote.isEmpty else {
                    return nil
                }
                return QuoteMark(quote: record.quote, mark: mark)
            }.reduce(into: [QuoteMark]()) { accumulated, quoteMark in
                if !accumulated.contains(quoteMark) {
                    accumulated.append(quoteMark)
                }
            }

            let combinedNote = paragraphRecords.map(\.note).filter { !$0.isEmpty }.joined(separator: "\n")
            guard !uniqueMarks.isEmpty || !combinedNote.isEmpty else {
                return nil
            }

            var combinedText = paragraphRecords.map(\.quote).max { $0.count < $1.count } ?? ""
            for quoteMark in uniqueMarks where !combinedText.contains(quoteMark.quote) {
                combinedText += (combinedText.isEmpty ? "" : " … ") + quoteMark.quote
            }

            return Annotation(
                materialID: paragraphRecords[0].materialID,
                piece: paragraphRecords[0].piece,
                text: combinedText,
                marks: uniqueMarks,
                note: combinedNote,
                updatedAt: paragraphRecords.compactMap(\.updatedAt).max()
            )
        }
    }
}
