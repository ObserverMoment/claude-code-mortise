import ClaudeMortise
import SwiftUI

struct HeadlessWindow: View {
  private static let minimumSize = CGSize(width: 620, height: 560)

  @State private var model = HeadlessModel()

  var body: some View {
    Group {
      if model.isRunning {
        HeadlessConversationView(model: model)
      } else {
        HeadlessLaunchForm(model: model)
      }
    }
    .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
  }
}

struct HeadlessLaunchForm: View {
  @Bindable var model: HeadlessModel

  var body: some View {
    Form {
      TextField("Folder", text: $model.choices.folder)
      TextField("Account folder", text: $model.choices.accountFolder, prompt: Text("~/.claude"))
      TextField("Session name", text: $model.choices.name)
      Toggle("Resume the session with this name", isOn: $model.choices.resumesByName)
      TextField("Model", text: $model.choices.model)
      TextField("Client label", text: $model.choices.clientLabel, prompt: Text("sdk-cli"))

      if let end = model.end {
        LabeledContent("Last session", value: end.summary)
      }

      Button("Start session", action: model.start)
        .keyboardShortcut(.defaultAction)
        .disabled(model.choices.resumesByName && model.choices.name.isEmpty)
    }
    .formStyle(.grouped)
  }
}

struct HeadlessConversationView: View {
  @Bindable var model: HeadlessModel

  var body: some View {
    VStack(spacing: 0) {
      HeadlessSessionBar(model: model)

      Divider()

      ScrollViewReader { scroller in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(model.entries) { entry in
              HeadlessEntryRow(entry: entry).id(entry.id)
            }
          }
          .padding()
        }
        .onChange(of: model.entries.last) { _, last in
          guard let last else { return }

          scroller.scrollTo(last.id, anchor: .bottom)
        }
      }

      Divider()

      requestCard

      replyBox
    }
  }

  @ViewBuilder private var requestCard: some View {
    if let permission = model.permission {
      PermissionCard(request: permission) { model.answer($0, to: permission) }
    } else if let question = model.question {
      QuestionCard(request: question) { model.answer($0, to: question) }
    } else if let plan = model.plan {
      PlanCard(proposal: plan) { model.answer($0, to: plan) }
    }
  }

  private var replyBox: some View {
    HStack(alignment: .bottom) {
      TextField("Message", text: $model.draft, axis: .vertical)
        .textFieldStyle(.roundedBorder)
        .lineLimit(1...6)
        .onSubmit(model.sendDraft)

      if model.status == .idle || model.status == nil {
        Button("Send", action: model.sendDraft)
          .keyboardShortcut(.defaultAction)
      } else {
        Button("Stop", action: model.stopTurn)
          .keyboardShortcut(.cancelAction)
      }
    }
    .padding()
  }
}

struct HeadlessSessionBar: View {
  let model: HeadlessModel

  @State private var name = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        TextField("Session name", text: $name)
          .textFieldStyle(.roundedBorder)
          .onSubmit { model.rename(to: name) }
          .onChange(of: model.sessionName, initial: true) { _, sessionName in name = sessionName }

        modelPicker

        effortPicker

        if let percentUsed = model.fiveHourUsage?.percentUsed {
          LabeledContent("5-hour", value: (percentUsed / 100).formatted(.percent.precision(.fractionLength(1))))
            .monospacedDigit()
        }

        Label(model.status.title, systemImage: model.status.symbol)
          .labelStyle(.iconOnly)
          .help(model.status.title)

        Button("End", action: model.endSession)
      }

      Text([model.account.email, model.account.organization, model.account.plan, model.permissionMode].summary)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding()
  }

  private var modelPicker: some View {
    Picker(
      "Model", selection: Binding(get: { model.modelChoice?.id ?? model.model }, set: { model.choose(model: $0) })
    ) {
      if model.modelChoice == nil {
        Text(model.model).tag(model.model)
      }

      ForEach(model.models) { choice in
        Text(choice.name).tag(choice.id)
      }
    }
    .labelsHidden()
  }

  private var effortPicker: some View {
    Picker("Effort", selection: Binding(get: { model.effort }, set: { model.choose(effort: $0) })) {
      if !model.effortLevels.contains(model.effort) {
        Text(model.effort).tag(model.effort)
      }

      ForEach(model.effortLevels, id: \.self) { level in
        Text(level).tag(level)
      }
    }
    .labelsHidden()
  }
}

struct HeadlessEntryRow: View {
  let entry: HeadlessModel.Entry

  var body: some View {
    switch entry.kind {
    case .you:
      Text(entry.text)
        .padding(8)
        .background(.quaternary, in: .rect(cornerRadius: 8))
        .frame(maxWidth: .infinity, alignment: .trailing)
    case .claude:
      Text(entry.text)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    case .tool(let succeeded):
      Label(entry.text, systemImage: succeeded.toolSymbol)
        .font(.callout.monospaced())
        .foregroundStyle(succeeded == false ? .red : .secondary)
    case .turnEnd:
      Label(entry.text, systemImage: "exclamationmark.octagon")
        .foregroundStyle(.red)
    }
  }
}

extension AgentSessionEnd {
  var summary: String {
    switch self {
    case .exited(let status): "Exited with status \(status)"
    case .failedToStart(let reason): reason
    }
  }
}

extension ClaudeStatus? {
  var title: String {
    switch self {
    case .busy: "Working"
    case .needsInput: "Needs you"
    case .idle: "Idle"
    case nil: "Starting"
    }
  }

  var symbol: String {
    switch self {
    case .busy: "circle.dotted"
    case .needsInput: "exclamationmark.circle.fill"
    case .idle: "checkmark.circle"
    case nil: "hourglass"
    }
  }
}

extension Bool? {
  fileprivate var toolSymbol: String {
    switch self {
    case true?: "checkmark"
    case false?: "xmark"
    case nil: "ellipsis"
    }
  }
}

extension [String?] {
  fileprivate var summary: String {
    compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
  }
}
