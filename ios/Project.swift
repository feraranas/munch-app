import ProjectDescription
import ProjectDescriptionHelpers

// Munch POS — waiter-facing POS app (see agent_docs/IOS_APP_PLAN.md).
// Phase 1 scaffold: thin app shell + CoreKit, Dev/QA/Prod via xcconfigs,
// Swift 6 strict concurrency, Swift Testing.

// MARK: - Targets

let app = Target.target(
    name: "MunchPOS",
    destinations: .iOS,
    product: .app,
    bundleId: "com.munch.pos", // overridden per flavor via PRODUCT_BUNDLE_IDENTIFIER
    infoPlist: .extendingDefault(
        with: [
            "CFBundleDisplayName": "Munch POS",
            "UILaunchScreen": [:],
            // Injected from the flavor xcconfig; read at runtime by CoreKit's
            // AppConfig (scheme + host + port, because "//" can't live in an
            // xcconfig). No backend URL is ever hardcoded in Swift.
            "MunchAPIScheme": "$(MUNCH_API_SCHEME)",
            "MunchAPIHost": "$(MUNCH_API_HOST)",
            "MunchAPIPort": "$(MUNCH_API_PORT)",
            // Dev runs the backend over plain http://localhost; ATS would
            // otherwise block it. Scoped to local networking only — Prod/QA
            // are https and unaffected.
            "NSAppTransportSecurity": ["NSAllowsLocalNetworking": true],
        ]
    ),
    sources: ["App/Sources/**"],
    resources: ["App/Resources/**"],
    // Keychain on simulator requires the binary to carry entitlements; a
    // bare ad-hoc signature fails with errSecMissingEntitlement (-25303).
    entitlements: .file(
        path: "App/MunchPOS.entitlements"
    ),
    dependencies: [
        .target(name: "CoreKit"),
        .target(name: "OfflineKit"),
        .target(name: "AuthFeature"),
        .target(name: "TablesFeature"),
        .target(name: "OrderFeature"),
    ],
    // Per-flavor bundle ids must be set here: Tuist's explicit bundleId
    // (above) outranks flavor xcconfigs.
    settings: .settings(
        configurations: [
            .debug(name: "Dev", settings: ["PRODUCT_BUNDLE_IDENTIFIER": "com.munch.pos.dev"]),
            .debug(name: "QA", settings: ["PRODUCT_BUNDLE_IDENTIFIER": "com.munch.pos.qa"]),
            .release(name: "Prod", settings: ["PRODUCT_BUNDLE_IDENTIFIER": "com.munch.pos"]),
        ]
    )
)

let appTests = Target.target(
    name: "AppTests",
    destinations: .iOS,
    product: .unitTests,
    bundleId: "com.munch.ios.AppTests",
    infoPlist: .default,
    sources: ["Tests/AppTests/**"],
    dependencies: [
        .target(name: "MunchPOS"),
    ]
)

let coreKitTargets = Munch.library(name: "CoreKit")
let authFeatureTargets = Munch.library(name: "AuthFeature", dependencies: [.target(name: "CoreKit")])
let offlineKitTargets = Munch.library(name: "OfflineKit", dependencies: [.target(name: "CoreKit")])
let orderFeatureTargets = Munch.library(name: "OrderFeature", dependencies: [
    .target(name: "CoreKit"),
    .target(name: "OfflineKit"),
])
let tablesFeatureTargets = Munch.library(name: "TablesFeature", dependencies: [
    .target(name: "CoreKit"),
    .target(name: "OfflineKit"),
    .target(name: "OrderFeature"),
])

// MARK: - Project

let project = Project(
    name: "MunchPOS",
    settings: .settings(
        // Base settings outrank Tuist's recommended defaults (which would
        // otherwise force SWIFT_VERSION=5.0 over our xcconfig).
        base: [
            "SWIFT_VERSION": "6.0",
        ],
        configurations: [
            .debug(name: "Dev", xcconfig: .relativeToRoot("xcconfigs/Dev.xcconfig")),
            .debug(name: "QA", xcconfig: .relativeToRoot("xcconfigs/QA.xcconfig")),
            .release(name: "Prod", xcconfig: .relativeToRoot("xcconfigs/Prod.xcconfig")),
        ]
    ),
    targets: [app, appTests] + coreKitTargets + authFeatureTargets
        + tablesFeatureTargets + offlineKitTargets + orderFeatureTargets,
    schemes: [
        .scheme(
            name: "MunchPOS-Dev",
            shared: true,
            buildAction: .buildAction(targets: ["MunchPOS"]),
            testAction: .targets(["AppTests", "CoreKitTests", "AuthFeatureTests", "TablesFeatureTests", "OfflineKitTests", "OrderFeatureTests"],
                configuration: "Dev"
            ),
            runAction: .runAction(configuration: "Dev")
        ),
        .scheme(
            name: "MunchPOS-QA",
            shared: true,
            buildAction: .buildAction(targets: ["MunchPOS"]),
            testAction: .targets(["AppTests", "CoreKitTests", "AuthFeatureTests", "TablesFeatureTests", "OfflineKitTests", "OrderFeatureTests"],
                configuration: "QA"
            ),
            runAction: .runAction(configuration: "QA")
        ),
        .scheme(
            name: "MunchPOS-Prod",
            shared: true,
            buildAction: .buildAction(targets: ["MunchPOS"]),
            testAction: nil,
            runAction: .runAction(configuration: "Prod")
        ),
    ]
)
