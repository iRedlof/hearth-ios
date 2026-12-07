/// "Hearth 1.7.9": the version as Android's footer writes it (the build only when there is no version).
public func hearthVersionLabel(short: String, build: String) -> String {
    "Hearth " + (short.isEmpty ? build : short)
}
