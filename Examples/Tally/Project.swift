import ProjectDescription

let linkTheToolToTheApp = """
  tool_name="$(echo "${EXECUTABLE_NAME}" | tr '[:upper:]' '[:lower:]')"
  bin="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/bin"
  rm -rf "${bin}"
  mkdir -p "${bin}"
  ln -s "../../MacOS/${EXECUTABLE_NAME}" "${bin}/${tool_name}"
  """

let project = Project(
  name: "Tally",
  targets: [
    .target(
      name: "Tally",
      destinations: .macOS,
      product: .app,
      bundleId: "com.observermoment.tally",
      deploymentTargets: .macOS("26.0"),
      infoPlist: .extendingDefault(with: ["CFBundleName": "Tally"]),
      sources: ["Sources/**"],
      scripts: [
        .post(script: linkTheToolToTheApp, name: "Link the tool", basedOnDependencyAnalysis: false)
      ],
      dependencies: [
        .external(name: "ClaudeMortise"),
        .external(name: "ClaudeMortiseTool"),
        .xcframework(path: "Frameworks/GhosttyKit.xcframework"),
      ],
      settings: .settings(
        base: [
          "OTHER_LDFLAGS": "$(inherited) -lc++",
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "MainActor",
        ]
      )
    )
  ]
)
