import ProjectDescription

let linkToolScript = """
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
        .post(script: linkToolScript, name: "Link the tool", basedOnDependencyAnalysis: false)
      ],
      dependencies: [
        .external(name: "ClaudeMortise"),
        .external(name: "ClaudeMortiseHeadless"),
        .external(name: "ClaudeMortiseTool"),
        .external(name: "GhosttyKit"),
      ],
      settings: .settings(
        base: [
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "MainActor",
          "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
        ]
      )
    )
  ]
)
