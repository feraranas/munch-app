// swift-tools-version: 6.0
import PackageDescription

#if TUIST
    import struct ProjectDescription.PackageSettings

    let packageSettings = PackageSettings(
        // Map external package products to linking types here.
        // Kept empty until Phase 3 adds swift-openapi-generator.
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MunchPOS",
    dependencies: [
        // Phase 3+: swift-openapi-generator + runtime (fed by the hand-written
        // openapi.yaml — see agent_docs/IOS_APP_PLAN.md).
    ]
)
