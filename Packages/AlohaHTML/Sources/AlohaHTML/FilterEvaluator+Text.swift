// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation

extension FilterEvaluator {
    /// The verdict for one status, its keywords matched against the post as
    /// read.
    ///
    /// `text` is the post's plain text and content warning, when the caller
    /// has parsed it already; otherwise the content is parsed here, and only
    /// if an active filter has keywords.
    public static func decision(
        for status: Status, filters: [Filter], context: FilterContext, now: Date = Date(),
        text: String? = nil
    ) -> Decision {
        decision(
            for: status, filters: filters, context: context, now: now,
            searchableText: { text ?? searchableText(status.displayed) })
    }

    /// The words a keyword filter searches: the post as read, and its
    /// content warning.
    public static func searchableText(_ status: Status) -> String {
        StatusHTMLParser().plainText(status.content) + " " + status.spoilerText
    }
}
