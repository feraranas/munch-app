import ProjectDescription

/// TMA-style target factory so adding a feature module is a one-liner in
/// Project.swift. Phase 1 ships CoreKit; later phases add feature modules
/// (AuthFeature, TablesFeature, OrderFeature, ...) with the same helper,
/// growing into interface targets when the graph deserves them.
public enum Munch {
    /// Creates a static-framework module plus its Swift Testing test target.
    ///
    /// Static framework is Tuist's default module product: links directly
    /// into dependents (fast boot), and sidesteps static-library search-path
    /// quirks in generated projects.
    public static func library(
        name: String,
        dependencies: [TargetDependency] = []
    ) -> [Target] {
        [
            .target(
                name: name,
                destinations: .iOS,
                product: .staticFramework,
                bundleId: "com.munch.ios.\(name)",
                infoPlist: .default,
                sources: ["Packages/\(name)/Sources/**"],
                dependencies: dependencies
            ),
            .target(
                name: "\(name)Tests",
                destinations: .iOS,
                product: .unitTests,
                bundleId: "com.munch.ios.\(name)Tests",
                infoPlist: .default,
                sources: ["Packages/\(name)/Tests/**"],
                // Tests see the module's dependencies too (e.g. CoreKit
                // protocols used by mocks).
                dependencies: [.target(name: name)] + dependencies
            ),
        ]
    }
}
