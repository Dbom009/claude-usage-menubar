import Foundation

/// What build this is, for the line under the footer.
///
/// The marketing version is kept in `Info.plist` by hand. The commit is
/// stamped into the *bundle's* copy of that plist at build time by `build.sh`
/// — never into the source file, so building can't dirty the working tree and
/// then report the tree as dirty because it built.
enum Version {

    /// `CFBundleShortVersionString` — only changes when somebody decides it does.
    static var short: String { string("CFBundleShortVersionString") ?? "?" }

    /// Short commit the binary was built from, with a trailing `+` when the
    /// tree had uncommitted edits. Nil for a build made outside a checkout.
    static var commit: String? { string("GitCommit") }

    /// `CFBundleVersion` — commit count, so it stays monotonic and numeric for
    /// LaunchServices. The fallback when there is no commit stamp.
    static var build: String? { string("CFBundleVersion") }

    /// "0.2.0 (b4cb1c5)", or "0.2.0 (b4cb1c5+)" with uncommitted edits.
    ///
    /// The commit is the half that answers "am I running what I just built" —
    /// the version alone cannot, since two different builds share it.
    static var display: String {
        guard let detail = commit ?? build else { return short }
        return "\(short) (\(detail))"
    }

    private static func string(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty else { return nil }
        return value
    }
}
