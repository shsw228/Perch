import ExtensionFoundation

extension AppExtensionPoint {
    @Definition
    static var tool: AppExtensionPoint {
        Name("tool.v1")
        UserInterface(true)
        Scope(restriction: .none)
    }
}
