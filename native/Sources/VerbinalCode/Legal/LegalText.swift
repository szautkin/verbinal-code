// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// The Terms of Use the app asks every person to accept — word for word the published ones
/// (https://verbinal.com/verbinal-code/terms, whose source is publishing/terms-of-use.md; LegalTextTests keeps them the
/// same). Verbinal's LegalText (canfar-mac), for this app: English only, as the app's interface is.
///
/// Bump `version` on any material change, so everyone is asked to accept again.
enum LegalText {
    /// Acceptance version. Bump on any material change to re-prompt.
    static let version = 1
    static let lastUpdated = "2026-12-02"

    struct Section: Identifiable {
        let heading: String
        let body: String
        var id: String { heading }
    }

    struct Document {
        let title: String
        let lastUpdatedLine: String
        let intro: String
        let sections: [Section]
        let copyright: String
        // Around the Terms: the gate, the viewer, the About link.
        let acceptHeadline: String
        let acceptSubhead: String
        let agreeToggle: String
        let agreeButton: String
        let quitButton: String
        let doneButton: String
        let copyButton: String
        let termsLink: String

        /// The Terms as plain text — what Copy puts on the clipboard.
        var plainText: String {
            var out = "\(title)\n\(lastUpdatedLine)\n\n\(intro)\n\n"
            for s in sections { out += "\(s.heading)\n\(s.body)\n\n" }
            return out + copyright + "\n"
        }
    }

    static let english = Document(
        title: "Terms of Use for Verbinal Code",
        lastUpdatedLine: "Last updated: \(lastUpdated)",
        intro: """
        These terms cover your use of Verbinal Code (“the app”), a macOS developer tool by Serhii Zautkin (“we”). By \
        installing or using the app you agree to them.
        """,
        sections: [
            Section(heading: "The App Store licence", body: """
            If you got Verbinal Code from the Mac App Store, Apple's Licensed Application End User License Agreement \
            applies to that copy. These terms add to it; where the two differ, Apple's agreement governs the App Store \
            copy.

            Source code. The app's source code is available under the Mozilla Public License 2.0 at \
            github.com/szautkin/verbinal-code. These terms do not limit any right that licence gives you over the source \
            code.
            """),
            Section(heading: "Your code stays yours", body: """
            Verbinal Code works on the folders you open, on your Mac. We claim no rights in your code or in anything you \
            make with the app: layouts, notes, marks, exports or session logs. The app sends nothing to us. The Privacy \
            Policy explains what the app stores and where.

            Use the app only on code you are allowed to read and change.
            """),
            Section(heading: "AI coding assistants", body: """
            Connecting an AI coding assistant is optional and off until you turn it on. When you connect one:

            • The assistant is a third-party product. Its provider's terms and privacy policy cover what it does, \
            including where it sends what it reads. We do not operate, endorse or answer for any assistant.
            • You decide what it may do, and you are responsible for the result. Verbinal Code asks you before each new \
            session. It holds the kinds of change you have not allowed in Pending Changes. It logs every call and every \
            change with the assistant's stated reason. These controls help you supervise an assistant, but they do not \
            guarantee that its changes are correct, safe or what you intended.
            • Review before you rely on it. Review an assistant's changes before you commit or ship them, and keep your \
            work under version control or backed up.
            """),
            Section(heading: "Third-party components", body: """
            The app includes swift-syntax, © Apple Inc. and the Swift project authors, licensed under the Apache License \
            2.0 with the Runtime Library Exception. If git is installed on your Mac, the app uses it; the app does not \
            include git. The app's About window lists the notices.
            """),
            Section(heading: "No warranty", body: """
            The app is provided “as is” and “as available”, without warranty of any kind, express or implied. That \
            includes, without limitation, any warranty that it is free of defects, merchantable, fit for a particular \
            purpose or non-infringing. You bear the entire risk as to its quality and performance. Some jurisdictions do \
            not allow some of these exclusions, so some may not apply to you.
            """),
            Section(heading: "Limitation of liability", body: """
            To the fullest extent the law allows, we will not be liable for any indirect, incidental, special, \
            consequential or punitive damages, or for any loss of data, code, profits, goodwill or work time. This covers \
            losses arising from:

            • your use of the app or inability to use it;
            • changes made through the app, by you or by an AI coding assistant you connected.

            Nothing in these terms limits liability that cannot be limited by law.
            """),
            Section(heading: "Changes to these terms", body: """
            If these terms change, we will update this page and its “Last updated” date. If you keep using the app after \
            a change, you accept the updated terms.
            """),
            Section(heading: "Contact", body: "Questions about these terms: support@verbinal.com."),
        ],
        copyright: "© 2026 Serhii Zautkin",
        acceptHeadline: "Welcome to Verbinal Code",
        acceptSubhead: "Please review and accept the Terms of Use to continue.",
        agreeToggle: "I have read and agree to the Terms of Use, including the disclaimer of warranties and the limitation of liability.",
        agreeButton: "I Agree",
        quitButton: "Quit",
        doneButton: "Done",
        copyButton: "Copy",
        termsLink: "Terms of Use"
    )
}
