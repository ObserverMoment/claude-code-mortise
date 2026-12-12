import SwiftUI

struct TallyApp: App {
  @State private var model = TallyModel()

  var body: some Scene {
    WindowGroup("Tally") {
      HStack(spacing: 0) {
        CountView(count: model.count, agentState: model.terminal.agentState)
          .frame(width: 240)

        TerminalView(session: model.terminal)
      }
      .frame(minWidth: 900, minHeight: 520)
    }
  }
}

struct CountView: View {
  let count: Int
  let agentState: TerminalSession.AgentState

  var body: some View {
    VStack(spacing: 16) {
      Text(count, format: .number)
        .font(.system(.largeTitle, design: .rounded, weight: .bold))
        .monospacedDigit()
        .contentTransition(.numericText())
        .animation(.default, value: count)

      Label(agentState.title, systemImage: agentState.symbol)
        .font(.headline)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding()
  }
}
