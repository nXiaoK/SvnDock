/// Shared lexical boundary check for paths already normalized by the caller.
/// This does not resolve dot components, filesystem aliases or symlinks.
public enum SVNPath {
    public static func contains(_ candidate: String, under root: String) -> Bool {
        candidate == root || candidate.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }
}
